import AppKit
import Darwin
import Foundation

/// Private per-session socket. Only the challenge and answer cross the socket;
/// no password is written to the filesystem or placed in an environment variable.
@MainActor
final class SSHAskpassBroker {
    static let shared = SSHAskpassBroker()
    private struct Entry {
        let source: DispatchSourceRead
        let directory: URL
        let session: SSHSession
        let vault: SSHVault
    }
    private var entries: [UUID: Entry] = [:]
    var interactivePrompt: ((String, String) -> String?)?

    func install(session: SSHSession, destination: SSHResolvedHost, vault: SSHVault, profile: SSHVaultHost, executable: URL? = Bundle.main.executableURL) throws -> [String: String] {
        guard let executable, vault.unlocked else { throw SSHVaultError.locked }
        let path = session.directory.appendingPathComponent("askpass.socket").path
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        do {
            try SSHAskpassWire.bind(descriptor, path: path)
            guard chmod(path, 0o600) == 0, listen(descriptor, 4) == 0 else { throw POSIXError(.EIO) }
        } catch { close(descriptor); throw error }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global(qos: .userInitiated))
        let generation = vault.generation, started = ContinuousClock.now, alias = profile.connection.alias
        let binding = profile.connection, authentication = profile.authentication
        let localKeyPath = (binding.identityFile as NSString).expandingTildeInPath
        var attempts = 0
        var returnedSavedSecret = false
        source.setEventHandler { [weak self, weak vault] in
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                var timeout = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                var uid: uid_t = 0, gid: gid_t = 0
                let localKeyLoader = SSHAskpassWire.authorizedKeyLoader(client, executable: executable, session: session, keyPath: localKeyPath)
                guard getpeereid(client, &uid, &gid) == 0, uid == getuid(),
                      localKeyLoader || SSHAskpassWire.authorizedPeer(client, executable: executable, controlPath: session.controlPath), let challenge = try? SSHAskpassWire.receive(client, limit: 4096) else { close(client); return }
                let directTarget = SSHAskpassWire.directTargetPeer(client, controlPath: session.controlPath)
                Task { @MainActor [weak self, weak vault] in
                    defer { close(client) }
                    guard let self, let vault, vault.unlocked, vault.generation == generation,
                          ContinuousClock.now < started.advanced(by: .seconds(120)), attempts < 6, !session.terminalHasExited,
                          let current = vault.payload?.hosts.first(where: { $0.connection.alias == alias }),
                          current.connection == binding, current.authentication == authentication else { return }
                    attempts += 1
                    vault.activity()
                    let answer: String?
                    if directTarget || localKeyLoader, !returnedSavedSecret, let saved = Self.savedAnswer(challenge: challenge, destination: destination, profile: current, localKeyLoader: localKeyLoader) {
                        returnedSavedSecret = true; answer = saved
                    } else {
                        let title = L10n.tr("SSH authentication · \(destination.user)@\(destination.hostname)")
                        answer = self.interactivePrompt?(title, challenge) ?? (self.interactivePrompt == nil ? Self.prompt(title: title, challenge: challenge) : nil)
                    }
                    guard vault.unlocked, vault.generation == generation, ContinuousClock.now < started.advanced(by: .seconds(120)),
                          !session.terminalHasExited, (try? session.validateDirectory()) != nil,
                          let answer, answer.utf8.count <= 4096 else { return }
                    try? SSHAskpassWire.send(answer, to: client)
                }
            }
        }
        source.setCancelHandler { close(descriptor); unlink(path) }
        source.resume()
        entries[session.id] = Entry(source: source, directory: session.directory, session: session, vault: vault)
        vault.onLock(session.id) { SSHAskpassWire.stopKeyAgent(session) }
        let helper = session.directory.appendingPathComponent("askpass.sh")
        let text = "#!/bin/sh\nexec " + Self.quote(executable.path) + " --ion-ssh-askpass \"$@\"\n"
        try Data(text.utf8).write(to: helper, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        // No secrets: these values only select the local transport and executable.
        return ["SSH_ASKPASS": helper.path, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": "ion-local",
                "ION_SSH_ASKPASS_SOCKET": path, "LLVM_PROFILE_FILE": session.directory.appendingPathComponent("helper-%p.profraw").path]
    }
    static func savedAnswer(challenge: String, destination: SSHResolvedHost, profile: SSHVaultHost, localKeyLoader: Bool = false) -> String? {
        let text = challenge.trimmingCharacters(in: .whitespacesAndNewlines)
        if !localKeyLoader, profile.authentication == .password, text == "\(destination.user)@\(destination.hostname)'s password:" { return profile.password }
        if localKeyLoader && profile.authentication == .privateKey {
            let path = (profile.connection.identityFile as NSString).expandingTildeInPath
            if text == "Enter passphrase for key '\(path)':" || text == "Enter passphrase for \(path):" { return profile.keyPassphrase }
        }
        return nil // OTPs, jump hosts and ambiguous keyboard-interactive challenges always require input.
    }
    private static func prompt(title: String, challenge: String) -> String? {
        let alert = NSAlert(); alert.messageText = title
        alert.informativeText = challenge + L10n.tr("\nEnter this challenge only. One-time codes are never saved.")
        if challenge.contains("Are you sure you want to continue connecting") {
            alert.addButton(withTitle: L10n.tr("Trust This Host")); alert.addButton(withTitle: L10n.tr("Cancel"))
            return alert.runModal() == .alertFirstButtonReturn ? "yes" : nil
        }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        alert.accessoryView = field; alert.addButton(withTitle: L10n.tr("Continue")); alert.addButton(withTitle: L10n.tr("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
    func remove(_ id: UUID) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        entry.vault.removeLockHandler(id); SSHAskpassWire.stopKeyAgent(entry.session); entry.source.cancel()
    }
    func prune() {
        for (id, entry) in entries where !FileManager.default.fileExists(atPath: entry.directory.path) || FileManager.default.fileExists(atPath: entry.directory.appendingPathComponent("terminal-exited").path) { remove(id) }
    }
    func shutdown() { for id in Array(entries.keys) { remove(id) } }
    private static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
}

enum SSHAskpassWire {
    /// Verify the actual peer PID, its executable, and the owning ssh invocation.
    /// A same-UID process cannot fetch a saved secret by merely knowing the socket path.
    private static func peerPID(_ fd: Int32) -> pid_t? {
        var pid: pid_t = 0, length = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 ? pid : nil
    }
    private static func processInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              info.pbi_uid == getuid() else { return nil }
        return info
    }
    private static func executablePath(_ pid: pid_t) -> String? {
        var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: bytes)).resolvingSymlinksInPath().path
    }
    private static func controlsSession(_ pid: pid_t, path: String) -> Bool {
        guard executablePath(pid) == "/usr/bin/ssh" else { return false }
        let parts = arguments(pid)
        guard parts.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "ssh" else { return false }
        return parts.indices.contains { parts[$0] == "-S" && $0 + 1 < parts.count && parts[$0 + 1] == path }
    }
    static func authorizedPeer(_ fd: Int32, executable: URL, controlPath: String) -> Bool {
        guard let pid = peerPID(fd), executablePath(pid) == executable.resolvingSymlinksInPath().path,
              let helper = processInfo(pid), executablePath(pid_t(helper.pbi_ppid)) == "/usr/bin/ssh" else { return false }
        var ancestor = pid_t(helper.pbi_ppid)
        for _ in 0..<16 {
            if controlsSession(ancestor, path: controlPath) { return true }
            guard let info = processInfo(ancestor), info.pbi_ppid > 1 else { return false }
            ancestor = pid_t(info.pbi_ppid)
        }
        return false
    }
    static func directTargetPeer(_ fd: Int32, controlPath: String) -> Bool {
        guard let pid = peerPID(fd), let info = processInfo(pid) else { return false }
        return controlsSession(pid_t(info.pbi_ppid), path: controlPath)
    }

    static func authorizedKeyLoader(_ fd: Int32, executable: URL, session: SSHSession, keyPath: String) -> Bool {
        guard !keyPath.isEmpty, let pid = peerPID(fd), executablePath(pid) == executable.resolvingSymlinksInPath().path,
              let helper = processInfo(pid) else { return false }
        let parent = pid_t(helper.pbi_ppid)
        guard executablePath(parent) == "/usr/bin/ssh-add", arguments(parent).first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "ssh-add",
              arguments(parent).contains(keyPath), let info = processInfo(parent),
              ["/bin/sh", "/bin/bash"].contains(executablePath(pid_t(info.pbi_ppid)) ?? "") else { return false }
        return arguments(pid_t(info.pbi_ppid)) == ["/bin/sh", session.directory.appendingPathComponent("terminal.sh").path]
    }
    static func stopKeyAgent(_ session: SSHSession) {
        guard (try? session.validateDirectory()) != nil else { return }
        let path = session.directory.appendingPathComponent("key-agent.pid").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var metadata = stat()
        guard fstat(fd, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG, metadata.st_size <= 32 else { return }
        var bytes = [UInt8](repeating: 0, count: 32)
        let length = read(fd, &bytes, bytes.count)
        guard length > 0, let text = String(bytes: bytes.prefix(length), encoding: .utf8), let pid = Int32(text),
              executablePath(pid) == "/usr/bin/ssh-agent",
              arguments(pid).contains(session.directory.appendingPathComponent("key-agent.socket").path) else { return }
        kill(pid, SIGTERM)
    }
    private static func arguments(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 65536 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [] }
        let count = bytes.prefix(4).enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << ($1.offset * 8)) }
        guard count > 0 && count <= 1024 else { return [] }
        var offset = 4
        while offset < size && bytes[offset] != 0 { offset += 1 }
        while offset < size && bytes[offset] == 0 { offset += 1 }
        var result: [String] = []
        for _ in 0..<count {
            let start = offset
            while offset < size && bytes[offset] != 0 { offset += 1 }
            guard offset < size, let text = String(bytes: bytes[start..<offset], encoding: .utf8) else { return [] }
            result.append(text); offset += 1
        }
        return result
    }

    static func bind(_ fd: Int32, path: String) throws {
        var address = try socketAddress(path)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard result == 0 else { throw POSIXError(.EADDRINUSE) }
    }
    static func socketAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw SSHVaultError.invalidFormat }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in bytes.withUnsafeBytes { destination.copyBytes(from: $0) } }
        return address
    }
    static func send(_ text: String, to fd: Int32) throws {
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let bytes = Data(text.utf8), header = withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) }
        let data = header + bytes
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < data.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), data.count - offset)
                guard count > 0 else { throw POSIXError(.EPIPE) }; offset += count
            }
        }
    }
    static func receive(_ fd: Int32, limit: Int) throws -> String {
        var timeout = timeval(tv_sec: 120, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        func readExactly(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { raw in
                var offset = 0
                while offset < count {
                    let amount = Darwin.read(fd, raw.baseAddress!.advanced(by: offset), count - offset)
                    guard amount > 0 else { throw POSIXError(.EIO) }; offset += amount
                }
            }
            return data
        }
        let header = try readExactly(4)
        let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard count <= limit else { throw SSHVaultError.invalidFormat }
        guard let text = String(data: try readExactly(Int(count)), encoding: .utf8) else { throw SSHVaultError.invalidFormat }
        return text
    }
    static func client(path: String, challenge: String) throws -> String {
        guard challenge.utf8.count <= 4096 else { throw SSHVaultError.invalidFormat }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { throw POSIXError(.EIO) }; defer { close(fd) }
        var address = try socketAddress(path)
        guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 else { throw POSIXError(.ECONNREFUSED) }
        try send(challenge, to: fd); return try receive(fd, limit: 4096)
    }
}
