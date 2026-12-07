import Darwin
import Foundation

private final class ExtensionProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func cancel() { lock.lock(); value = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

enum ExtensionProcessError: Error { case invalid, failed, timeout, outputLimit }

/// Mechanism only: callers select fixed commands and map errors to their own protocol.
enum ExtensionProcess {
    struct Policy: Sendable {
        let inputLimit: Int
        let outputLimit: Int
        let timeout: TimeInterval
        var terminationGrace: TimeInterval = 0
        var bufferSize = 8192
        var idleMicroseconds: useconds_t = 2000
        var temporaryPrefix = "ion-extension-"
    }

    static func run(executable: URL, arguments: [String], input: Data = Data(), policy: Policy, environment: [String: String]? = nil, workingDirectory: URL? = nil) async throws -> Data {
        guard policy.inputLimit >= 0, input.count <= policy.inputLimit, policy.outputLimit > 0,
              policy.timeout > 0, policy.timeout.isFinite, policy.terminationGrace.isFinite,
              (0...2).contains(policy.terminationGrace), (1...65536).contains(policy.bufferSize),
              (1...50000).contains(policy.idleMicroseconds),
              policy.temporaryPrefix.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else {
            throw ExtensionProcessError.invalid
        }
        let cancellation = ExtensionProcessCancellation()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    do {
                        continuation.resume(returning: try execute(executable, arguments: arguments, input: input,
                            policy: policy, cancellation: cancellation, context: (environment, workingDirectory)))
                    } catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    private static func execute(_ executable: URL, arguments: [String], input: Data, policy: Policy, cancellation: ExtensionProcessCancellation, context: (environment: [String: String]?, directory: URL?)) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(policy.temporaryPrefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        let read = stdout.fileHandleForReading, errors = stderr.fileHandleForReading, write = stdin.fileHandleForWriting
        defer { try? read.close(); try? errors.close(); try? write.close() }
        if cancellation.cancelled { throw CancellationError() }
        let process = try ExtensionChildProcess(executable: executable, arguments: arguments,
            environment: context.environment ?? ["PATH": "/usr/bin:/bin", "HOME": directory.path, "TMPDIR": directory.path, "LANG": "en_US.UTF-8"],
            directory: context.directory ?? directory, stdin: stdin, stdout: stdout, stderr: stderr)
        defer { process.finish(grace: policy.terminationGrace) }
        for handle in [read, errors, write] {
            guard fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) >= 0 else { throw ExtensionProcessError.failed }
        }
        guard fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1) >= 0 else { throw ExtensionProcessError.failed }
        let deadline = ProcessInfo.processInfo.systemUptime + policy.timeout
        var output = Data(), errorCount = 0, offset = 0, writeClosed = false, eof = false, errorEOF = false
        var buffer = [UInt8](repeating: 0, count: policy.bufferSize)
        while true {
            if cancellation.cancelled { throw CancellationError() }
            if ProcessInfo.processInfo.systemUptime >= deadline { throw ExtensionProcessError.timeout }
            var progressed = false
            if !writeClosed {
                if offset < input.count {
                    let written = input.withUnsafeBytes { bytes in
                        Darwin.write(write.fileDescriptor, bytes.baseAddress!.advanced(by: offset), min(buffer.count, input.count - offset))
                    }
                    if written > 0 { offset += written; progressed = true } else if written < 0 && errno != EAGAIN && errno != EINTR { throw ExtensionProcessError.failed }
                }
                if offset == input.count { try? write.close(); writeClosed = true }
            }
            for (handle, isError) in [(read, false), (errors, true)] {
                if isError ? errorEOF : eof { continue }
                let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                if count > 0 {
                    progressed = true
                    if isError {
                        errorCount += count
                        guard errorCount <= 64 * 1024 else { throw ExtensionProcessError.outputLimit }
                    } else {
                        guard output.count + count <= policy.outputLimit else { throw ExtensionProcessError.outputLimit }
                        output.append(contentsOf: buffer.prefix(count))
                    }
                } else if count == 0 {
                    if isError { errorEOF = true } else { eof = true }
                } else if errno != EAGAIN && errno != EINTR { throw ExtensionProcessError.failed }
            }
            if !process.isRunning && eof && errorEOF { break }
            if !progressed { usleep(policy.idleMicroseconds) }
        }
        guard process.terminationStatus == 0, offset == input.count else { throw ExtensionProcessError.failed }
        return output
    }
}

/// Spawn into a new process group before any extension code runs. Keep the leader
/// unreaped until group cleanup so its PID cannot be reused by an unrelated process.
private final class ExtensionChildProcess {
    private let pid: pid_t
    private var status: Int32 = 0
    private var exited = false

    init(executable: URL, arguments: [String], environment: [String: String], directory: URL,
         stdin: Pipe, stdout: Pipe, stderr: Pipe) throws {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ExtensionProcessError.failed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw ExtensionProcessError.failed }
        defer { posix_spawnattr_destroy(&attributes) }
        for (source, target) in [(stdin.fileHandleForReading.fileDescriptor, STDIN_FILENO),
                                 (stdout.fileHandleForWriting.fileDescriptor, STDOUT_FILENO),
                                 (stderr.fileHandleForWriting.fileDescriptor, STDERR_FILENO)] {
            guard posix_spawn_file_actions_adddup2(&actions, source, target) == 0 else { throw ExtensionProcessError.failed }
        }
        let changedDirectory: Int32
        if #available(macOS 26.0, *) {
            changedDirectory = posix_spawn_file_actions_addchdir(&actions, directory.path)
        } else {
            changedDirectory = posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        }
        guard changedDirectory == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            throw ExtensionProcessError.failed
        }
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in argv + envp { free(pointer) } }
        var child: pid_t = 0
        let result = argv.withUnsafeBufferPointer { argv in
            envp.withUnsafeBufferPointer { envp in
                posix_spawn(&child, executable.path, &actions, &attributes,
                            UnsafeMutablePointer(mutating: argv.baseAddress!), UnsafeMutablePointer(mutating: envp.baseAddress!))
            }
        }
        guard result == 0 else { throw ExtensionProcessError.failed }
        pid = child
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
    }

    var isRunning: Bool {
        if exited { return false }
        var info = siginfo_t()
        if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid {
            status = info.si_code == CLD_EXITED ? info.si_status : -1
            exited = true
        }
        return !exited
    }
    var terminationStatus: Int32 { status }

    func finish(grace: TimeInterval) {
        // Also clean descendants when the leader has already exited.
        if grace > 0 {
            kill(-pid, SIGTERM)
            let deadline = ProcessInfo.processInfo.systemUptime + grace
            while isRunning && ProcessInfo.processInfo.systemUptime < deadline { usleep(10_000) }
        }
        kill(-pid, SIGKILL)
        var result: Int32 = 0
        while waitpid(pid, &result, 0) < 0 && errno == EINTR {}
    }
}
