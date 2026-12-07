import Foundation
import Testing
@testable import Ghostty

struct SSHSessionTests {
    @Test func isolatesConnectionsToTheSameHost() throws {
        let first = try SSHSession.create(alias: "prod")
        let second = try SSHSession.create(alias: "prod")
        defer { first.removeDirectory(); second.removeDirectory() }
        #expect(first.id != second.id)
        #expect(first.controlPath != second.controlPath)
        try first.validateDirectory()
        let permissions = try FileManager.default.attributesOfItem(atPath: first.directory.path)[.posixPermissions] as? Int
        #expect(permissions == 0o700)
    }

    @Test func rejectsCommandInjectionAndOptionAliases() {
        for alias in ["prod;whoami", "prod\nwhoami", "-V", "prod$(id)"] {
            #expect(throws: SSHHostStoreError.self) { try SSHSession.create(alias: alias) }
        }
    }

    @Test func refusesSymlinkAndPublicDirectoryCleanup() throws {
        let session = try SSHSession.create(alias: "prod")
        let target = try SSHSession.create(alias: "target")
        defer {
            try? FileManager.default.removeItem(at: session.directory)
            target.removeDirectory()
        }
        try FileManager.default.removeItem(at: session.directory)
        try FileManager.default.createSymbolicLink(at: session.directory, withDestinationURL: target.directory)
        #expect(throws: SSHSessionError.self) { try session.validateDirectory() }
        session.removeDirectory()
        #expect(FileManager.default.fileExists(atPath: target.directory.path))
        try FileManager.default.removeItem(at: session.directory)
        try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o755])
        #expect(throws: SSHSessionError.self) { try session.validateDirectory() }
        session.removeDirectory()
        #expect(FileManager.default.fileExists(atPath: session.directory.path))
    }

    @Test func channelCannotFallBackToNewAuthentication() throws {
        var session = try SSHSession.create(alias: "prod")
        defer { session.removeDirectory() }
        session.configurationFile = try session.emptyConfiguration()
        let args = SSHMultiplexTransport.subsystemArguments(session)
        #expect(Array(args.prefix(2)) == ["-F", session.configurationFile!.path])
        #expect(Array(SSHMultiplexTransport.controlArguments(session, operation: "check").prefix(2)) == ["-F", session.configurationFile!.path])
        #expect(args.contains("ProxyCommand=/usr/bin/false"))
        #expect(args.contains("ProxyJump=none"))
        #expect(args.contains("ControlMaster=no"))
        #expect(args.contains("BatchMode=yes"))
        #expect(args.suffix(3) == ["--", "prod", "sftp"])
        #expect(!SSHMultiplexTransport.isAvailable(session))
        #expect(throws: SSHSessionError.self) { try SSHMultiplexTransport.openSFTP(session) }
    }

    @Test @MainActor func bindsNewTerminalAndRejectsOverlappingConnection() throws {
        let manager = SSHSessionManager()
        defer { manager.shutdown() }
        let host = SSHHost(alias: "ion-test", source: URL(fileURLWithPath: "/tmp/config"))
        let session = try manager.prepare(host: host)
        let surface = UUID()
        manager.bind(sessionID: session.id, surfaceID: surface)
        #expect(manager.session(for: surface)?.id == session.id)
        #expect(manager.session(for: surface)?.state == .connecting)
        #expect(manager.session(for: UUID()) == nil)
        #expect(throws: SSHSessionError.self) { try manager.prepare(host: host, surfaceID: surface) }
        manager.release(surfaceID: surface)
        #expect(manager.session(for: surface) == nil)
    }
    @Test func interactiveSessionCreatesPrivateOverlayAndPreservesCustomCommand() throws {
        var session = try SSHSession.create(alias: "server-a")
        defer { session.removeDirectory() }
        let command = try session.interactiveInputCommand()
        #expect(command.hasPrefix("/bin/sh "))
        let overlay = session.directory.appendingPathComponent("interactive.conf")
        let config = try String(contentsOf: overlay, encoding: .utf8)
        #expect(config.contains("RequestTTY force"))
        #expect(config.contains("Include /etc/ssh/ssh_config"))
        #expect(config.contains("server-a"))
        let permissions = try FileManager.default.attributesOfItem(atPath: overlay.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        session.destination = SSHResolvedHost(hostname: "server.example", user: "user", port: 22,
                                             proxyJump: nil, identityFiles: [], remoteCommand: "tmux attach")
        #expect(try session.interactiveInputCommand() == session.trackingTerminalExit(session.inputCommand))
    }

    @Test func localWrapperMarksOnlyItsOwnInvocationAndPreservesExitStatus() throws {
        var session = try SSHSession.create(alias: "same-host")
        var other = try SSHSession.create(alias: "same-host")
        defer { session.removeDirectory(); other.removeDirectory() }
        session.state = .ready; other.state = .ready
        let stale = session
        #expect(stale.acceptsNewOperations)
        let command = try session.trackingTerminalExit("exit 7")
        for executable in ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/homebrew/bin/nu"] where FileManager.default.isExecutableFile(atPath: executable) {
            try? FileManager.default.removeItem(atPath: session.terminalExitPath)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = ["-c", command]
            try process.run(); process.waitUntilExit()
            #expect(process.terminationStatus == 7)
            #expect(session.terminalHasExited)
        }
        #expect(session.terminalHasExited)
        #expect(!stale.acceptsNewOperations)
        #expect(other.acceptsNewOperations)
        session.removeDirectory()
        #expect(!stale.acceptsNewOperations)
    }

    @Test @MainActor func closingReusedTerminalCancelsBothNewAndDrainingSessions() async throws {
        let registry = SFTPActivityRegistry()
        let manager = SSHSessionManager(registry: registry, monitorsAutomatically: false)
        defer { manager.shutdown() }
        let host = SSHHost(alias: "ion-test", source: URL(fileURLWithPath: "/tmp/config"))
        let surface = UUID()
        let first = try manager.prepare(host: host, surfaceID: surface)
        var cancellations = 0
        registry.register(id: UUID(), session: first) { cancellations += 1 }
        try Data().write(to: URL(fileURLWithPath: first.terminalExitPath))
        await manager.refresh()
        let second = try manager.prepare(host: host, surfaceID: surface)
        registry.register(id: UUID(), session: second) { cancellations += 1 }
        manager.release(surfaceID: surface)
        #expect(cancellations == 2)
        #expect(manager.sessions.isEmpty && !registry.hasActivities)
    }

    @Test @MainActor func failedSSHProcessDoesNotLeaveAFilesSessionAndAllowsNextAlias() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        defer { manager.shutdown() }
        let surface = UUID()
        let destination = SSHHostStore.parseResolvedConfig("hostname 192.0.2.10\nuser fixture\nport 22\n")
        let session = try manager.prepare(host: SSHHost(alias: "A2", source: URL(fileURLWithPath: "/tmp/fixture-config")), surfaceID: surface, destination: destination)
        _ = try session.trackingTerminalExit("/usr/bin/false")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [session.directory.appendingPathComponent("terminal.sh").path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus != 0 && session.terminalHasExited)
        #expect(manager.session(for: surface) == nil)
        await manager.refresh()
        #expect(manager.sessions.isEmpty)
        let next = try manager.prepare(host: SSHHost(alias: "A5", source: URL(fileURLWithPath: "/tmp/fixture-config")), surfaceID: surface, destination: destination)
        #expect(manager.session(for: surface)?.id == next.id)
        try Data().write(to: URL(fileURLWithPath: next.terminalExitPath))
        await manager.refresh()
        #expect(manager.session(for: surface) == nil && manager.sessions.isEmpty)
    }

    @Test @MainActor func endedEstablishedHistoryIsNotTheCurrentTerminalSession() async throws {
        let manager = SSHSessionManager(monitorsAutomatically: false)
        defer { manager.shutdown() }
        let surface = UUID()
        var session = try manager.prepare(host: SSHHost(alias: "past-host", source: URL(fileURLWithPath: "/tmp/fixture-config")), surfaceID: surface,
            destination: SSHHostStore.parseResolvedConfig("hostname 192.0.2.10\nuser fixture\nport 22\n"))
        session.state = .ready
        _ = manager.attachConfiguration(session)
        try Data().write(to: URL(fileURLWithPath: session.terminalExitPath))
        await manager.refresh()
        #expect(manager.sessions[session.id]?.state == .ended)
        #expect(manager.sessions[session.id]?.hasEstablishedConnection == true)
        #expect(manager.session(for: surface) == nil)
    }

    @Test @MainActor func terminalExitDrainsBeforeClosingAndAllowsFreshLogin() async throws {
        let registry = SFTPActivityRegistry()
        let manager = SSHSessionManager(registry: registry, monitorsAutomatically: false)
        defer { manager.shutdown() }
        let host = SSHHost(alias: "ion-test", source: URL(fileURLWithPath: "/tmp/config"))
        let surface = UUID()
        let session = try manager.prepare(host: host, surfaceID: surface)
        let activity = UUID()
        var cancelled = false
        registry.register(id: activity, session: session) { cancelled = true }
        try Data().write(to: URL(fileURLWithPath: session.terminalExitPath))
        await manager.refresh()
        #expect(manager.sessions[session.id]?.state == .draining)
        #expect(!cancelled)
        let next = try manager.prepare(host: host, surfaceID: surface)
        #expect(manager.session(for: surface)?.id == next.id)
        #expect(manager.sessions[session.id]?.state == .draining)
        #expect(!cancelled)
        registry.remove(id: activity)
        await manager.refresh()
        #expect(manager.sessions[session.id]?.state == .ended)
        await manager.refresh()
        #expect(manager.sessions[session.id]?.state == .ended)
        #expect(!cancelled)
    }

}

/// Give injected file-service tests real private session directories and deterministic cleanup.
final class SFTPTestSessionFactory {
    private var sessions: [SSHSession] = []
    func ready(alias: String) -> SSHSession {
        do {
            var session = try SSHSession.create(alias: alias)
            session.state = .ready
            session.surfaceID = UUID()
            sessions.append(session)
            return session
        } catch { fatalError("Cannot create test SSH session: \(error)") }
    }
    deinit { sessions.forEach { $0.removeDirectory() } }
}
