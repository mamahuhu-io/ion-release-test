#if os(macOS)
import Darwin
import Foundation

/// OpenSSH owns all authentication. Attached channels must never silently log in again.
enum SSHMultiplexTransport {
    static func controlArguments(_ session: SSHSession, operation: String) -> [String] {
        (session.configurationFile.map { ["-F", $0.path] } ?? []) +
            ["-S", session.controlPath, "-O", operation, "--", session.alias]
    }

    static func isAvailable(_ session: SSHSession) -> Bool {
        guard (try? session.validateDirectory()) != nil else { return false }
        return runControl(session, operation: "check") == 0
    }

    static func stop(_ session: SSHSession) {
        guard (try? session.validateDirectory()) != nil else { return }
        _ = runControl(session, operation: "exit")
        session.removeDirectory()
    }

    /// ProxyCommand=false prevents OpenSSH's normal new-connection fallback,
    /// including the race between a successful check and opening the channel.
    static func subsystemArguments(_ session: SSHSession) -> [String] {
        (session.configurationFile.map { ["-F", $0.path] } ?? []) + [
            "-S", session.controlPath,
            "-o", "ControlMaster=no", "-o", "ControlPersist=no",
            "-o", "ProxyCommand=/usr/bin/false", "-o", "ProxyJump=none",
            "-o", "BatchMode=yes", "-o", "ClearAllForwardings=yes",
            "-o", "RemoteCommand=none", "-o", "RequestTTY=no",
            "-o", "SessionType=subsystem", "-T", "--", session.alias, "sftp",
        ]
    }

    static func openSFTP(_ session: SSHSession) throws -> SSHSubsystemChannel {
        guard isAvailable(session) else { throw SSHSessionError.connectionUnavailable }
        let channel = SSHSubsystemChannel(arguments: subsystemArguments(session))
        try channel.start()
        return channel
    }

    /// Control requests produce no user-facing logs and have a bounded lifetime.
    private static func runControl(_ session: SSHSession, operation: String) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = controlArguments(session, operation: operation)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return -1 }
        if finished.wait(timeout: .now() + 2) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            _ = finished.wait(timeout: .now() + 1)
            return -1
        }
        return process.terminationStatus
    }
}

/// A separate SFTP subsystem process. Closing it cannot terminate the master.
/// Created and started before sharing; shutdown is protected by closeLock.
final class SSHSubsystemChannel: @unchecked Sendable {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let closeLock = NSLock()
    private var closed = false

    var writer: FileHandle { input.fileHandleForWriting }
    var reader: FileHandle { output.fileHandleForReading }

    init(arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        // Protocol errors become EOF / process status; do not collect credentials or logs.
        process.standardError = FileHandle.nullDevice
    }

    func start() throws {
        try process.run()
        // Drop the parent's copies of child endpoints so EOF is observable.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }

    func close() {
        closeLock.lock()
        defer { closeLock.unlock() }
        guard !closed else { return }
        closed = true
        try? writer.close()
        try? reader.close()
        if process.isRunning { process.terminate() }
    }

    deinit { close() }
}
#endif
