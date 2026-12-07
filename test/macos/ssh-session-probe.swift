// Compiled with the production SSH sources by ssh-session-integration.py.
import Foundation

@main
struct SSHSessionProbe {
    @MainActor static func main() async {
        do { try await run() } catch {
            FileHandle.standardError.write(Data("SSH session probe failed: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor private static func run() async throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { fatalError("make|check|sftp|stop alias [directory]") }
        if args[1] == "make" {
            let session = try SSHSession.create(alias: args[2])
            print(session.directory.path)
            return
        }
        guard args.count >= 4 else { fatalError("Missing directory") }
        if args[1] == "command-line" {
            guard args.count == 5 else { fatalError("command-line alias config info-file") }
            try await commandLineServer(config: args[3], info: URL(fileURLWithPath: args[4]))
            return
        }
        if args[1] == "manager" {
            try await verifyManager(alias: args[2], config: args[3])
            return
        }
        let session = SSHSession(
            id: UUID(), alias: args[2], directory: URL(fileURLWithPath: args[3]), createdAt: Date()
        )
        switch args[1] {
        case "command": print(session.inputCommand)
        case "interactive-command": print(try session.interactiveInputCommand())
        case "directory-bootstrap": print(SSHDirectoryIntegration.script(alias: session.alias))
        case "check":
            guard SSHMultiplexTransport.isAvailable(session) else { exit(1) }
        case "sftp", "race":
            let channel: SSHSubsystemChannel
            if args[1] == "race" {
                guard args.count == 5 else { fatalError("Missing fixture config") }
                // Deliberately skip the precheck, simulating the socket disappearing
                // immediately after it. Use the actual production launch arguments.
                channel = SSHSubsystemChannel(arguments: ["-F", args[4]] + SSHMultiplexTransport.subsystemArguments(session))
                try channel.start()
            } else {
                channel = try SSHMultiplexTransport.openSFTP(session)
            }
            defer { channel.close() }
            // SSH_FXP_INIT v3. Receiving SSH_FXP_VERSION proves a real subsystem.
            let watchdog = DispatchWorkItem { channel.close() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
            defer { watchdog.cancel() }
            try channel.writer.write(contentsOf: Data([0, 0, 0, 5, 1, 0, 0, 0, 3]))
            let header = try read(channel.reader, count: 4)
            let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length >= 5, length <= 65536 else { fatalError("Invalid SFTP packet") }
            let version = try read(channel.reader, count: Int(length))
            guard version[0] == 2 else { fatalError("Expected SSH_FXP_VERSION") }
            print("SFTP protocol version \(version[4])")
        case "stop": SSHMultiplexTransport.stop(session)
        default: fatalError("Unknown operation")
        }
    }

    @MainActor private static func verifyManager(alias: String, config: String) async throws {
        let registry = SFTPActivityRegistry()
        let manager = SSHSessionManager(registry: registry, monitorsAutomatically: false)
        defer { manager.shutdown() }
        let host = SSHHost(alias: alias, source: URL(fileURLWithPath: config))
        let session = try manager.prepare(host: host)
        let surfaceID = UUID()
        manager.bind(sessionID: session.id, surfaceID: surfaceID)
        let terminal = Process()
        let input = Pipe()
        func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
        terminal.executableURL = URL(fileURLWithPath: "/bin/sh")
        terminal.arguments = ["-c", try session.trackingTerminalExit(
            "/usr/bin/ssh -F \(quote(config)) -S \(quote(session.controlPath)) -o ControlMaster=auto -o ControlPersist=60s -- \(alias) cat")]
        terminal.standardInput = input
        terminal.standardOutput = FileHandle.nullDevice
        terminal.standardError = FileHandle.nullDevice
        try terminal.run()
        defer {
            try? input.fileHandleForWriting.close()
            if terminal.isRunning { terminal.terminate() }
        }
        for _ in 0..<100 {
            await manager.refresh()
            if manager.session(for: surfaceID)?.state == .ready { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard manager.session(for: surfaceID)?.state == .ready else {
            throw SSHSessionError.connectionUnavailable
        }
        var stale = session; stale.state = .ready
        let activity = UUID()
        var cancelled = false
        registry.register(id: activity, session: session) { cancelled = true }
        try input.fileHandleForWriting.close()
        for _ in 0..<100 {
            if !terminal.isRunning { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !terminal.isRunning, terminal.terminationStatus == 0 else { fatalError("SSH invocation did not finish") }
        await manager.refresh()
        guard manager.session(for: surfaceID)?.state == .draining,
              !stale.acceptsNewOperations, !cancelled,
              SSHMultiplexTransport.isAvailable(session) else { fatalError("Exit must block new work while retaining admitted work") }
        let channel = try SSHMultiplexTransport.openSFTP(session)
        channel.close()
        registry.remove(id: activity)
        await manager.refresh()
        guard manager.sessions[session.id]?.state == .ended,
              manager.session(for: surfaceID) == nil else { fatalError("Did not finish draining") }
        for _ in 0..<100 {
            if !SSHMultiplexTransport.isAvailable(session) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !SSHMultiplexTransport.isAvailable(session), !stale.acceptsNewOperations, !cancelled else {
            fatalError("Master survived drain or stale admission reopened")
        }
        manager.release(surfaceID: surfaceID)
        guard manager.session(for: surfaceID) == nil else { fatalError("Terminal binding survived release") }
        print("manager lifecycle verified")
    }

    @MainActor private static func commandLineServer(config: String, info: URL) async throws {
        let manager = SSHSessionManager()
        let bridge = SSHCommandLineBridge(manager: manager, configFile: URL(fileURLWithPath: config))
        defer { bridge.shutdown(); manager.shutdown() }
        let surface = UUID()
        let environment = try bridge.environment(surfaceID: surface)
        try JSONSerialization.data(withJSONObject: environment).write(to: info, options: .atomic)
        let deadline = Date().addingTimeInterval(45)
        while !FileManager.default.fileExists(atPath: info.path + ".finish") {
            guard Date() < deadline else { throw SSHSessionError.connectionUnavailable }
            let latest = manager.sessions.values.filter { $0.surfaceID == surface }.max { $0.createdAt < $1.createdAt }
            if let session = latest {
                try JSONSerialization.data(withJSONObject: ["state": session.state.rawValue, "directory": session.directory.path])
                    .write(to: URL(fileURLWithPath: info.path + ".status"), options: .atomic)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func read(_ handle: FileHandle, count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                throw SSHSessionError.connectionUnavailable
            }
            data.append(chunk)
        }
        return data
    }
}
