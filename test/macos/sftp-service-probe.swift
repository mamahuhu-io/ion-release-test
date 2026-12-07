import CryptoKit
import Combine
import Darwin
import Foundation

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SFTPTransferProgress] = []
    func append(_ value: SFTPTransferProgress) { lock.lock(); values.append(value); lock.unlock() }
    var snapshot: [SFTPTransferProgress] { lock.lock(); defer { lock.unlock() }; return values }
}

private final class PerformanceProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var last = ProcessInfo.processInfo.systemUptime
    private var phase = "setup"
    private var seconds: [String: Double] = [:]
    func append(_ progress: SFTPTransferProgress) {
        lock.lock(); defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        seconds[phase, default: 0] += now - last; last = now
        switch progress.phase {
        case .transferring: phase = "transfer"
        case .verifying: phase = progress.verification?.stage.rawValue ?? "verification"
        case .committing: phase = "commit"
        case .completed: phase = "finishing"
        }
    }
    func finish() -> [String: Double] {
        lock.lock(); defer { lock.unlock() }
        seconds[phase, default: 0] += ProcessInfo.processInfo.systemUptime - last
        return seconds
    }
}

private final class PerformanceCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Error>?
    private var requested: Double?
    func install(_ task: Task<Void, Error>) { lock.lock(); self.task = task; lock.unlock() }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        if requested == nil { requested = ProcessInfo.processInfo.systemUptime; task?.cancel() }
    }
    var responseSeconds: Double? {
        lock.lock(); defer { lock.unlock() }
        return requested.map { ProcessInfo.processInfo.systemUptime - $0 }
    }
}

@main
struct SFTPServiceProbe {
    static func main() async {
        do {
            let args = CommandLine.arguments
            guard args.count == 5 else { fatalError("alias directory local-root mode") }
            let session = SSHSession(id: UUID(), alias: args[1], directory: URL(fileURLWithPath: args[2]), createdAt: Date())
            let local = URL(fileURLWithPath: args[3])
            let mode = args[4]
            if mode == "performance" { try await performance(session: session, local: local) } else if mode == "conflicts" { try await conflicts(session: session, local: local) } else if mode == "resume" { try await resumeTransfers(session: session, local: local) } else if mode == "sync" { try await sync(session: session, local: local) } else if mode == "recursive" { try await recursive(session: session, local: local) } else if mode == "batches" { try await batches(session: session, local: local) } else if mode == "memory" { try await memory(session: session, local: local) } else if mode == "source-change" { try await sourceChange(session: session, local: local) } else if mode == "files" { try await files(session: session, local: local) } else if mode == "queue" { try await queue(session: session, local: local) } else if mode == "browser" { try await browser(session: session, local: local) } else { try await faults(session: session, local: local, mode: mode) }
            print("PASS \(mode)")
        } catch {
            FileHandle.standardError.write(Data("SFTP verification failed: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    private static func performance(session: SSHSession, local: URL) async throws {
        var session = session; session.state = .ready
        let fixture = local.deletingLastPathComponent()
        let working = local.appendingPathComponent("performance")
        try FileManager.default.createDirectory(at: working, withIntermediateDirectories: false)
        let client = try await SFTPClient.connect(session: session, timeout: 30)
        let remote = try SFTPPath("/performance")
        try await client.createDirectory(remote)
        let baseline = try peakResidentBytes()
        var results: [[String: Any]] = []
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry())
        func counters() -> [String: Int64] {
            guard let data = try? Data(contentsOf: fixture.appendingPathComponent("performance-payload.json")),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [String: Int64] else { return [:] }
            return values
        }
        func measure(_ name: String, bytes: Int, delay: Int = 0,
                     operation: (PerformanceProgress) async throws -> Void) async throws {
            let before = counters(), progress = PerformanceProgress(), start = ProcessInfo.processInfo.systemUptime
            try await operation(progress)
            let elapsed = ProcessInfo.processInfo.systemUptime - start, after = counters()
            let row: [String: Any] = ["scenario": name, "file_bytes": bytes, "injected_per_read_write_ms": delay,
                "total_seconds": elapsed, "phase_seconds": progress.finish(),
                "server_payload_read_bytes": (after["read"] ?? 0) - (before["read"] ?? 0),
                "server_payload_written_bytes": (after["write"] ?? 0) - (before["write"] ?? 0),
                "peak_rss_bytes": try peakResidentBytes()]
            results.append(row)
            print("PERF " + String(data: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), encoding: .utf8)!)
        }
        func create(_ name: String, size: Int) throws -> URL {
            let url = working.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: UInt64(size))
            try file.seek(toOffset: 0)
            if size > 0 { try file.write(contentsOf: Data(repeating: 123, count: min(size, 32768))) }
            return url
        }
        func request(_ upload: Bool, file: URL, name: String) throws -> SFTPResumeRequest {
            let path = try remote.appending(component: Data(name.utf8))
            let operation: SFTPTransferJob.Operation = upload ? .upload(file, path) : .download(path, file)
            return try SFTPResumeRequest(job: .init(id: UUID(), session: session, operation: operation, accessURL: file))!
        }
        do {
            if ProcessInfo.processInfo.environment["ION_SFTP_PERFORMANCE_SMALL_ONLY"] != "1" {
                for size in [0, 1024 * 1024, 100 * 1024 * 1024, 1024 * 1024 * 1024] {
                    let name = "file-\(size)", source = try create("file-\(size)", size: size)
                    let upload = try request(true, file: source, name: name)
                    try await measure("upload", bytes: size) { progress in
                        try await client.transferResumable(upload, control: SFTPTransferControl(), progress: progress.append)
                    }
                    let target = working.appendingPathComponent(name + "-download")
                    let download = try request(false, file: target, name: name)
                    try await measure("download", bytes: size) { progress in
                        try await client.transferResumable(download, control: SFTPTransferControl(), progress: progress.append)
                    }
                    try expect(hash(source) == hash(target), "Performance roundtrip digest mismatch")
                }
                let source = working.appendingPathComponent("file-1048576")
                for delay in [0, 5] {
                    try String(delay).write(to: fixture.appendingPathComponent("performance-delay-ms"), atomically: true, encoding: .utf8)
                    try await measure("sha256-remote", bytes: 1048576, delay: delay) { _ in
                        let digest = try await client.verificationDigest(remote.appending(component: Data("file-1048576".utf8)), progress: { _, _ in })
                        try expect(digest == Data(hash(source)), "Performance digest mismatch")
                    }
                    if delay > 0 {
                        let up = try request(true, file: source, name: "latency-full")
                        try await measure("upload", bytes: 1048576, delay: delay) { progress in
                            try await client.transferResumable(up, control: SFTPTransferControl(), progress: progress.append)
                        }
                        let target = working.appendingPathComponent("latency-full-download")
                        let down = try request(false, file: target, name: "latency-full")
                        try await measure("download", bytes: 1048576, delay: delay) { progress in
                            try await client.transferResumable(down, control: SFTPTransferControl(), progress: progress.append)
                        }
                        try expect(hash(source) == hash(target), "Latency transfer digest mismatch")
                    }
                    let control = SFTPTransferControl(), name = "resume-\(delay)"
                    let upload = try request(true, file: source, name: name)
                    var pausedAt: Double = 0
                    let began = ProcessInfo.processInfo.systemUptime
                    do {
                        try await client.transferResumable(upload, control: control) { value in
                            if value.phase == .transferring, value.bytesTransferred >= 524288 { _ = control.requestPause() }
                        }
                        throw SFTPError.localIO("Pause was not observed")
                    } catch SFTPResumeError.paused { pausedAt = ProcessInfo.processInfo.systemUptime - began }
                    control.reset()
                    try await measure("resume-upload", bytes: 1048576, delay: delay) { progress in
                        try await client.transferResumable(upload, control: control, progress: progress.append)
                    }
                    results.append(["scenario": "pause-upload", "injected_per_read_write_ms": delay, "preparation_and_half_transfer_seconds": pausedAt])
                    let downControl = SFTPTransferControl(), target = working.appendingPathComponent("resume-down-\(delay)")
                    let download = try request(false, file: target, name: name)
                    do {
                        try await client.transferResumable(download, control: downControl) { value in
                            if value.phase == .transferring, value.bytesTransferred >= 524288 { _ = downControl.requestPause() }
                        }
                        throw SFTPError.localIO("Download pause was not observed")
                    } catch SFTPResumeError.paused {}
                    downControl.reset()
                    try await measure("resume-download", bytes: 1048576, delay: delay) { progress in
                        try await client.transferResumable(download, control: downControl, progress: progress.append)
                    }
                    try expect(hash(source) == hash(target), "Performance resume digest mismatch")
                }
                try "0".write(to: fixture.appendingPathComponent("performance-delay-ms"), atomically: true, encoding: .utf8)
                let syncRoot = working.appendingPathComponent("sync")
                try FileManager.default.createDirectory(at: syncRoot, withIntermediateDirectories: false)
                let syncSource = syncRoot.appendingPathComponent("file")
                try Data(repeating: 65, count: 1048576).write(to: syncSource)
                let syncRemote = try SFTPPath("/performance-sync")
                try await client.createDirectory(syncRemote)
                let oldSource = try create("old", size: 1048576)
                try await client.upload(local: oldSource, to: syncRemote.appending(component: Data("file".utf8)), progress: { _ in })
                var plan: SFTPSyncPlan?
                try await measure("sha256-sync-preview", bytes: 1048576) { _ in
                    plan = try await SFTPDirectorySyncPlanner().build(localRoot: syncRoot, remoteRoot: syncRemote, direction: .upload,
                        options: .init(comparesContents: true), session: session, client: client)
                }
                try await measure("sync-update", bytes: 1048576) { progress in
                    let observer = queue.$jobs.sink { jobs in if let value = jobs.last?.progress { progress.append(value) } }
                    defer { observer.cancel() }
                    let id = try queue.enqueueSynchronization(plan!)
                    let job = queue.jobs(in: id).first!
                    try await waitForQueue(queue, id: job.id, state: .completed)
                }
            }
            let cancellation = PerformanceCancellation(), cancelControl = SFTPTransferControl()
            let cancelSource = try create("cancel-source", size: 1048576)
            let cancelRequest = try request(true, file: cancelSource, name: "cancel")
            let cancelTask = Task {
                try await client.transferResumable(cancelRequest, control: cancelControl) { value in
                    if value.phase == .transferring, value.bytesTransferred >= 524288 { cancellation.cancel() }
                }
            }
            cancellation.install(cancelTask)
            do { try await cancelTask.value; throw SFTPError.localIO("Cancellation was not observed") } catch is CancellationError {} catch SFTPError.cancelled {}
            guard let response = cancellation.responseSeconds, let partial = cancelControl.record else { throw SFTPError.localIO("Missing cancellation checkpoint") }
            results.append(["scenario": "cancel-upload", "response_seconds": response])
            await client.close() // A cancelled request poisons only this SFTP channel.
            let cleanup = try await SFTPClient.connect(session: session)
            do { try await cleanup.discardResume(partial); await cleanup.close() } catch { await cleanup.close(); throw error }
            let small = working.appendingPathComponent("small")
            for index in 0..<1000 {
                let folder = small.appendingPathComponent("level-\(index % 10)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(repeating: UInt8(index % 251), count: 1024).write(to: folder.appendingPathComponent("file-\(index)"))
            }
            var heartbeatCount = 0, maximumHeartbeatGap = 0.0
            let heartbeat = Task { @MainActor in
                var previous = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 16_000_000) } catch { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    maximumHeartbeatGap = max(maximumHeartbeatGap, now - previous); previous = now; heartbeatCount += 1
                }
            }
            try await measure("1000-small-nested-upload", bytes: 1024000) { _ in
                let id = try queue.uploadRecursively([small], directory: remote, session: session)
                let deadline = Date().addingTimeInterval(300)
                while queue.batches.first(where: { $0.id == id })?.scanState.isActive == true || queue.jobs(in: id).contains(where: { $0.state.isActive }) {
                    guard Date() < deadline else { throw SFTPError.timeout }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                try expect(queue.jobs(in: id).filter { $0.state == .completed }.count == 1011, "Nested performance batch incomplete")
            }
            heartbeat.cancel(); await heartbeat.value
            results.append(["scenario": "main-actor-heartbeat-during-small-upload", "callbacks": heartbeatCount,
                "maximum_gap_seconds": maximumHeartbeatGap])
            let downloadFolder = working.appendingPathComponent("small-download")
            try FileManager.default.createDirectory(at: downloadFolder, withIntermediateDirectories: false)
            try await measure("1000-small-nested-download", bytes: 1024000) { _ in
                let entry = SFTPEntry(filename: Data("small".utf8), attributes: .init(permissions: 0o040755))
                let id = try queue.downloadRecursively([entry], directory: remote, folder: downloadFolder, session: session)
                let deadline = Date().addingTimeInterval(300)
                while queue.batches.first(where: { $0.id == id })?.scanState.isActive == true || queue.jobs(in: id).contains(where: { $0.state.isActive }) {
                    guard Date() < deadline else { throw SFTPError.timeout }
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                try expect(queue.jobs(in: id).filter { $0.state == .completed }.count == 1011, "Nested download benchmark incomplete")
            }
            for index in 0..<1000 {
                let relative = "level-\(index % 10)/file-\(index)"
                let target = fixture.appendingPathComponent("home/performance/small").appendingPathComponent(relative)
                try expect(hash(small.appendingPathComponent(relative)) == hash(target), "Nested benchmark digest mismatch")
                try expect(hash(small.appendingPathComponent(relative)) == hash(downloadFolder.appendingPathComponent("small").appendingPathComponent(relative)), "Nested download digest mismatch")
            }
            let stats: [String: Any] = ["results": results, "baseline_peak_rss_bytes": baseline,
                "peak_rss_bytes": try peakResidentBytes(), "peak_growth_bytes": max(0, try peakResidentBytes() - baseline)]
            try JSONSerialization.data(withJSONObject: stats, options: [.prettyPrinted, .sortedKeys]).write(to: local.appendingPathComponent("performance-stats.json"))
            await client.close()
        } catch { await client.close(); throw error }
    }

    @MainActor
    private static func resumeTransfers(session: SSHSession, local: URL) async throws {
        var session = session; session.state = .ready
        let home = local.deletingLastPathComponent().appendingPathComponent("home")
        let local = local.appendingPathComponent("resume-local")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: false)
        let remoteRoot = try SFTPPath("/resume-root")
        let initial = try await SFTPClient.connect(session: session)
        try await initial.createDirectory(remoteRoot); await initial.close()
        let bytes = Data((0..<(4 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 / 97) })
        let input = local.appendingPathComponent("resume-input.bin")
        try bytes.write(to: input)
        func request(_ upload: Bool, name: String, file: URL? = nil, replace: Bool = false) throws -> SFTPResumeRequest {
            let remote = try remoteRoot.appending(component: Data(name.utf8))
            let target = file ?? (upload ? input : local.appendingPathComponent(name))
            let operation: SFTPTransferJob.Operation = upload ? .upload(target, remote) : .download(remote, target)
            var job = SFTPTransferJob(id: UUID(), session: session, operation: operation, accessURL: target)
            job.overwrite = replace ? .replace : .failIfExists
            return try SFTPResumeRequest(job: job)!
        }
        func transfer(_ request: SFTPResumeRequest, _ control: SFTPTransferControl, stopAt: UInt64? = nil) async throws -> Bool {
            let client = try await SFTPClient.connect(session: session)
            do {
                try await client.transferResumable(request, control: control) { progress in
                    if let stopAt, progress.phase == .transferring, progress.bytesTransferred >= stopAt { _ = control.requestPause() }
                }
                await client.close(); return true
            } catch SFTPResumeError.paused { await client.close(); return false } catch { await client.close(); throw error }
        }
        func paused(_ request: SFTPResumeRequest) async throws -> SFTPTransferControl {
            let control = SFTPTransferControl()
            try expect(try await !transfer(request, control, stopAt: 1048576), "Pause must stop before commit")
            try expect(control.record?.offset == 1048576, "Checkpoint must use acknowledged bytes")
            return control
        }
        func refused(_ request: SFTPResumeRequest, _ control: SFTPTransferControl) async throws {
            control.reset()
            do { _ = try await transfer(request, control); throw SFTPError.localIO("Unsafe resume was accepted") } catch SFTPResumeError.invalid { }
        }
        func remoteFile(_ path: SFTPPath) -> URL { home.appendingPathComponent(String(bytes: path.bytes.dropFirst(), encoding: .utf8)!) }
        func mutate(_ file: URL, at offset: UInt64 = 0) throws {
            let before = try FileManager.default.attributesOfItem(atPath: file.path)
            let handle = try FileHandle(forUpdating: file); defer { try? handle.close() }
            try handle.seek(toOffset: offset); try handle.write(contentsOf: Data([0xff, 0xfe, 0xfd]))
            if let date = before[.modificationDate] { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
        }
        let upload = try request(true, name: "uploaded.bin"), uploadControl = try await paused(upload)
        try expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("resume-root/uploaded.bin").path), "Pause must not publish a target")
        uploadControl.reset()
        try expect(try await !transfer(upload, uploadControl, stopAt: 2097152), "Second upload pause")
        uploadControl.reset(); try expect(try await transfer(upload, uploadControl), "Upload resume")
        try expect(try Data(contentsOf: home.appendingPathComponent("resume-root/uploaded.bin")) == bytes, "Resumed upload SHA/content mismatch")
        let download = try request(false, name: "uploaded.bin"), downControl = try await paused(download)
        try expect(!FileManager.default.fileExists(atPath: download.local.url.path), "Download pause must not publish")
        downControl.reset(); try expect(try await !transfer(download, downControl, stopAt: 2097152), "Second download pause")
        downControl.reset(); try expect(try await transfer(download, downControl), "Download resume")
        try expect(try Data(contentsOf: download.local.url) == bytes, "Resumed download mismatch")

        let badUpload = try request(true, name: "bad-prefix.bin"), badControl = try await paused(badUpload)
        guard case .remote(let path) = badControl.record!.temporary else { fatalError() }
        try mutate(remoteFile(path)); try await refused(badUpload, badControl)
        let cleanupClient = try await SFTPClient.connect(session: session)
        do { try await cleanupClient.discardResume(badControl.record!); throw SFTPError.localIO("Modified partial was deleted") } catch SFTPResumeError.invalid { }
        try expect(FileManager.default.fileExists(atPath: remoteFile(path).path), "Foreign/modified partial must remain")
        await cleanupClient.close()

        let replacedDownload = try request(false, name: "uploaded.bin", file: local.appendingPathComponent("replaced-local"))
        let replacedControl = try await paused(replacedDownload)
        guard case .local(let temp) = replacedControl.record!.temporary else { fatalError() }
        let copy = try Data(contentsOf: temp.url); try copy.write(to: temp.url, options: .atomic)
        try await refused(replacedDownload, replacedControl)

        let changedSource = try request(true, name: "source-change-resume.bin"), sourceControl = try await paused(changedSource)
        try mutate(input, at: 3 * 1048576); try await refused(changedSource, sourceControl)
        try bytes.write(to: input)
        let remoteChanged = try request(false, name: "uploaded.bin", file: local.appendingPathComponent("changed-remote-output"))
        let remoteChangedControl = try await paused(remoteChanged)
        try mutate(home.appendingPathComponent("resume-root/uploaded.bin"), at: 3 * 1048576)
        try await refused(remoteChanged, remoteChangedControl)
        try bytes.write(to: home.appendingPathComponent("resume-root/uploaded.bin"))

        let existing = home.appendingPathComponent("resume-root/target-change.bin")
        try Data("old".utf8).write(to: existing)
        let changedTarget = try request(true, name: "target-change.bin", replace: true), targetControl = try await paused(changedTarget)
        try Data("new".utf8).write(to: existing); try await refused(changedTarget, targetControl)
        try expect(try Data(contentsOf: existing) == Data("new".utf8), "Changed target was overwritten")

        let truncated = try request(false, name: "uploaded.bin", file: local.appendingPathComponent("truncated-output"))
        let truncatedControl = try await paused(truncated)
        guard case .local(let partial) = truncatedControl.record!.temporary else { fatalError() }
        let handle = try FileHandle(forUpdating: partial.url); try handle.truncate(atOffset: 32768); try handle.close()
        try await refused(truncated, truncatedControl)

        let interrupted = try request(true, name: "interrupted.bin"), interruptedControl = SFTPTransferControl()
        let interruptedClient = try await SFTPClient.connect(session: session)
        do {
            try await interruptedClient.transferResumable(interrupted, control: interruptedControl) { progress in
                if progress.phase == .transferring, progress.bytesTransferred >= 1048576 { Task { await interruptedClient.close() } }
            }
            throw SFTPError.localIO("Channel interruption did not occur")
        } catch { try expect(interruptedControl.record != nil && !interruptedControl.isCommitting, "Interrupted transfer lost its checkpoint") }
        interruptedControl.reset(); try expect(try await transfer(interrupted, interruptedControl), "Channel recovery resume")
        try expect(try Data(contentsOf: home.appendingPathComponent("resume-root/interrupted.bin")) == bytes, "Interrupted upload recovery mismatch")

        let interruptedDown = try request(false, name: "uploaded.bin", file: local.appendingPathComponent("interrupted-download"))
        let interruptedDownControl = SFTPTransferControl(), interruptedDownClient = try await SFTPClient.connect(session: session)
        do {
            try await interruptedDownClient.transferResumable(interruptedDown, control: interruptedDownControl) { progress in
                if progress.phase == .transferring, progress.bytesTransferred >= 1048576 { Task { await interruptedDownClient.close() } }
            }
            throw SFTPError.localIO("Download channel interruption did not occur")
        } catch { try expect(interruptedDownControl.record != nil && !interruptedDownControl.isCommitting, "Interrupted download lost its checkpoint") }
        interruptedDownControl.reset()
        try expect(try await transfer(interruptedDown, interruptedDownControl), "Download channel recovery resume")
        try expect(try Data(contentsOf: interruptedDown.local.url) == bytes, "Interrupted download recovery mismatch")

        let cancelRequest = try request(true, name: "cancel-retained.bin"), cancelControl = try await paused(cancelRequest)
        let cancellingClient = try await SFTPClient.connect(session: session)
        let cancelPath = cancelControl.record!.temporary.displayName
        try await cancellingClient.discardResume(cancelControl.record!); await cancellingClient.close()
        try expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(String(cancelPath.dropFirst())).path), "Owned paused partial was not cleaned")

        // Exercise the real queue: paused children release a slot and remain unresolved.
        let queue = SFTPTransferQueue(concurrency: 1)
        let id = try queue.enqueue(.upload(input, remoteRoot.appending(component: Data("queue-resume.bin".utf8))), session: session)
        let deadline = Date().addingTimeInterval(30)
        while queue.jobs.first(where: { $0.id == id })?.supportsPause != true || (queue.jobs.first(where: { $0.id == id })?.progress?.bytesTransferred ?? 0) == 0 {
            guard Date() < deadline else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000)
        }
        queue.pause(id)
        while queue.jobs.first(where: { $0.id == id })?.state != .paused {
            guard Date() < deadline else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000)
        }
        let next = try queue.enqueue(.createDirectory(remoteRoot.appending(component: Data("while-paused".utf8))), session: session)
        while queue.jobs.first(where: { $0.id == next })?.state.isActive == true {
            guard Date() < deadline else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000)
        }
        try expect(queue.jobs.first(where: { $0.id == next })?.state == .completed, "Paused transfer held its execution slot")
        queue.resume(id, session: session)
        while queue.jobs.first(where: { $0.id == id })?.state.isActive == true {
            guard Date() < deadline else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000)
        }
        try expect(queue.jobs.first(where: { $0.id == id })?.state == .completed, "Queue resume failed")
        try expect(try Data(contentsOf: home.appendingPathComponent("resume-root/queue-resume.bin")) == bytes, "Queue resume contents")

        func wait(_ condition: () -> Bool) async throws {
            let limit = Date().addingTimeInterval(30)
            while !condition() {
                guard Date() < limit else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        let registry = SFTPActivityRegistry(), lifecycleQueue = SFTPTransferQueue(concurrency: 1, registry: SFTPActivityRegistry())
        // Existing destination needs fresh consent after Resume; cancelling then cleans its partial.
        let original = home.appendingPathComponent("resume-root/queue-existing.bin")
        try Data("keep original".utf8).write(to: original)
        let replacement = try lifecycleQueue.enqueue(.upload(input, remoteRoot.appending(component: Data("queue-existing.bin".utf8))), session: session)
        try await wait { lifecycleQueue.jobs.first { $0.id == replacement }?.state == .awaitingOverwrite }
        lifecycleQueue.replace(replacement, session: session)
        try await wait { (lifecycleQueue.jobs.first { $0.id == replacement }?.progress?.bytesTransferred ?? 0) > 0 }
        lifecycleQueue.pause(replacement)
        try await wait { lifecycleQueue.jobs.first { $0.id == replacement }?.state == .paused }
        let retainedPath = lifecycleQueue.jobs.first { $0.id == replacement }!.partialPath!
        lifecycleQueue.resume(replacement, session: session)
        try await wait { lifecycleQueue.jobs.first { $0.id == replacement }?.state == .awaitingOverwrite }
        lifecycleQueue.cancel(replacement)
        try await wait { lifecycleQueue.jobs.first { $0.id == replacement }?.state == .cancelled }
        try expect(try Data(contentsOf: original) == Data("keep original".utf8), "Resume inherited old overwrite consent")
        try expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(String(retainedPath.dropFirst())).path), "Queue cancel did not clean retained partial")

        // A synchronization Update already authorizes replacement only while snapshots remain valid.
        for direction in [SFTPTransferBatch.Direction.upload, .download] {
            let name = direction == .upload ? "sync-upload" : "sync-download"
            let source = local.appendingPathComponent(name), remoteRoot = try SFTPPath("/" + name)
            let remoteFile = home.appendingPathComponent(name + "/file.bin")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: remoteFile.deletingLastPathComponent(), withIntermediateDirectories: false)
            let localFile = source.appendingPathComponent("file.bin")
            try (direction == .upload ? bytes : Data("old local".utf8)).write(to: localFile)
            try (direction == .download ? bytes : Data("old remote".utf8)).write(to: remoteFile)
            let client = try await SFTPClient.connect(session: session)
            let plan = try await SFTPDirectorySyncPlanner().build(localRoot: source, remoteRoot: remoteRoot, direction: direction,
                options: .init(comparesContents: true), session: session, client: client)
            await client.close()
            let queue = SFTPTransferQueue(concurrency: 1), batch = try queue.enqueueSynchronization(plan)
            let file = queue.jobs(in: batch).first { $0.synchronizationAction == .update }!.id
            try await wait { (queue.jobs.first { $0.id == file }?.progress?.bytesTransferred ?? 0) > 0 }
            queue.pause(file); try await wait { queue.jobs.first { $0.id == file }?.state == .paused }
            try expect(queue.jobs.first { $0.id == file }?.partialPath != nil, "Sync update did not retain a checkpoint")
            queue.resume(file, session: session)
            try await wait { !queue.jobs(in: batch).contains { $0.state.isActive } || queue.jobs(in: batch).contains { $0.resumeNeedsAttention } }
            try expect(queue.jobs.first { $0.id == file }?.state == .completed, "Synchronization Update failed after resume")
            try expect(try Data(contentsOf: localFile) == bytes && Data(contentsOf: remoteFile) == bytes, "Sync update resume changed file contents")
        }

        let exitQueue = SFTPTransferQueue(concurrency: 1, registry: registry)
        let exiting = try exitQueue.enqueue(.upload(input, remoteRoot.appending(component: Data("exit-paused.bin".utf8))), session: session)
        try await wait { (exitQueue.jobs.first?.progress?.bytesTransferred ?? 0) > 0 }
        exitQueue.pause(exiting); try await wait { exitQueue.jobs.first?.state == .paused }
        let exitPath = exitQueue.jobs.first!.partialPath!
        registry.terminalExited(sessionID: session.id)
        try await wait { exitQueue.jobs.first?.state == .cancelled && !registry.hasActivity(sessionID: session.id) }
        try expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(String(exitPath.dropFirst())).path), "Terminal exit left owned paused partial")

        let syncSource = local.appendingPathComponent("mirror-source"), syncRoot = try SFTPPath("/resume-mirror")
        try FileManager.default.createDirectory(at: syncSource, withIntermediateDirectories: false)
        try bytes.write(to: syncSource.appendingPathComponent("copy.bin"))
        let syncClient = try await SFTPClient.connect(session: session)
        try await syncClient.createDirectory(syncRoot)
        let extra = home.appendingPathComponent("resume-mirror/target-only")
        try Data("must remain while paused".utf8).write(to: extra)
        let mirror = try await SFTPDirectorySyncPlanner().build(localRoot: syncSource, remoteRoot: syncRoot, direction: .upload,
            options: .init(deletesTargetOnly: true), session: session, client: syncClient)
        await syncClient.close()
        let mirrorQueue = SFTPTransferQueue(concurrency: 1), batch = try mirrorQueue.enqueueSynchronization(mirror, deletionConfirmed: true)
        try await wait { mirrorQueue.jobs(in: batch).contains { ($0.progress?.bytesTransferred ?? 0) > 0 } }
        let copying = mirrorQueue.jobs(in: batch).first { $0.isFileTransfer }!.id
        mirrorQueue.pause(copying); try await wait { mirrorQueue.jobs.first { $0.id == copying }?.state == .paused }
        try expect(mirrorQueue.jobs(in: batch).first { $0.synchronization?.item.action == .delete }?.state == .queued,
            "Mirror deletion started before paused copy finished")
        try expect(FileManager.default.fileExists(atPath: extra.path) && !SFTPBatchSummary(mirrorQueue.jobs(in: batch)).isFinishedSuccessfully,
            "Paused mirror was marked complete or deleted target")
        mirrorQueue.cancel(copying)
        try await wait { !mirrorQueue.jobs(in: batch).contains { $0.state.isActive } }
        try expect(FileManager.default.fileExists(atPath: extra.path), "Mirror deleted target after copy cancellation")
        let closing = try request(true, name: "close-failure.bin"), closingControl = SFTPTransferControl()
        try Data().write(to: local.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("resume-close-failure"))
        do {
            _ = try await transfer(closing, closingControl)
            throw SFTPError.localIO("Close failure was ignored before rename")
        } catch SFTPError.server(let code, _) { try expect(code == 4, "Unexpected close failure status") }
        try expect(closingControl.isCommitting && !closingControl.requestPause(), "Finalization must refuse late pause")
        try expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent("resume-root/close-failure.bin").path), "Close failure published a destination")
        let finalCleanup = try await SFTPClient.connect(session: session)
        try await finalCleanup.discardResume(closingControl.record!); await finalCleanup.close()
        print("PASS resume: upload/download repeated pause, both channel recovery directions, changed source/target/prefix, local inode replacement, truncation, cancel, fresh consent, terminal exit, mirror barrier")
    }

    @MainActor
    private static func conflicts(session: SSHSession, local: URL) async throws {
        var session = session; session.state = .ready
        let root = local.appendingPathComponent("conflict-local")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("source.txt")
        try Data("old".utf8).write(to: source)
        let client = try await SFTPClient.connect(session: session)
        let remote = try SFTPPath("/conflict-review")
        try await client.createDirectory(remote)
        for name in ["a", "b", "c"] { try await client.upload(local: source, to: remote.appending(component: Data(name.utf8))) }
        try Data("new contents".utf8).write(to: source)
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry())
        func batch(_ names: [String]) throws -> UUID {
            try queue.enqueueBatch(names.map { .init(operation: .upload(source, try remote.appending(component: Data($0.utf8)))) },
                session: session, direction: .upload, sourceDirectories: [root.path], destinationDirectory: remote.displayName)
        }
        func wait(_ condition: () -> Bool) async throws {
            let limit = Date().addingTimeInterval(30)
            while !condition() { guard Date() < limit else { throw SFTPError.timeout }; try await Task.sleep(nanoseconds: 1_000_000) }
        }
        let first = try batch(["a", "b"]), second = try batch(["c"])
        try await wait { queue.conflictDecisions.waiting().count == 3 }
        let a = queue.jobs(in: first)[0], b = queue.jobs(in: first)[1]
        try expect(a.conflictDetails?.source?.size == 12 && a.conflictDetails?.target.size == 3, "Conflict source/target metadata")
        _ = queue.conflictDecisions.choose(.later, for: a, applyToBatch: false)
        try expect(queue.conflictDecisions.next()!.batchID == second, "Later repeatedly prompts the same batch")
        queue.conflictDecisions.activate(in: [session.id])
        _ = queue.conflictDecisions.choose(.skip, for: a, applyToBatch: false)
        _ = queue.conflictDecisions.choose(.replace, for: b, applyToBatch: true)
        try await wait { queue.jobs.first { $0.id == b.id }?.state == .completed }
        try expect(try await client.read(remote.appending(component: Data("a".utf8))) == Data("old".utf8), "Skipped upload changed target")
        try expect(try await client.read(remote.appending(component: Data("b".utf8))) == Data("new contents".utf8), "Replacement upload contents")
        try expect(queue.jobs(in: second)[0].state == .awaitingOverwrite, "Batch consent leaked")
        let target = root.appendingPathComponent("download.txt")
        try Data("local keep".utf8).write(to: target)
        let download = try queue.enqueue(.download(remote.appending(component: Data("b".utf8)), target), session: session)
        try await wait { queue.jobs.first { $0.id == download }?.state == .awaitingOverwrite }
        let item = queue.jobs.first { $0.id == download }!
        try expect(item.conflictDetails?.source?.size == 12 && item.conflictDetails?.target.size == 10, "Download direction metadata")
        _ = queue.conflictDecisions.choose(.replace, for: item, applyToBatch: false)
        try await wait { queue.jobs.first { $0.id == download }?.state == .completed }
        try expect(try Data(contentsOf: target) == Data("new contents".utf8), "Replacement download contents")
        queue.cancelBatch(second)
        try expect(try await client.read(remote.appending(component: Data("c".utf8))) == Data("old".utf8), "Cancelled conflict changed target")
        await client.close()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SFTPError.localIO(message) }
    }

    @MainActor
    private static func sync(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let client = try await SFTPClient.connect(session: session)
        let remote = try SFTPPath("/sync-root")
        try await client.createDirectory(remote)
        let source = local.appendingPathComponent("sync-source")
        let destination = local.appendingPathComponent("sync-destination")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("中文 空/empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        for index in 0..<20 {
            try Data(repeating: UInt8(index), count: index == 0 ? 262144 : 32).write(to: source.appendingPathComponent("中文 空/file-\(index)"))
        }
        try Data("hidden".utf8).write(to: source.appendingPathComponent(".hidden"))
        let targetOnly = local.appendingPathComponent("sync-target-only")
        try Data("keep target".utf8).write(to: targetOnly)
        try await client.upload(local: targetOnly, to: remote.appending(component: Data("target-only".utf8)))
        func plan(_ folder: URL, _ direction: SFTPTransferBatch.Direction, exact: Bool = false) async throws -> SFTPSyncPlan {
            try await SFTPDirectorySyncPlanner().build(localRoot: folder, remoteRoot: remote, direction: direction,
                options: .init(comparesContents: exact), session: session, client: client)
        }
        let queue = SFTPTransferQueue()
        func runPlan(_ plan: SFTPSyncPlan, confirmed: Bool = false) async throws -> [SFTPTransferJob] {
            let id = try queue.enqueueSynchronization(plan, deletionConfirmed: confirmed)
            let deadline = Date().addingTimeInterval(60)
            while queue.jobs(in: id).contains(where: { $0.state.isActive }) {
                guard Date() < deadline else { throw SFTPError.localIO("Sync waiting: " + queue.jobs(in: id).filter { $0.state != .completed && $0.state != .verified }.map { "\($0.operation.remotePath.displayName): \($0.state) \($0.message ?? "")" }.joined(separator: "; ")) }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            return queue.jobs(in: id)
        }
        let upload = try await plan(source, .upload)
        try expect(!upload.hasConflicts && upload.changeCount == 22, "Sync upload preview")
        let uploaded = try await runPlan(upload)
        try expect(uploaded.filter { $0.state == .completed }.count == 22 && uploaded.count == upload.items.count,
                   "Sync upload results: " + uploaded.map { $0.message ?? $0.state.rawValue }.joined(separator: "; "))
        let quick = try await plan(source, .upload)
        try expect(quick.changeCount == 0 && !quick.hasConflicts, "Sync metadata must converge after preserving modification times")
        let exact = try await plan(source, .upload, exact: true)
        try expect(exact.changeCount == 0 && !exact.hasConflicts, "Sync content comparison")
        let keepLocal = destination.appendingPathComponent("local-only")
        try Data("keep local".utf8).write(to: keepLocal)
        let download = try await plan(destination, .download)
        let downloaded = try await runPlan(download)
        try expect(downloaded.filter { $0.state == .failed || $0.state == .uncertain }.isEmpty, "Sync download results")
        try expect(Data(contentsOf: source.appendingPathComponent("中文 空/file-0")) == Data(contentsOf: destination.appendingPathComponent("中文 空/file-0")), "Sync streamed contents")
        try expect(Data(contentsOf: keepLocal) == Data("keep local".utf8), "Sync kept local-only file")
        let repeated = try await plan(destination, .download)
        try expect(repeated.changeCount == 0 && !repeated.hasConflicts, "Sync download metadata convergence")
        let staleFile = source.appendingPathComponent("stale")
        try Data("preview".utf8).write(to: staleFile)
        let stale = try await plan(source, .upload)
        try Data("modified after preview".utf8).write(to: staleFile)
        let failed = try await runPlan(stale)
        try expect(failed.first { $0.operation.remotePath.displayName == "/sync-root/stale" }?.state == .failed, "Sync source revalidation")
        let retained = try await client.read(remote.appending(component: Data("target-only".utf8)))
        try expect(retained == Data("keep target".utf8), "Sync kept remote-only file")
        let duringTransfer = source.appendingPathComponent("during-transfer")
        try Data("new source contents".utf8).write(to: duringTransfer)
        try await client.upload(local: targetOnly, to: remote.appending(component: Data("during-transfer".utf8)))
        let racePlan = try await plan(source, .upload)
        try Data().write(to: local.deletingLastPathComponent().appendingPathComponent("sync-race-armed"))
        let raced = try await runPlan(racePlan)
        try expect(raced.first { $0.operation.remotePath.displayName == "/sync-root/during-transfer" }?.state == .failed,
                   "Sync must revalidate target immediately before committing, after transferring bytes")
        let raceContents = try await client.read(remote.appending(component: Data("during-transfer".utf8)))
        try expect(raceContents == Data("concurrent target edit".utf8), "Concurrent target edit must survive")
        try await client.createDirectory(remote.appending(component: Data("extra-dir".utf8)))
        try await client.upload(local: targetOnly, to: remote.appending(component: Data("extra-dir".utf8)).appending(component: Data("child".utf8)))
        let mirror = try await SFTPDirectorySyncPlanner().build(localRoot: source, remoteRoot: remote, direction: .upload,
            options: .init(deletesTargetOnly: true), session: session, client: client)
        try expect(mirror.deletionCount == 3, "Mirror explicit deletion preview")
        let mirrored = try await runPlan(mirror, confirmed: true)
        try expect(!mirrored.contains { $0.state == .failed || $0.state == .uncertain }, "Mirror upload deletes deepest first")
        let localMirror = try await SFTPDirectorySyncPlanner().build(localRoot: destination, remoteRoot: remote, direction: .download,
            options: .init(deletesTargetOnly: true), session: session, client: client)
        try expect(localMirror.deletionCount == 2, "Local mirror lists only target-only files")
        let localMirrored = try await runPlan(localMirror, confirmed: true)
        try expect(!localMirrored.contains { $0.state == .failed || $0.state == .uncertain }, "Mirror download results")
        try expect(!FileManager.default.fileExists(atPath: keepLocal.path), "Confirmed local mirror removed local-only file")
        await client.close()
        print("PASS sync mirror deletion preview and upload/download deletion execution")
        print("PASS sync preview, upload/download, empty directories, hidden exclusion, 256 KiB streamed hash, metadata convergence, retained extras and stale preview")
    }

    @MainActor
    private static func browser(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let model = SFTPBrowserModel(session: session)
        defer { model.shutdown() }
        func waitForIdle() async throws {
            let deadline = Date().addingTimeInterval(20)
            while model.isLoading || model.isTransferring || model.hasPendingDirectoryUpdate {
                guard Date() < deadline else { throw SFTPError.timeout }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try expect(model.errorMessage == nil, model.errorMessage ?? "")
        }
        model.resumeBrowsing()
        try await waitForIdle()
        try expect(model.path?.displayName == "/", "Browser initial realpath")
        guard let many = model.entries.first(where: { $0.displayName == "many" }) else {
            throw SFTPError.localIO("Missing directory")
        }
        model.enter(many)
        try await waitForIdle()
        try expect(model.entries.count == 600 && model.path?.displayName == "/many", "Browser directory navigation")
        model.selection = model.entries.first?.filename
        let selected = model.selection
        model.suspendBrowsing()
        model.resumeBrowsing()
        try await waitForIdle()
        try expect(model.selection == selected, "Browser selection restore")
        model.goUp()
        try await waitForIdle()
        var foregroundLoads = 0
        var backgroundLoads = 0
        let foreground = model.$isLoading.dropFirst().sink { if $0 { foregroundLoads += 1 } }
        let background = model.$isRefreshing.dropFirst().sink { if $0 { backgroundLoads += 1 } }
        defer { withExtendedLifetime((foreground, background)) {} }
        let directory = try SFTPPath("/")
        let source = local.appendingPathComponent("browser-upload.bin")
        try Data("browser transfer".utf8).write(to: source)
        model.upload(source, directory: directory)
        try await waitForIdle()
        try expect(model.transferMessage == "Transfer completed.", model.transferMessage ?? "No upload result")
        guard let uploaded = model.entries.first(where: { $0.displayName == "browser-upload.bin" }) else {
            throw SFTPError.localIO("Uploaded file missing from refreshed list")
        }
        let refreshesAfterUpload = backgroundLoads
        let downloaded = local.appendingPathComponent("browser-download.bin")
        model.download(uploaded, directory: directory, to: downloaded)
        try await waitForIdle()
        try expect(model.transferMessage == "Transfer completed.", model.transferMessage ?? "No download result")
        try expect(Data(contentsOf: source) == Data(contentsOf: downloaded), "Browser transfer contents")
        try expect(backgroundLoads == refreshesAfterUpload, "Download unnecessarily refreshed remote directory")
        model.selection = uploaded.filename
        let requests = try (0..<40).map { index in
            SFTPTransferRequest(operation: .upload(source, try SFTPPath("/quiet-\(index)")))
        }
        try model.queue.enqueueBatch(requests, session: session, direction: .upload,
                                     sourceDirectories: [local.path], destinationDirectory: "/")
        try await waitForIdle()
        try expect(foregroundLoads == 0, "Background file changes triggered foreground loading")
        try expect(model.selection == uploaded.filename && model.path == directory, "Background refresh disturbed selection or path")
        try expect(model.entries.filter { $0.displayName.hasPrefix("quiet-") }.count == 40, "Final directory refresh missed files")
        try expect(model.refreshError == nil && backgroundLoads < 10, "Directory refresh was not coalesced")
    }

    @MainActor
    private static func recursive(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let queue = SFTPTransferQueue()
        let source = local.appendingPathComponent("recursive-source")
        let target = local.appendingPathComponent("recursive-target")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("中文 folder/empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try Data("nested contents".utf8).write(to: source.appendingPathComponent("中文 folder/hello.txt"))
        try Data().write(to: source.appendingPathComponent("empty.bin"))
        try Data("hidden".utf8).write(to: source.appendingPathComponent(".hidden"))
        try FileManager.default.createSymbolicLink(atPath: source.appendingPathComponent("loop").path, withDestinationPath: source.path)
        for index in 0..<128 { try Data("small file \(index)".utf8).write(to: source.appendingPathComponent("file-\(index)")) }
        func wait(_ id: UUID) async throws {
            let deadline = Date().addingTimeInterval(120)
            while queue.batches.first(where: { $0.id == id })?.scanState.isActive == true ||
                queue.jobs(in: id).contains(where: { $0.state.isActive }) {
                guard Date() < deadline else { throw SFTPError.timeout }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        let uploaded = try queue.uploadRecursively([source], directory: SFTPPath("/"), session: session)
        try await wait(uploaded)
        try expect(queue.batches.first(where: { $0.id == uploaded })?.scanState == .complete, "Upload scan incomplete")
        try expect(!queue.jobs(in: uploaded).contains { $0.state == .failed || $0.state == .uncertain }, "Recursive upload failed")
        try expect(queue.jobs(in: uploaded).filter { $0.state == .skipped }.count == 1, "Local loop was not skipped")
        // Add a remote symlink in this test-only filesystem, never through a user's SSH host.
        let fixtureHome = local.deletingLastPathComponent().appendingPathComponent("home")
        try FileManager.default.createSymbolicLink(atPath: fixtureHome.appendingPathComponent("recursive-source/remote-link").path,
                                                   withDestinationPath: fixtureHome.path)
        let entry = SFTPEntry(filename: Data("recursive-source".utf8), attributes: .init(permissions: 0o040755))
        let downloaded = try queue.downloadRecursively([entry], directory: SFTPPath("/"), folder: target, session: session)
        try await wait(downloaded)
        try expect(queue.batches.first(where: { $0.id == downloaded })?.scanState == .complete, "Download scan incomplete")
        try expect(!queue.jobs(in: downloaded).contains { $0.state == .failed || $0.state == .uncertain }, "Recursive download failed")
        try expect(queue.jobs(in: downloaded).filter { $0.state == .skipped }.count == 1, "Remote link was not skipped")
        let copied = target.appendingPathComponent("recursive-source")
        for name in ["中文 folder/hello.txt", "empty.bin", ".hidden"] + (0..<128).map({ "file-\($0)" }) {
            try expect(hash(source.appendingPathComponent(name)) == hash(copied.appendingPathComponent(name)), "Recursive hash mismatch")
        }
        try expect(FileManager.default.fileExists(atPath: copied.appendingPathComponent("中文 folder/empty").path), "Empty directory missing")
        try expect(!FileManager.default.fileExists(atPath: copied.appendingPathComponent("remote-link").path), "Remote link followed")
        let outside = local.appendingPathComponent("recursive-outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: target.appendingPathComponent("escape").path, withDestinationPath: outside.path)
        let client = try await SFTPClient.connect(session: session)
        do {
            try await client.download(SFTPPath("/recursive-source/empty.bin"),
                                      to: SFTPLocalPath(root: target, components: ["escape", "must-not-exist"]),
                                      overwrite: .replace, progress: { _ in })
            throw SFTPError.localIO("Download followed a target symlink")
        } catch is POSIXError {}
        try expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty, "Download escaped selected root")
        let mutation = source.appendingPathComponent("mutation.bin")
        try Data("before".utf8).write(to: mutation)
        let snapshot = try SFTPLocalPath(root: mutation, components: []).capturingIdentity()
        try Data("after!".utf8).write(to: mutation)
        do {
            try await client.upload(local: snapshot, to: SFTPPath("/recursive-mutated"), overwrite: .failIfExists, progress: { _ in })
            throw SFTPError.localIO("Changed source was accepted")
        } catch SFTPError.fileChanged {}
        await client.close()
        let cancelled = try queue.downloadRecursively([entry], directory: SFTPPath("/"), folder: target, session: session)
        queue.cancelBatch(cancelled)
        try await wait(cancelled)
        try expect(queue.batches.first(where: { $0.id == cancelled })?.scanState == .cancelled, "Scan cancellation missing")
        print("PASS recursive structure, empty directories, hidden/Unicode files, 128 small files, link skips, anchored target and changed source")
    }

    @MainActor
    private static func batches(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let queue = SFTPTransferQueue()
        func wait(_ id: UUID) async throws {
            let deadline = Date().addingTimeInterval(240)
            while queue.jobs(in: id).contains(where: { $0.state.isActive }) {
                guard Date() < deadline else { throw SFTPError.timeout }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            let summary = SFTPBatchSummary(queue.jobs(in: id))
            try expect(summary.completed == summary.count, "Batch results: " + summary.text)
        }
        for count in [100, 1000] {
            let source = local.appendingPathComponent("batch-source-\(count)")
            let target = local.appendingPathComponent("batch-target-\(count)")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            var uploads: [SFTPTransferRequest] = []
            var downloads: [SFTPTransferRequest] = []
            var total: UInt64 = 0
            for index in 0..<count {
                let name = "batch-\(count)-\(index)"
                let bytes = Data("file \(count):\(index)".utf8)
                let url = source.appendingPathComponent(name)
                try bytes.write(to: url)
                let remote = try SFTPPath("/" + name)
                total += UInt64(bytes.count)
                uploads.append(SFTPTransferRequest(operation: .upload(url, remote), expectedBytes: UInt64(bytes.count)))
                downloads.append(SFTPTransferRequest(operation: .download(remote, target.appendingPathComponent(name)), expectedBytes: UInt64(bytes.count)))
            }
            let uploadID = try queue.enqueueBatch(uploads, session: session, direction: .upload,
                                                  sourceDirectories: [source.path], destinationDirectory: "/")
            try expect(queue.jobs(in: uploadID).count == count, "Partial upload admission")
            try await wait(uploadID)
            try expect(SFTPBatchSummary(queue.jobs(in: uploadID)).totalBytes == total, "Upload byte total mismatch")
            let downloadID = try queue.enqueueBatch(downloads, session: session, direction: .download,
                                                    sourceDirectories: ["/"], destinationDirectory: target.path)
            try expect(queue.jobs(in: downloadID).count == count, "Partial download admission")
            try await wait(downloadID)
            for index in 0..<count {
                let name = "batch-\(count)-\(index)"
                try expect(hash(source.appendingPathComponent(name)) == hash(target.appendingPathComponent(name)), "Batch hash mismatch")
            }
            print("PASS batch \(count) upload/download, complete admission and hashes")
        }
    }

    @MainActor
    private static func queue(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { try await SFTPClient.connect(session: $0, timeout: 2) })
        func wait(_ id: UUID, for state: SFTPTransferJob.State) async throws {
            let deadline = Date().addingTimeInterval(20)
            while queue.jobs.first(where: { $0.id == id })?.state != state {
                guard Date() < deadline else {
                    throw SFTPError.localIO("Queue state mismatch: \(queue.jobs.first { $0.id == id }?.message ?? "none")")
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        var uploads: [UUID] = []
        for name in ["queue-a", "queue-b", "queue-c"] {
            uploads.append(try queue.enqueue(.upload(local.appendingPathComponent("large.bin"), SFTPPath("/" + name)), session: session))
        }
        for id in uploads { try await wait(id, for: .completed) }
        let client = try await SFTPClient.connect(session: session)
        let original = local.appendingPathComponent("queue-original.bin")
        try Data("keep".utf8).write(to: original)
        try await client.upload(local: original, to: SFTPPath("/queue-existing"))
        let conflict = try queue.enqueue(.upload(local.appendingPathComponent("small.bin"), SFTPPath("/queue-existing")), session: session)
        try await wait(conflict, for: .awaitingOverwrite)
        try expect(try await client.read(SFTPPath("/queue-existing")) == Data("keep".utf8), "Queue conflict wrote target before consent")
        queue.replace(conflict, session: session)
        try await wait(conflict, for: .completed)
        try expect(try await client.read(SFTPPath("/queue-existing")) == Data("replacement".utf8), "Confirmed replacement failed")
        let downloaded = local.appendingPathComponent("queue-download.bin")
        try Data("preserve".utf8).write(to: downloaded)
        let download = try queue.enqueue(.download(SFTPPath("/queue-a"), downloaded), session: session)
        try await wait(download, for: .awaitingOverwrite)
        try expect(Data(contentsOf: downloaded) == Data("preserve".utf8), "Download conflict overwrote target")
        queue.replace(download, session: session)
        try await wait(download, for: .completed)
        try expect(hash(downloaded) == hash(local.appendingPathComponent("large.bin")), "Queue download hash mismatch")
        let folder = try queue.enqueue(.createDirectory(SFTPPath("/queue-dir")), session: session)
        try await wait(folder, for: .completed)
        let rename = try queue.enqueue(.rename(SFTPPath("/queue-b"), SFTPPath("/queue-dir/file")), session: session)
        try await wait(rename, for: .completed)
        let nonempty = try queue.enqueue(.delete(SFTPPath("/queue-dir"), directory: true), session: session)
        try await wait(nonempty, for: .failed)
        try expect(try await client.attributes(SFTPPath("/queue-dir/file")).size == 16777216, "Nonempty directory deletion changed contents")
        let remove = try queue.enqueue(.delete(SFTPPath("/queue-dir/file"), directory: false), session: session)
        try await wait(remove, for: .completed)
        queue.retry(nonempty, session: session)
        try await wait(nonempty, for: .completed)
        let denied = try queue.enqueue(.upload(local.appendingPathComponent("small.bin"), SFTPPath("/denied")), session: session)
        try await wait(denied, for: .failed)
        let blocked = local.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
        let retry = try queue.enqueue(.download(SFTPPath("/queue-a"), blocked.appendingPathComponent("file")), session: session)
        try await wait(retry, for: .failed)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        queue.retry(retry, session: session)
        try await wait(retry, for: .completed)
        try expect(hash(blocked.appendingPathComponent("file")) == hash(local.appendingPathComponent("large.bin")), "Queue retry hash mismatch")
        let cancellation = try queue.enqueue(.upload(local.appendingPathComponent("large.bin"), SFTPPath("/queue-cancel")), session: session)
        let cancelDeadline = Date().addingTimeInterval(20)
        while (queue.jobs.first { $0.id == cancellation }?.progress?.bytesTransferred ?? 0) == 0 {
            guard Date() < cancelDeadline else { throw SFTPError.timeout }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        queue.cancel(cancellation)
        try await wait(cancellation, for: .cancelled)
        do { _ = try await client.attributes(SFTPPath("/queue-cancel")); throw SFTPError.localIO("Cancelled queue task committed") } catch SFTPError.server(let code, _) { try expect(code == 2, "Cancelled target should not exist") }
        let uncertain = try queue.enqueue(.upload(local.appendingPathComponent("small.bin"), SFTPPath("/queue-uncertain")), session: session)
        try await wait(uncertain, for: .uncertain)
        try expect(try await client.read(SFTPPath("/queue-uncertain")) == Data("replacement".utf8), "Uncertain queue commit lost destination")
        queue.retry(uncertain, session: session)
        try expect(queue.jobs.first { $0.id == uncertain }?.state == .uncertain, "Uncertain task retried")
        try expect(!registry.hasActivities, "Queue activity leaked")
        await client.close()
    }

    @MainActor
    private static func waitForQueue(_ queue: SFTPTransferQueue, id: UUID, state: SFTPTransferJob.State) async throws {
        let deadline = Date().addingTimeInterval(150)
        while queue.jobs.first(where: { $0.id == id })?.state != state {
            if let job = queue.jobs.first(where: { $0.id == id }), !job.state.isActive && job.state != state {
                throw SFTPError.localIO("Unexpected queue result: \(job.message ?? job.state.rawValue)")
            }
            guard Date() < deadline else { throw SFTPError.timeout }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func peakResidentBytes() throws -> Int64 {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw SFTPError.localIO("getrusage failed") }
        return Int64(usage.ru_maxrss) // macOS getrusage(2) specifies bytes.
    }

    @MainActor
    private static func memory(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry())
        let source = local.appendingPathComponent("memory.bin")
        let baseline = try peakResidentBytes()
        let first = try queue.enqueue(.upload(source, SFTPPath("/memory-a")), session: session)
        let second = try queue.enqueue(.upload(source, SFTPPath("/memory-b")), session: session)
        try await waitForQueue(queue, id: first, state: .completed)
        try await waitForQueue(queue, id: second, state: .completed)
        let uploadPeak = try peakResidentBytes()
        let target = local.appendingPathComponent("memory-roundtrip.bin")
        let download = try queue.enqueue(.download(SFTPPath("/memory-a"), target), session: session)
        try await waitForQueue(queue, id: download, state: .completed)
        let downloadPeak = try peakResidentBytes()
        try expect(hash(source) == hash(target), "Large queued transfer hash mismatch")
        let peak = try peakResidentBytes()
        let growth = max(0, peak - baseline)
        let stats: [String: Int64] = ["file_bytes": 128 * 1024 * 1024, "parallel_uploads": 2,
                                    "baseline_peak_resident_bytes": baseline, "peak_resident_bytes": peak,
                                    "peak_growth_bytes": growth, "after_upload_peak_bytes": uploadPeak, "after_download_peak_bytes": downloadPeak]
        let encoded = try JSONSerialization.data(withJSONObject: stats, options: [.sortedKeys])
        try encoded.write(to: local.appendingPathComponent("memory-stats.json"))
        print(String(data: encoded, encoding: .utf8) ?? "invalid metrics")
        try expect(growth < 64 * 1024 * 1024, "File transfer resident memory grew with file size")
    }

    @MainActor
    private static func sourceChange(session: SSHSession, local: URL) async throws {
        var session = session
        session.state = .ready
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry())
        let source = local.appendingPathComponent("source-change.bin")
        let id = try queue.enqueue(.upload(source, SFTPPath("/source-change")), session: session)
        try await waitForQueue(queue, id: id, state: .paused)
        try expect(queue.jobs.first { $0.id == id }?.message?.lowercased().contains("changed") == true,
                   "Changing source was not detected")
        let client = try await SFTPClient.connect(session: session)
        do { _ = try await client.attributes(SFTPPath("/source-change")); throw SFTPError.localIO("Changed source committed") } catch SFTPError.server(let code, _) { try expect(code == 2, "Changed-source target exists") }
        try expect(queue.jobs.first { $0.id == id }?.resumeBlocked == true, "Changed source must require a restart")
        queue.restart(id, session: session)
        try await waitForQueue(queue, id: id, state: .completed)
        let target = local.appendingPathComponent("changed-roundtrip.bin")
        try await client.download(SFTPPath("/source-change"), to: target)
        try expect(hash(source) == hash(target), "Changed source retry hash mismatch")
        await client.close()
    }

    private static func hash(_ path: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try file.read(upToCount: 65536) }), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize()
    }

    private static func files(session: SSHSession, local: URL) async throws {
        let client = try await SFTPClient.connect(session: session, timeout: 5)
        do {
            try expect(try await client.realPath(SFTPPath(".")).displayName == "/", "realpath")
            try expect(try await client.attributes(SFTPPath("/link")).isSymbolicLink, "lstat preserves symlink")
            try expect(try await client.attributes(SFTPPath("/link"), followSymbolicLinks: true).size == 4, "stat follows link")
            try expect(try await client.attributes(SFTPPath("/sparse")).size == 6 * 1024 * 1024 * 1024, "64-bit size")
            try expect(try await client.read(SFTPPath("/sparse"), offset: 6 * 1024 * 1024 * 1024 - 8, length: 8) == Data("tail-64!".utf8), "64-bit range offset")
            try expect(try await client.read(SFTPPath("/sparse"), offset: 6 * 1024 * 1024 * 1024) == nil, "EOF range read")
            let preview = try await client.readPreview(SFTPPath("/preview.css"))
            try expect(preview == Data(String(repeating: "/* 中文 */ .rule { color: red; }\n", count: 4000).utf8), "Bounded single-handle preview contents")
            try expect(try SFTPTextDocument(data: preview).lines.count == 4000, "Text preview decoding")
            try expect(try await client.readPreview(SFTPPath("/preview-empty")).isEmpty, "Empty preview")
            do { _ = try await client.readPreview(SFTPPath("/large.bin")); throw SFTPError.localIO("Preview size limit ignored") } catch SFTPTextPreviewError.tooLarge {}
            do { _ = try await client.readPreview(SFTPPath("/link")); throw SFTPError.localIO("Preview followed a symbolic link") } catch SFTPTextPreviewError.notRegular {}
            let names = try await client.listDirectory(SFTPPath("/names"))
            let raw = Data([0xff, 0xfe, 39, 32])
            try expect(names.contains { $0.filename == raw }, "raw filename preserved")
            try expect(try await client.read(SFTPPath("/names").appending(component: raw), length: 4) == Data("seed".utf8), "raw filename operation identity")
            let cursor = try await client.openDirectory(SFTPPath("/many"))
            var count = 0
            var pages = 0
            while let page = try await cursor.nextPage() { count += page.count; pages += 1 }
            try expect(count == 600 && pages > 1, "paged large directory")
            do {
                _ = try await client.listDirectory(SFTPPath("/many"), limit: 10)
                throw SFTPError.localIO("Listing limit ignored")
            } catch SFTPError.directoryLimitExceeded {}
            try await client.createDirectory(SFTPPath("/files"))
            let destination = try SFTPPath("/files/中文 空格 '引号\"\n换行.bin")
            let uploadProgress = ProgressLog()
            try await client.upload(local: local.appendingPathComponent("large.bin"), to: destination,
                                    progress: { uploadProgress.append($0) })
            let output = local.appendingPathComponent("download.bin")
            let downloadProgress = ProgressLog()
            try await client.download(destination, to: output, progress: { downloadProgress.append($0) })
            try expect(try hash(output) == hash(local.appendingPathComponent("large.bin")), "large binary roundtrip checksum")
            for log in [uploadProgress, downloadProgress] {
                let values = log.snapshot
                try expect(values.first?.bytesTransferred == 0 && values.last?.phase == .completed, "progress lifecycle")
                try expect(values.last?.bytesTransferred == 16 * 1024 * 1024, "progress bytes")
                try expect(zip(values, values.dropFirst()).allSatisfy { $0.bytesTransferred <= $1.bytesTransferred }, "monotonic progress")
            }
            let small = local.appendingPathComponent("small.bin")
            let existing = try SFTPPath("/existing")
            do {
                try await client.upload(local: small, to: existing)
                throw SFTPError.localIO("Upload overwrote existing target")
            } catch SFTPError.server {}
            let preserved = local.appendingPathComponent("preserved.bin")
            try await client.download(existing, to: preserved)
            try expect(try Data(contentsOf: preserved) == Data("keep".utf8), "remote collision preserves bytes")
            do {
                try await client.upload(local: small, to: SFTPPath("/race"))
                throw SFTPError.localIO("Commit race overwrote target")
            } catch SFTPError.server {}
            try expect(try await client.read(SFTPPath("/race")) == Data("concurrent keep".utf8), "commit race preserves target")
            try await client.upload(local: small, to: existing, overwrite: .replace)
            try await client.download(existing, to: preserved, overwrite: .replace)
            try expect(try Data(contentsOf: preserved) == Data(contentsOf: small), "explicit atomic replacement")
            do {
                try await client.download(existing, to: preserved)
                throw SFTPError.localIO("Download overwrote existing target")
            } catch is POSIXError {}
            try expect(try Data(contentsOf: preserved) == Data(contentsOf: small), "local collision preserves bytes")
            try await client.upload(local: local.appendingPathComponent("empty.bin"), to: SFTPPath("/files/empty"))
            try await client.download(SFTPPath("/files/empty"), to: local.appendingPathComponent("empty-downloaded.bin"))
            try expect(try Data(contentsOf: local.appendingPathComponent("empty-downloaded.bin")).isEmpty, "empty file roundtrip")
            let renamed = try SFTPPath("/files/renamed")
            try await client.rename(destination, to: renamed)
            try await client.removeFile(renamed)
            try await client.removeFile(SFTPPath("/files/empty"))
            try await client.removeEmptyDirectory(SFTPPath("/files"))
            do {
                _ = try await client.attributes(SFTPPath("/missing"))
                throw SFTPError.localIO("Missing path succeeded")
            } catch SFTPError.server(let code, _) { try expect(code == 2, "missing-file status") }
            do {
                _ = try await client.attributes(SFTPPath("/denied"))
                throw SFTPError.localIO("Permission failure succeeded")
            } catch SFTPError.server(let code, _) { try expect(code == 3, "permission status") }
            let parts = try await client.listDirectory(SFTPPath("/"))
            try expect(!parts.contains { $0.displayName.hasPrefix(".ion-upload-") }, "failed upload cleanup")
            try expect(!FileManager.default.contentsOfDirectory(atPath: local.path).contains { $0.hasPrefix(".ion-download-") }, "local temporary cleanup")
            await client.close()
        } catch { await client.close(); throw error }
    }

    private static func faults(session: SSHSession, local: URL, mode: String) async throws {
        if mode == "oversize" || mode == "version4" {
            do {
                let client = try await SFTPClient.connect(session: session, timeout: 1)
                await client.close()
                throw SFTPError.localIO("Bad handshake accepted")
            } catch SFTPError.malformedPacket where mode == "oversize" {
            } catch SFTPError.unsupportedVersion(4) where mode == "version4" {}
            return
        }
        if mode == "drop-client" {
            var client: SFTPClient? = try await SFTPClient.connect(session: session)
            weak var connection = client?.connection
            client = nil
            for _ in 0..<20 {
                if connection == nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try expect(connection == nil, "idle client retained by reader task")
            return
        }
        let client = try await SFTPClient.connect(session: session, timeout: ["timeout", "bounded", "commit-timeout"].contains(mode) ? 0.4 : 5)
        let started = Date()
        do {
            switch mode {
            case "commit-timeout":
                do {
                    try await client.upload(local: local.appendingPathComponent("small.bin"), to: SFTPPath("/uncertain"))
                    throw SFTPError.localIO("Missing acknowledgement accepted")
                } catch SFTPError.commitUncertain(let path) {
                    try expect(path == SFTPPath("/uncertain"), "uncertain commit destination")
                }
            case "timeout":
                do {
                    _ = try await client.attributes(SFTPPath("/slow"))
                    throw SFTPError.localIO("Timeout did not fire")
                } catch SFTPError.timeout {}
            case "cancel":
                let operation = Task { try await client.attributes(SFTPPath("/slow")) }
                try await Task.sleep(for: .milliseconds(100))
                operation.cancel()
                do { _ = try await operation.value; throw SFTPError.localIO("Cancellation ignored") } catch SFTPError.cancelled {}
            case "bounded":
                let rejected = await withTaskGroup(of: Bool.self) { group in
                    for _ in 0..<32 {
                        group.addTask {
                            do { _ = try await client.attributes(SFTPPath("/slow")) } catch SFTPError.tooManyRequests { return true } catch {}
                            return false
                        }
                    }
                    var count = 0
                    for await busy in group where busy { count += 1 }
                    return count
                }
                try expect(rejected >= 16, "outstanding requests were not bounded")
            case "verification-pipeline":
                let count = 4 * 1024 * 1024
                let expected = Data((0..<count).map { UInt8(($0 / 32768) % 251) })
                let handle = try await client.openFile(SFTPPath("/verification"), flags: 1)
                var seconds: [Double] = []
                for window in [1, SFTPVerificationReader.remoteWindow] {
                    let start = Date()
                    let hashes = try await SFTPVerificationReader.hash(count: UInt64(count), prefixCount: 3 * 1048576 + 7,
                        window: window, read: { try await client.readFile(handle, offset: $0, length: $1) })
                    seconds.append(Date().timeIntervalSince(start))
                    try expect(Data(hashes.full.finalize()) == Data(SHA256.hash(data: expected)), "Pipelined full digest mismatch")
                    try expect(Data(hashes.prefix.finalize()) == Data(SHA256.hash(data: expected.prefix(3 * 1048576 + 7))), "Pipelined prefix digest mismatch")
                }
                try await client.closeHandle(handle)
                print("Verification SFTP benchmark: 4 MiB, 5–6.4 ms delayed/reordered responses, serial=\(seconds[0])s, window8=\(seconds[1])s")
            case "reordered":
                async let first = client.attributes(SFTPPath("/first"))
                async let second = client.attributes(SFTPPath("/second"))
                let values = try await (first, second)
                try expect(values.0.size == 11 && values.1.size == 22, "reordered responses attached to wrong request")
                do {
                    try await client.upload(local: local.appendingPathComponent("small.bin"), to: SFTPPath("/target"), overwrite: .replace)
                    throw SFTPError.localIO("Unsupported atomic replacement accepted")
                } catch SFTPError.atomicReplaceUnavailable {}
            case "malformed-attrs", "excess-data":
                do {
                    if mode == "malformed-attrs" { _ = try await client.attributes(SFTPPath("/malformed-attrs")) } else { _ = try await client.read(SFTPPath("/file"), length: 1) }
                    throw SFTPError.localIO("Malformed response accepted")
                } catch SFTPError.malformedPacket {}
            case "bad-id":
                do {
                    _ = try await client.attributes(SFTPPath("/bad-id"))
                    throw SFTPError.localIO("Unknown response ID accepted")
                } catch SFTPError.unexpectedResponse {}
            case "upload-cancel", "download-cancel":
                let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let operation = Task {
                    let progress: @Sendable (SFTPTransferProgress) -> Void = { value in
                        if value.bytesTransferred > 0 { signal.continuation.yield(()) }
                    }
                    if mode == "upload-cancel" {
                        try await client.upload(local: local.appendingPathComponent("large.bin"), to: SFTPPath("/cancel-upload"), progress: progress)
                    } else {
                        try await client.download(SFTPPath("/large.bin"), to: local.appendingPathComponent("cancel-download"), progress: progress)
                    }
                }
                var iterator = signal.stream.makeAsyncIterator()
                _ = await iterator.next()
                operation.cancel()
                do { try await operation.value; throw SFTPError.localIO("Transfer cancellation ignored") } catch is CancellationError {} catch SFTPError.cancelled {}
                signal.continuation.finish()
                try expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("cancel-download").path), "cancelled download published")
                try expect(!FileManager.default.contentsOfDirectory(atPath: local.path).contains { $0.hasPrefix(".ion-download-") }, "cancelled local part leaked")
            case "disconnect":
                do {
                    try await client.download(SFTPPath("/disconnect"), to: local.appendingPathComponent("disconnect-target"))
                    throw SFTPError.localIO("Disconnected transfer succeeded")
                } catch SFTPError.connectionClosed {}
                try expect(!FileManager.default.fileExists(atPath: local.appendingPathComponent("disconnect-target").path), "partial disconnected download published")
            default: throw SFTPError.localIO("Unknown mode")
            }
            if ["timeout", "cancel", "bounded", "bad-id"].contains(mode) {
                try expect(Date().timeIntervalSince(started) < 3, "failure was not bounded")
            }
            await client.close()
        } catch { await client.close(); throw error }
    }
}
