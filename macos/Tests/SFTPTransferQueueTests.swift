import Foundation
import Testing
@testable import Ghostty

private actor ControlledFileService: SFTPFileService {
    private var pending: [String: CheckedContinuation<Void, Error>] = [:]
    private var conflicts: Set<String> = []
    private(set) var started: [String] = []
    private(set) var policies: [String: SFTPOverwritePolicy] = [:]
    private(set) var peak = 0
    private(set) var browseCount = 0
    private var active = 0
    private var automatic = false
    private var advertisesResume = false
    private var retainsCheckpoint = false
    var supportsResumableTransfers: Bool { advertisesResume }
    func advertiseUnsupportedResume() { advertisesResume = true }
    func retainCheckpoints() { advertisesResume = true; retainsCheckpoint = true }
    func discardResume(_ record: SFTPResumeRecord) async throws {
        guard case .remote(let path) = record.temporary else { throw SFTPResumeError.unsupported }
        try await action(path, overwrite: .failIfExists, progress: { _ in })
    }
    func discardResume(_ record: SFTPResumeRecord, progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        progress(.init(bytesTransferred: record.offset, totalBytes: record.source.identity.attributes.size, phase: .verifying,
            verification: .init(stage: .cleanup, bytesRead: 0, totalBytes: record.offset)))
        try await discardResume(record)
    }
    func transferResumable(_ request: SFTPResumeRequest, control: SFTPTransferControl,
                           progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        guard retainsCheckpoint else { throw SFTPResumeError.unsupported }
        let identity = SFTPResumeIdentity(attributes: .init(size: 10, permissions: 0o100600), local: nil, changeSeconds: nil, changeNanoseconds: nil)
        let parent = SFTPResumeLocation.remote(try SFTPPath("/"))
        let temporary = try request.remote.temporarySibling()
        control.store(.init(request: request, temporary: .remote(temporary), source: .init(identity: identity, digest: Data()),
            target: nil, temporaryIdentity: identity, targetParent: parent, parentIdentity: identity, canonicalParent: try SFTPPath("/"), offset: 1))
        progress(.init(bytesTransferred: 1, totalBytes: 10, phase: .transferring))
        while true { try control.check(); try await Task.sleep(nanoseconds: 1_000_000) }
    }
    func automaticallyFinish() { automatic = true }

    func realPath(_ path: SFTPPath) async throws -> SFTPPath { path }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] { browseCount += 1; return [] }
    private var holdClose = false
    private var closeContinuation: CheckedContinuation<Void, Never>?
    var isClosing: Bool { closeContinuation != nil }
    func holdNextClose() { holdClose = true }
    func releaseClose() { closeContinuation?.resume(); closeContinuation = nil }
    func close() async {
        if holdClose { holdClose = false; await withCheckedContinuation { closeContinuation = $0 } }
    }
    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool) async throws -> SFTPAttributes {
        guard conflicts.contains(path.displayName) else { throw SFTPError.server(code: 2, message: "missing") }
        return SFTPAttributes(permissions: 0o100600)
    }
    func setConflict(_ path: String) { conflicts.insert(path) }
    func finish(_ path: String, error: SFTPError? = nil) {
        if let error { pending.removeValue(forKey: path)?.resume(throwing: error) } else { pending.removeValue(forKey: path)?.resume() }
    }
    func action(_ path: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        started.append(path.displayName)
        policies[path.displayName] = overwrite
        progress(SFTPTransferProgress(bytesTransferred: 1, totalBytes: 10, phase: .transferring))
        if !automatic { try await withCheckedThrowingContinuation { pending[path.displayName] = $0 } }
        try Task.checkCancellation()
        progress(SFTPTransferProgress(bytesTransferred: 10, totalBytes: 10, phase: .completed))
    }
    func upload(local: URL, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await action(destination, overwrite: overwrite, progress: progress)
    }
    func download(_ source: SFTPPath, to destination: URL, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        try await action(source, overwrite: overwrite, progress: progress)
    }
    func createDirectory(_ path: SFTPPath, permissions: UInt32) async throws {
        try await action(path, overwrite: .failIfExists, progress: { _ in })
    }
    func rename(_ source: SFTPPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy) async throws {
        try await action(destination, overwrite: overwrite, progress: { _ in })
    }
    func removeFile(_ path: SFTPPath) async throws { try await createDirectory(path, permissions: 0) }
    func removeEmptyDirectory(_ path: SFTPPath) async throws { try await createDirectory(path, permissions: 0) }
}

@MainActor
struct SFTPTransferQueueTests {
    private let sessionFactory = SFTPTestSessionFactory()
    private func session() -> SSHSession { sessionFactory.ready(alias: "same-host") }
    private func upload(_ path: String) throws -> SFTPTransferJob.Operation {
        .upload(URL(fileURLWithPath: "/tmp/ion-fake-source"), try SFTPPath(path))
    }
    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<10000 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        Issue.record("Timed out waiting for queue state")
        throw SFTPError.timeout
    }
    private func state(_ queue: SFTPTransferQueue, _ id: UUID) -> SFTPTransferJob.State? {
        queue.jobs.first { $0.id == id }?.state
    }

    @Test func partialScanFlushesAcceptedReportsOnFailureAndCancellation() async throws {
        let registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry) { _ in
            Issue.record("Report-only scans must not connect")
            throw SFTPError.connectionClosed
        }
        let connection = session()
        let failed = try queue.beginScan(session: connection, direction: .download, sources: ["/fixture"], destination: "/tmp/unused") { emit in
            for index in 0..<131 {
                _ = try await emit(.init(operation: .scanReport(try SFTPPath("/fixture/\(index)"), nil),
                    initialState: .skipped))
            }
            throw SFTPError.directoryLimitExceeded
        }
        try await waitFor { queue.batches.first { $0.id == failed }?.scanState == .failed }
        #expect(queue.jobs(in: failed).map { $0.operation.remotePath.displayName } == (0..<131).map { "/fixture/\($0)" })
        let cancelled = try queue.beginScan(session: connection, direction: .download, sources: ["/fixture"], destination: "/tmp/unused") { emit in
            for index in 0..<19 {
                _ = try await emit(.init(operation: .scanReport(try SFTPPath("/fixture/cancel-\(index)"), nil),
                    initialState: .skipped))
            }
            await MainActor.run { queue.cancel(sessionID: connection.id) }
            try Task.checkCancellation()
        }
        try await waitFor { queue.batches.first { $0.id == cancelled }?.scanState == .cancelled }
        #expect(queue.jobs(in: cancelled).count == 19)
        #expect(!registry.hasActivity(sessionID: connection.id))
    }

    @Test func simultaneousScansCannotExceedActiveCapacity() async throws {
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry()) { _ in throw SFTPError.connectionClosed }
        let first = session(), second = session()
        // Paused jobs consume active capacity without starting file IO.
        for connection in [first, second] {
            _ = try queue.beginScan(session: connection, direction: .download, sources: ["/fixture"], destination: "/tmp/unused") { emit in
                for index in 0..<6_000 {
                    _ = try await emit(.init(operation: .download(try SFTPPath("/fixture/\(index)"), URL(fileURLWithPath: "/tmp/unused")),
                        initialState: .paused))
                }
            }
        }
        try await waitFor { queue.batches.allSatisfy { !$0.scanState.isActive } }
        #expect(queue.jobs.count == SFTPTransferQueue.activeLimit)
        #expect(queue.batches.contains { $0.scanState == .failed })
        #expect(throws: (any Error).self) { try queue.validateDroppedUploadCapacity(1) }
        queue.cancel(sessionID: first.id); queue.cancel(sessionID: second.id)
        #expect(queue.jobs.allSatisfy { !$0.state.isActive })
        #expect(throws: Never.self) { try queue.validateDroppedUploadCapacity(1) }
    }

    @Test func terminalExitBlocksStaleAdmissionsButDrainsAcceptedQueue() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(concurrency: 1, registry: registry, connect: { _ in service })
        var ssh = try SSHSession.create(alias: "same-host")
        defer { ssh.removeDirectory() }
        ssh.state = .ready
        let first = try queue.enqueue(upload("/first"), session: ssh)
        let second = try queue.enqueue(upload("/second"), session: ssh)
        try await waitFor { await service.started.count == 1 }
        try Data().write(to: URL(fileURLWithPath: ssh.terminalExitPath))
        #expect(throws: SSHSessionError.self) { try queue.enqueue(upload("/rejected"), session: ssh) }
        #expect(throws: SSHSessionError.self) {
            try queue.enqueueBatch([], session: ssh, direction: .upload, sourceDirectories: [], destinationDirectory: "/")
        }
        #expect(throws: SSHSessionError.self) {
            try queue.uploadRecursively([URL(fileURLWithPath: "/tmp/not-opened")], directory: SFTPPath("/"), session: ssh)
        }
        let browser = SFTPBrowserModel(session: ssh, queue: queue)
        var draining = ssh; draining.state = .draining
        browser.update(session: draining)
        #expect(state(queue, first) == .running && state(queue, second) == .queued)
        #expect(registry.hasActivity(sessionID: ssh.id))
        await service.finish("/first")
        try await waitFor { await service.started.count == 2 }
        await service.finish("/second", error: .connectionClosed)
        try await waitFor { state(queue, second) == .failed }
        queue.retry(second, session: ssh)
        #expect(state(queue, first) == .completed && state(queue, second) == .failed)
        #expect(!registry.hasActivity(sessionID: ssh.id))
        #expect(queue.jobs.count == 2)
    }

    @Test func cancellationKeepsSlotUntilChannelFinishesAndNeverExceedsLimit() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let ssh = session()
        let first = try queue.enqueue(upload("/one"), session: ssh)
        let second = try queue.enqueue(upload("/two"), session: ssh)
        let third = try queue.enqueue(upload("/three"), session: ssh)
        try await waitFor { await service.started.count == 2 }
        #expect(queue.jobs.first { $0.id == first }?.canCancel == true)
        #expect(queue.jobs.first { $0.id == third }?.canCancel == true)
        queue.cancel(first)
        #expect(queue.jobs.first { $0.id == first }?.canCancel == false)
        #expect(state(queue, first) == .cancelling)
        #expect(state(queue, third) == .queued)
        await service.finish("/one")
        try await waitFor { await service.started.count == 3 }
        #expect(state(queue, first) == .cancelled)
        #expect(queue.jobs.first { $0.id == first }?.canCancel == false)
        #expect(registry.hasActivity(surfaceID: ssh.surfaceID!))
        await service.finish("/two")
        await service.finish("/three")
        try await waitFor { state(queue, second) == .completed && state(queue, third) == .completed }
        #expect(await service.peak == 2)
        #expect(queue.jobs.allSatisfy { !$0.canCancel })
        #expect(!registry.hasActivities)
    }

    @Test func existingTargetWaitsForExplicitConsentWithoutWriting() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        await service.setConflict("/existing")
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let ssh = session(), id = try queue.enqueue(upload("/existing"), session: ssh)
        try await waitFor { state(queue, id) == .awaitingOverwrite }
        #expect(queue.jobs.first { $0.id == id }?.canCancel == true)
        #expect(await service.started.isEmpty)
        #expect(registry.hasActivities)
        queue.replace(id, session: ssh)
        try await waitFor { await service.started.count == 1 }
        #expect(await service.policies["/existing"] == .replace)
        await service.finish("/existing")
        try await waitFor { state(queue, id) == .completed }
        #expect(!registry.hasActivities)
        let root = URL(fileURLWithPath: "/tmp/ion-queue-link-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("broken-link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: root.appendingPathComponent("missing").path)
        let download = try queue.enqueue(.download(SFTPPath("/source"), link), session: ssh)
        try await waitFor { state(queue, download) == .awaitingOverwrite }
        #expect(await service.started.count == 1) // The dangling target must not be silently replaced.
        queue.cancel(download)
        #expect(!registry.hasActivities)
    }

    @Test func explicitRetryRechecksConflictsAndSkipNeverWritesAgain() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let ssh = session(), id = try queue.enqueue(upload("/retry"), session: ssh)
        try await waitFor { await service.started.count == 1 }
        await service.finish("/retry", error: .localIO("disk full"))
        try await waitFor { state(queue, id) == .failed }
        await service.setConflict("/retry")
        queue.retry(id, session: ssh)
        try await waitFor { state(queue, id) == .awaitingOverwrite }
        queue.cancel(id)
        #expect(state(queue, id) == .cancelled)
        #expect(await service.started.count == 1)
        #expect(!registry.hasActivities)
    }

    @Test func uncertainCommitCannotBeRetriedOrClearedAsOrdinaryFailure() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let ssh = session(), id = try queue.enqueue(upload("/uncertain"), session: ssh)
        try await waitFor { await service.started.count == 1 }
        await service.finish("/uncertain", error: .commitUncertain(try SFTPPath("/uncertain")))
        try await waitFor { state(queue, id) == .uncertain }
        queue.retry(id, session: ssh)
        queue.clearFinished(sessionID: ssh.id)
        #expect(state(queue, id) == .uncertain)
        #expect(await service.started.count == 1)
        #expect(!registry.hasActivities)
        queue.acknowledgeUncertain(id)
        #expect(state(queue, id) == nil)
        #expect(await service.started.count == 1)
    }

    @Test func sessionCloseCancelsOnlyItsTasksEvenForSameHostAlias() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(concurrency: 1, registry: registry, connect: { _ in service })
        let firstSSH = session(), otherSSH = session()
        let first = try queue.enqueue(upload("/first"), session: firstSSH)
        let pending = try queue.enqueue(upload("/pending"), session: firstSSH)
        let other = try queue.enqueue(upload("/other"), session: otherSSH)
        try await waitFor { await service.started.count == 1 }
        registry.cancel(sessionID: firstSSH.id)
        #expect(!registry.hasActivity(surfaceID: firstSSH.surfaceID!))
        #expect(registry.hasActivity(surfaceID: otherSSH.surfaceID!))
        #expect(state(queue, pending) == .cancelled)
        #expect(state(queue, other) == .queued)
        await service.finish("/first")
        try await waitFor { await service.started.count == 2 }
        #expect(state(queue, first) == .cancelled)
        #expect(!registry.hasActivity(surfaceID: firstSSH.surfaceID!))
        #expect(registry.hasActivity(surfaceID: otherSSH.surfaceID!))
        await service.finish("/other")
        try await waitFor { state(queue, other) == .completed }
        #expect(!registry.hasActivities)
    }

    @Test func mutationAcknowledgementLossRequiresVerification() async throws {
        let service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let id = try queue.enqueue(.delete(SFTPPath("/file"), directory: false), session: session())
        try await waitFor { await service.started.count == 1 }
        await service.finish("/file", error: .timeout)
        try await waitFor { state(queue, id) == .uncertain }
        #expect(!registry.hasActivities)
    }
    @Test func progressEstimatesRequireEnoughSamplesAndResetAtCommit() {
        var metrics = SFTPTransferMetrics()
        metrics.record(.init(bytesTransferred: 0, totalBytes: 2097152, phase: .transferring), at: 10)
        metrics.record(.init(bytesTransferred: 524288, totalBytes: 2097152, phase: .transferring), at: 10.5)
        #expect(metrics.bytesPerSecond == nil)
        metrics.record(.init(bytesTransferred: 1048576, totalBytes: 2097152, phase: .transferring), at: 11)
        #expect(metrics.bytesPerSecond == 1048576)
        #expect(metrics.secondsRemaining == 1)
        #expect(metrics.isCurrent(at: 12))
        #expect(!metrics.isCurrent(at: 15))
        metrics.record(.init(bytesTransferred: 2097152, totalBytes: 2097152, phase: .committing), at: 12)
        #expect(metrics.bytesPerSecond == nil)
        #expect(metrics.secondsRemaining == nil)
        metrics.record(.init(bytesTransferred: 0, totalBytes: 0, phase: .transferring), at: 13)
        #expect(metrics.bytesPerSecond == nil)
        #expect(SFTPTransferMetrics.size(1024) == "1.0 KiB")
        #expect(SFTPTransferMetrics.size(0) == "0 B")
    }

    @Test func smallUnknownAndStalledTransfersDoNotShowMisleadingETA() {
        var small = SFTPTransferMetrics()
        small.record(.init(bytesTransferred: 0, totalBytes: 524288, phase: .transferring), at: 0)
        small.record(.init(bytesTransferred: 524288, totalBytes: 524288, phase: .transferring), at: 2)
        #expect(small.bytesPerSecond == nil)
        var unknown = SFTPTransferMetrics()
        unknown.record(.init(bytesTransferred: 0, totalBytes: nil, phase: .transferring), at: 0)
        unknown.record(.init(bytesTransferred: 1048576, totalBytes: nil, phase: .transferring), at: 2)
        #expect(unknown.bytesPerSecond == 524288)
        #expect(unknown.secondsRemaining == nil)
        unknown.record(.init(bytesTransferred: 1048576, totalBytes: nil, phase: .transferring), at: 6)
        unknown.record(.init(bytesTransferred: 1048576, totalBytes: nil, phase: .transferring), at: 7)
        #expect(unknown.secondsRemaining == nil)
    }

    @Test func batchPresentationIndexPreservesOrderAndProtectedGroups() throws {
        let ssh = session(), batch = UUID(), other = UUID()
        var first = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/first"), accessURL: nil, batchID: batch, state: .completed)
        let second = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/second"), accessURL: nil, batchID: other, state: .paused)
        let third = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/third"), accessURL: nil, batchID: batch, state: .completed)
        let standalone = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/alone"), accessURL: nil)
        let index = SFTPTransferBatchIndex([first, second, third, standalone])
        #expect(index.jobs[batch]?.map(\.id) == [first.id, third.id])
        #expect(index.jobs[other]?.map(\.id) == [second.id] && index.jobs.count == 2)
        #expect(index.protectedBatchIDs == [other])
        first.cleanupNeedsAttention = true
        #expect(SFTPTransferBatchIndex([first, second]).protectedBatchIDs == [batch, other])
    }

    @Test func batchPresentationBenchmarkHasEquivalentResults() throws {
        let ssh = session(), batchIDs = (0..<200).map { _ in UUID() }
        let operation = try upload("/benchmark")
        let jobs = (0..<20000).map { index in
            SFTPTransferJob(id: UUID(), session: ssh, operation: operation, accessURL: nil,
                batchID: batchIDs[index % batchIDs.count], state: index == 0 ? .paused : .completed)
        }
        let start = ProcessInfo.processInfo.systemUptime
        let old = batchIDs.map { id in jobs.filter { $0.batchID == id }.map(\.id) }
        let middle = ProcessInfo.processInfo.systemUptime
        let index = SFTPTransferBatchIndex(jobs)
        let grouped = batchIDs.map { index.jobs[$0, default: []].map(\.id) }
        let end = ProcessInfo.processInfo.systemUptime
        #expect(old == grouped && index.protectedBatchIDs == [batchIDs[0]])
        print("Batch presentation: 200 batches / 20000 records; scans=\(middle - start)s; indexed=\(end - middle)s")
    }

    @Test func fullByteCountIsNotCompletedUntilJobFinishes() throws {
        var job = SFTPTransferJob(id: UUID(), session: session(), operation: .upload(URL(fileURLWithPath: "/tmp/a"), try SFTPPath("/a")), accessURL: nil)
        job.state = .running
        job.progress = .init(bytesTransferred: 1024, totalBytes: 1024, phase: .committing)
        #expect(job.statusDescription == L10n.tr("Finalizing file…"))
        job.progress = .init(bytesTransferred: 1024, totalBytes: 1024, phase: .completed)
        #expect(job.statusDescription == L10n.tr("Finishing task…"))
        job.state = .completed
        #expect(job.statusDescription == L10n.tr("Completed"))
        #expect(SFTPTaskSummary([job]).text == (L10n.tr("\(1) finished")))
        job.state = .awaitingOverwrite
        #expect(SFTPTaskSummary([job]).active == 1)
        #expect(SFTPTaskSummary([job]).attention == 1)
    }

    private func requests(_ count: Int, prefix: String = "/batch") throws -> [SFTPTransferRequest] {
        try (0..<count).map { SFTPTransferRequest(operation: try upload("\(prefix)/\($0)"), expectedBytes: 10) }
    }
    private func batch(_ queue: SFTPTransferQueue, _ requests: [SFTPTransferRequest], ssh: SSHSession) throws -> UUID {
        try queue.enqueueBatch(requests, session: ssh, direction: .upload,
                               sourceDirectories: ["/tmp"], destinationDirectory: "/batch")
    }

    @Test func hundredAndThousandFilesAreAcceptedAndCompletedAsWholeBatches() async throws {
        for count in [100, 1000] {
            let service = ControlledFileService(), queue = SFTPTransferQueue(connect: { _ in service })
            await service.automaticallyFinish()
            let id = try batch(queue, requests(count), ssh: session())
            #expect(queue.batches.first?.jobIDs.count == count)
            #expect(queue.jobs(in: id).count == count)
            try await waitFor { queue.jobs(in: id).allSatisfy { $0.state == .completed } }
            let summary = SFTPBatchSummary(queue.jobs(in: id))
            #expect(summary.count == count && summary.completed == count)
            #expect(summary.totalBytes == UInt64(count * 10))
            #expect(summary.transferredBytes == summary.totalBytes)
            #expect(await service.started.count == count)
            #expect(await service.peak <= 2)
        }
    }

    @Test func admissionRejectsDuplicatesWrongDirectionAndOverflowWithoutPartialWork() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        let ssh = session()
        let request = try requests(1)[0]
        #expect(throws: (any Error).self) { try batch(queue, [request, request], ssh: ssh) }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        let invalid = SFTPTransferRequest(operation: .createDirectory(try SFTPPath("/invalid")))
        #expect(throws: (any Error).self) { try batch(queue, [request, invalid], ssh: ssh) }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        let id = try batch(queue, requests(10000), ssh: ssh)
        #expect(throws: (any Error).self) { try batch(queue, requests(1, prefix: "/other"), ssh: ssh) }
        #expect(queue.batches.count == 1 && queue.jobs.count == 10000)
        queue.cancelBatch(id)
        try await waitFor { !queue.jobs.contains { $0.state.isActive } }
    }

    @Test func batchCancellationHoldsRunningSlotsAndProtectsOtherSessions() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        let ssh = session(), other = session()
        let id = try batch(queue, requests(3), ssh: ssh)
        let otherID = try queue.enqueue(upload("/other"), session: other)
        try await waitFor { await service.started.count == 1 }
        queue.cancelBatch(id)
        #expect(queue.jobs(in: id).filter { $0.state == .cancelling }.count == 1)
        #expect(queue.jobs(in: id).filter { $0.state == .cancelled }.count == 2)
        #expect(state(queue, otherID) == .queued)
        await service.finish("/batch/0")
        try await waitFor { await service.started.count == 2 }
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .cancelled })
        await service.finish("/other")
        try await waitFor { state(queue, otherID) == .completed }
    }

    @Test func batchPoliciesAreScopedAndRetriesProtectUncertainAndCompletedFiles() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let ssh = session()
        await service.setConflict("/batch/0")
        await service.setConflict("/batch/1")
        let id = try batch(queue, requests(2), ssh: ssh)
        try await waitFor { queue.jobs(in: id).allSatisfy { $0.state == .awaitingOverwrite } }
        queue.setPolicy(.replace, batchID: id, session: session()) // Same alias, different session.
        #expect(queue.batches.first?.policy == .ask)
        queue.setPolicy(.replace, batchID: id, session: ssh)
        try await waitFor { await service.started.count == 2 }
        await service.finish("/batch/0")
        await service.finish("/batch/1", error: .commitUncertain(try SFTPPath("/batch/1")))
        try await waitFor { queue.jobs(in: id).contains { $0.state == .uncertain } }
        queue.retryBatch(id, session: ssh)
        queue.clearFinished()
        #expect(queue.jobs(in: id).count == 2)
        #expect(await service.started.count == 2)
        let uncertainID = try #require(queue.jobs(in: id).first { $0.state == .uncertain }?.id)
        queue.acknowledgeUncertain(uncertainID)
        queue.retryBatch(id, session: ssh)
        #expect(state(queue, uncertainID) == .verified)
        #expect(await service.started.count == 2)
        queue.clearFinished()
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        let skipID = try batch(queue, requests(2), ssh: ssh)
        queue.setPolicy(.skip, batchID: skipID, session: ssh)
        try await waitFor { queue.jobs(in: skipID).allSatisfy { $0.state == .skipped } }
        #expect(await service.started.count == 2)
        let fresh = try queue.enqueue(upload("/batch/0"), session: ssh)
        try await waitFor { state(queue, fresh) == .awaitingOverwrite }
        queue.cancel(fresh)
    }

    @Test func onlyFailedAndCancelledChildrenRetryWithFreshConflictConsent() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        let ssh = session(), id = try batch(queue, requests(3), ssh: ssh)
        try await waitFor { await service.started.count == 2 }
        await service.finish("/batch/0")
        await service.finish("/batch/1", error: .localIO("disk full"))
        try await waitFor { await service.started.count == 3 }
        queue.cancelBatch(id)
        await service.finish("/batch/2")
        try await waitFor { queue.jobs(in: id).allSatisfy { !$0.state.isActive } }
        await service.setConflict("/batch/1")
        await service.setConflict("/batch/2")
        queue.retryBatch(id, session: ssh)
        try await waitFor { queue.jobs(in: id).filter { $0.state == .awaitingOverwrite }.count == 2 }
        #expect(queue.jobs(in: id).filter { $0.state == .completed }.count == 1)
        #expect(await service.started.count == 3)
        queue.cancelBatch(id)
    }

    @Test func sessionsTakeTurnsInsteadOfLargeBatchStarvingOtherConnections() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        let first = try batch(queue, requests(3, prefix: "/a"), ssh: session())
        let second = try batch(queue, requests(2, prefix: "/b"), ssh: session())
        let third = try batch(queue, requests(2, prefix: "/c"), ssh: session())
        try await waitFor { await service.started.count == 1 }
        await service.finish("/a/0")
        try await waitFor { await service.started.count == 2 }
        #expect(await service.started.last == "/b/0")
        await service.finish("/b/0")
        try await waitFor { await service.started.count == 3 }
        #expect(await service.started.last == "/c/0")
        queue.cancel(ids: Set(queue.jobs.map(\.id)))
        await service.finish("/c/0")
        try await waitFor { !queue.jobs.contains { $0.state.isActive } }
        #expect([first, second, third].allSatisfy { queue.jobs(in: $0).count > 0 })
    }

    @Test func batchCompletionCoalescesVisibleBrowserRefreshes() async throws {
        let service = ControlledFileService(), queue = SFTPTransferQueue(connect: { _ in service })
        await service.automaticallyFinish()
        let ssh = session(), model = SFTPBrowserModel(session: ssh, queue: queue, connect: { _ in service })
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/batch"))
        model.resumeBrowsing()
        try await waitFor { !model.isLoading }
        let id = try batch(queue, requests(100), ssh: ssh)
        try await waitFor { queue.jobs(in: id).allSatisfy { $0.state == .completed } && !model.isLoading && !model.hasPendingDirectoryUpdate }
        #expect(await service.browseCount >= 2)
        #expect(await service.browseCount < 10)
        model.shutdown()
    }

    @Test func batchProgressIsByteWeightedAndUnknownTotalsStayUnknown() throws {
        var small = SFTPTransferJob(id: UUID(), session: session(), operation: try upload("/s"), accessURL: nil, expectedBytes: 10)
        var large = SFTPTransferJob(id: UUID(), session: session(), operation: try upload("/l"), accessURL: nil, expectedBytes: 90)
        small.state = .completed
        large.state = .running
        large.progress = .init(bytesTransferred: 45, totalBytes: 90, phase: .transferring)
        let summary = SFTPBatchSummary([small, large])
        #expect(summary.totalBytes == 100 && summary.transferredBytes == 55)
        #expect(summary.completed == 1 && summary.active == 1)
        large.expectedBytes = nil
        large.progress = nil
        #expect(SFTPBatchSummary([small, large]).totalBytes == nil)
    }

    @Test func skippedAndReportRowsDoNotInflateTransferBytesOrHideKnownTotals() throws {
        let ssh = session()
        let done = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/changed"), accessURL: nil,
                                   expectedBytes: 100, state: .completed)
        let skipped = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/skip"), accessURL: nil,
                                      expectedBytes: 900, state: .skipped)
        let report = SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/unchanged"), nil),
                                     accessURL: nil, expectedBytes: nil, state: .skipped)
        let summary = SFTPBatchSummary([done, skipped, report])
        #expect(summary.count == 3 && summary.skipped == 2)
        #expect(summary.totalBytes == 100 && summary.transferredBytes == 100)
        #expect(summary.isFinishedSuccessfully)
    }
    @Test func terminalProblemsAndCommittingNeverCountAsSuccessfulCompletion() throws {
        let ssh = session()
        let completed = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/done"), accessURL: nil,
                                        expectedBytes: 100, state: .completed)
        #expect(!SFTPBatchSummary([]).isFinishedSuccessfully)
        for state in [SFTPTransferJob.State.failed, .cancelled, .uncertain, .running, .awaitingOverwrite, .queued, .cancelling] {
            var problem = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/problem"), accessURL: nil,
                                          expectedBytes: 100, state: state)
            problem.progress = .init(bytesTransferred: 100, totalBytes: 100, phase: .committing)
            #expect(!SFTPBatchSummary([completed, problem]).isFinishedSuccessfully)
        }
        let verified = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/verified"), accessURL: nil,
                                       expectedBytes: 0, state: .verified)
        #expect(SFTPBatchSummary([completed, verified]).isFinishedSuccessfully)
    }

    @Test func fullByteCountStillReportsVerificationAndFinalization() throws {
        let ssh = session()
        for phase in [SFTPTransferProgress.Phase.verifying, .committing, .completed] {
            var job = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/file"), accessURL: nil,
                expectedBytes: 100, state: .running)
            job.progress = .init(bytesTransferred: 100, totalBytes: 100, phase: phase)
            let summary = SFTPBatchSummary([job])
            #expect(summary.transferredBytes == summary.totalBytes && !summary.isFinishedSuccessfully)
            #expect(summary.phaseDescription == (phase == .verifying ? ("1 " + L10n.tr("verifying")) : ("1 " + L10n.tr("finalizing"))))
        }
    }

    @Test func unchangedFilterNeverHidesExcludedFailedOrActiveItems() throws {
        let ssh = session()
        let unchanged = SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/same"), nil),
            accessURL: nil, synchronizationAction: .keep, synchronizationReportKind: .unchanged, state: .skipped)
        let excluded = SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/excluded"), nil),
            accessURL: nil, synchronizationAction: .skip, state: .skipped)
        let failure = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/failed"), accessURL: nil,
            synchronizationAction: .update, state: .failed)
        let active = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/active"), accessURL: nil,
            synchronizationAction: .update, state: .running)
        let ordinarySkip = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/ordinary"), accessURL: nil, state: .skipped)
        let jobs = [unchanged, excluded, failure, active, ordinarySkip]
        #expect(SFTPBatchSummary.visibleJobs(jobs).map(\.id) == [excluded, failure, active, ordinarySkip].map(\.id))
        #expect(SFTPBatchSummary.visibleJobs(jobs, showUnchanged: true).map(\.id) == jobs.map(\.id))
        let summary = SFTPBatchSummary(jobs)
        #expect(summary.unchanged == 1 && summary.skipped == 2 && summary.failed == 1 && summary.active == 1)
        #expect(!summary.isFinishedSuccessfully)
        #expect(excluded.statusDescription == L10n.tr("Skipped") && ordinarySkip.statusDescription == L10n.tr("Skipped"))
    }
    @Test func synchronizationSummarySeparatesAddedUpdatedDeletedAndUnchanged() throws {
        let ssh = session()
        let operations: [(SFTPSyncItem.Action, String)] = [(.add, "/added"), (.update, "/updated"), (.delete, "/deleted")]
        var jobs = try operations.map { action, path in
            SFTPTransferJob(id: UUID(), session: ssh, operation: try upload(path), accessURL: nil,
                            expectedBytes: 0, synchronizationAction: action, state: .completed)
        }
        jobs.append(SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/same"), nil),
                                   accessURL: nil, synchronizationAction: .keep, synchronizationReportKind: .unchanged, state: .skipped))
        let summary = SFTPBatchSummary(jobs)
        #expect(summary.synchronizationText == (L10n.tr("\(4) items") + " · " + "1 " + L10n.tr("added") + " · " + "1 " + L10n.tr("updated") + " · " + "1 " + L10n.tr("deleted") + " · " + "1 " + L10n.tr("unchanged")))
        #expect(summary.isFinishedSuccessfully && summary.skipped == 0)
    }

    @Test func onlySuccessfulSynchronizationSkipReportsMoveOutOfFiles() throws {
        let ssh = session()
        var excluded = SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/excluded"), nil),
            accessURL: nil, synchronizationAction: .skip, state: .skipped)
        let skipped = excluded
        excluded.state = .failed
        let ordinary = SFTPTransferJob(id: UUID(), session: ssh, operation: .scanReport(try SFTPPath("/ordinary"), nil),
            accessURL: nil, state: .skipped)
        let transfer = SFTPTransferJob(id: UUID(), session: ssh, operation: try upload("/file"), accessURL: nil,
            synchronizationAction: .update, state: .skipped)
        #expect(SFTPBatchSummary.fileJobs([skipped, excluded, ordinary, transfer]).map(\.id) == [excluded, ordinary, transfer].map(\.id))
        #expect(!excluded.isSkippedSynchronizationReport && !ordinary.isSkippedSynchronizationReport && !transfer.isSkippedSynchronizationReport)
    }

}

@MainActor
struct SFTPToolbarPresentationTests {
    private let factory = SFTPTestSessionFactory()
    private func job(_ session: SSHSession, state: SFTPTransferJob.State, batchID: UUID? = nil) throws -> SFTPTransferJob {
        var result = SFTPTransferJob(id: UUID(), session: session, operation: .createDirectory(try SFTPPath("/test")),
                                    accessURL: nil, batchID: batchID)
        result.state = state
        return result
    }
    private func state(_ surfaceIDs: Set<UUID>, jobs: [SFTPTransferJob] = [],
                       sessions: [UUID: SSHSession] = [:], batches: [SFTPTransferBatch] = [], panel: Bool = false) -> SFTPToolbarPresentation {
        SFTPToolbarPresentation(surfaceIDs: surfaceIDs, sessions: sessions,
                                jobs: jobs, batches: batches, panelVisible: panel)
    }

    @Test func filesNeedAReadySelectedTerminalButAnOpenPanelCanAlwaysClose() {
        let ready = factory.ready(alias: "ready")
        var pending = factory.ready(alias: "pending"); pending.state = .connecting
        let surfaces: Set<UUID> = [ready.surfaceID!, pending.surfaceID!]
        let sessions = [ready.id: ready, pending.id: pending]
        let waiting = SFTPToolbarPresentation(surfaceIDs: surfaces, sessions: sessions, jobs: [], batches: [], panelVisible: false, selectedSurfaceID: pending.surfaceID)
        #expect(!waiting.canToggleFiles && !waiting.canOpenFiles)
        let connected = SFTPToolbarPresentation(surfaceIDs: surfaces, sessions: sessions, jobs: [], batches: [], panelVisible: false, selectedSurfaceID: ready.surfaceID)
        #expect(connected.canToggleFiles && connected.canOpenFiles)
        let local = state([UUID()], panel: false)
        #expect(!local.canToggleFiles)
        #expect(state([UUID()], panel: true).canToggleFiles)
    }

    @Test func localTabAndFinishedHistoryHaveNoActiveBadge() throws {
        var session = factory.ready(alias: "host")
        session.state = .ended
        let records = try [job(session, state: .completed), job(session, state: .failed), job(session, state: .uncertain)]
        let context = state([session.surfaceID!], jobs: records)
        #expect(context.badgeText.isEmpty && context.summary.attentionCount == 2)
        #expect(context.showsTransfers)
        #expect(!context.panelVisible)
        #expect(state([session.surfaceID!], jobs: records, panel: true).panelVisible)
        let local = state([UUID()], jobs: records)
        #expect(local.sessionIDs.isEmpty && local.summary.attentionCount == 0 && local.badgeText.isEmpty)
        #expect(!local.showsTransfers)
        #expect(local.transferTitle.contains(L10n.tr("This tab's transfers · ")))
    }

    @Test func transferEntryHidesHistoryButKeepsActiveAndUnresolvedTasks() throws {
        let session = factory.ready(alias: "host")
        let surfaces: Set<UUID> = [session.surfaceID!]
        #expect(!state(surfaces).showsTransfers)
        for status: SFTPTransferJob.State in [.completed, .cancelled, .skipped] {
            #expect(!state(surfaces, jobs: [try job(session, state: status)]).showsTransfers)
        }
        for status: SFTPTransferJob.State in [.queued, .running, .pausing, .paused, .cancelling, .awaitingOverwrite, .failed, .uncertain] {
            #expect(state(surfaces, jobs: [try job(session, state: status)]).showsTransfers)
        }
        var record = try job(session, state: .cancelled)
        record.cleanupNeedsAttention = true
        #expect(state(surfaces, jobs: [record]).showsTransfers)
    }

    @Test func tabSummaryIncludesBothSplitsAndEarlierConnectionsButExcludesOtherTabs() throws {
        var old = factory.ready(alias: "same-host"), left = factory.ready(alias: "same-host")
        let right = factory.ready(alias: "right"), other = factory.ready(alias: "other-tab")
        old.surfaceID = left.surfaceID
        old.state = .draining
        left.state = .ended
        let records = try [job(old, state: .running), job(left, state: .awaitingOverwrite),
                           job(right, state: .paused), job(other, state: .queued)]
        // Old sessions can be absent from the manager and still have live transfer records.
        let context = state([left.surfaceID!, right.surfaceID!], jobs: records,
                            sessions: [right.id: right, other.id: other])
        #expect(context.summary.activeCount == 3 && context.summary.pausedCount == 1)
        #expect(context.summary.attentionCount == 1 && context.badgeText == "3")
        #expect(context.sessionIDs == Set([old.id, left.id, right.id]))
        #expect(context.transferTitle.contains(" · " + L10n.tr("\(1) need attention")))
        #expect(state([other.surfaceID!], jobs: records).badgeCount == 1)
    }

    @Test func scannerWithNoDiscoveredFilesIsIncludedOnlyInItsTab() {
        var session = factory.ready(alias: "host")
        session.state = .draining
        let batch = SFTPTransferBatch(id: UUID(), sessionID: session.id, host: session.alias, direction: .upload,
                                      sourceDirectories: [], destinationDirectory: "/", jobIDs: [], scanState: .scanning, createdAt: Date())
        let sessions = [session.id: session]
        let context = state([UUID(), session.surfaceID!], sessions: sessions, batches: [batch])
        #expect(context.summary.scanningCount == 1 && context.summary.activeCount == 0 && context.badgeText == "1")
        #expect(context.showsTransfers)
        #expect(!state([UUID()], sessions: sessions, batches: [batch]).showsTransfers)
        #expect(state([UUID()], sessions: sessions, batches: [batch]).badgeText.isEmpty)
    }

    @Test func tabScopeTracksSplitMembershipWithoutReplacingItsIdentity() throws {
        let left = factory.ready(alias: "left"), right = factory.ready(alias: "right")
        let scope = SFTPTabTransferScope(), id = scope.id
        let records = try [job(left, state: .running), job(right, state: .paused)]
        scope.surfaceIDs = [left.surfaceID!]
        #expect(state(scope.surfaceIDs, jobs: records).badgeCount == 1)
        scope.surfaceIDs.insert(right.surfaceID!)
        #expect(state(scope.surfaceIDs, jobs: records).badgeCount == 2)
        scope.surfaceIDs.remove(left.surfaceID!)
        #expect(state(scope.surfaceIDs, jobs: records).sessionIDs == [right.id])
        #expect(scope.id == id)
    }

    @Test func largeTaskCountsUseCompactBadgeAndPreserveExactTooltipCount() throws {
        let session = factory.ready(alias: "host")
        let records = try (0..<101).map { _ in try job(session, state: .queued) }
        let context = state([session.surfaceID!], jobs: records)
        #expect(context.badgeText == "99+")
        #expect(context.transferTitle.contains(L10n.tr("\(101) active")))
    }

    @Test func incompleteScanWarnsWithoutDuplicatingItsFileError() throws {
        let session = factory.ready(alias: "host")
        let batch = SFTPTransferBatch(id: UUID(), sessionID: session.id, host: session.alias, direction: .upload,
                                      sourceDirectories: [], destinationDirectory: "/", jobIDs: [], scanState: .failed, createdAt: Date())
        #expect(SFTPTransferMenuSummary(jobs: [], batches: [batch]).attentionCount == 1)
        #expect(SFTPTransferMenuSummary(jobs: [], batches: [batch]).text == (L10n.tr("\(0) active") + " · " + L10n.tr("\(1) need attention")))
        let failed = try job(session, state: .failed, batchID: batch.id)
        #expect(SFTPTransferMenuSummary(jobs: [failed], batches: [batch]).attentionCount == 1)
        let unrelated = try job(session, state: .failed)
        #expect(SFTPTransferMenuSummary(jobs: [unrelated], batches: [batch]).text == (L10n.tr("\(0) active") + " · " + L10n.tr("\(2) need attention")))
        #expect(SFTPTransferMenuSummary(jobs: [], batches: []).menuTitle == L10n.tr("Transfers"))
    }
}

@MainActor
struct SFTPPauseQueueTests {
    private let factory = SFTPTestSessionFactory()
    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<3000 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }

    @Test func pauseAndCommitAreMutuallyExclusiveAndCommitCannotBeReset() throws {
        let paused = SFTPTransferControl()
        #expect(paused.requestPause())
        #expect(throws: (any Error).self) { try paused.check() }
        #expect(throws: (any Error).self) { try paused.beginCommit() }
        paused.reset(); try paused.check(); try paused.beginCommit()
        #expect(!paused.requestPause() && paused.isCommitting)
        paused.reset()
        #expect(paused.isCommitting && !paused.requestPause())
    }

    @Test func cancellationTakesPriorityOverPause() async throws {
        let control = SFTPTransferControl(); #expect(control.requestPause())
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try control.check()
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    @Test func pausedQueuedFileDoesNotRunOrCountAsCompletedAndCanResume() async throws {
        let session = factory.ready(alias: "pause-test"), service = ControlledFileService()
        let queue = SFTPTransferQueue(connect: { _ in service })
        let first = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/first"), SFTPPath("/first")), session: session)
        let second = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/second"), SFTPPath("/second")), session: session)
        let third = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/third"), SFTPPath("/third")), session: session)
        queue.pause(third)
        try await waitFor { await service.started.count == 2 }
        #expect(queue.jobs.first { $0.id == third }?.state == .paused)
        let summary = SFTPBatchSummary(queue.jobs)
        #expect(summary.paused == 1 && summary.active == 3 && !summary.isFinishedSuccessfully)
        #expect(SFTPTaskSummary(queue.jobs).text.contains(L10n.tr("\(1) paused")))
        #expect(SFTPTransferMenuSummary(jobs: queue.jobs, batches: []).status.contains(L10n.tr("\(1) paused")))
        #expect(await !service.started.contains("/third"))
        await service.finish("/first"); await service.finish("/second")
        try await waitFor { queue.jobs.filter { $0.state == .completed }.count == 2 }
        #expect(queue.jobs.first { $0.id == third }?.state == .paused)
        queue.clearFinished()
        #expect(queue.jobs.count == 1 && queue.jobs[0].id == third)
        queue.resume(third, session: session)
        try await waitFor { await service.started.contains("/third") }
        await service.finish("/third")
        try await waitFor { queue.jobs[0].state == .completed }
        #expect(queue.jobs[0].progress?.bytesTransferred == 10)
        #expect(queue.jobs.allSatisfy { $0.id != first && $0.id != second })
    }

    @Test func terminalExitCancelsPausedChildrenButDoesNotCancelRunningChildren() async throws {
        let session = factory.ready(alias: "exit-pause"), service = ControlledFileService(), registry = SFTPActivityRegistry()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let first = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/first"), SFTPPath("/first")), session: session)
        let second = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/second"), SFTPPath("/second")), session: session)
        let paused = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/paused"), SFTPPath("/paused")), session: session)
        queue.pause(paused)
        try await waitFor { await service.started.count == 2 }
        registry.terminalExited(sessionID: session.id)
        #expect(queue.jobs.first { $0.id == paused }?.state == .cancelled)
        #expect(queue.jobs.first { $0.id == first }?.state == .running)
        #expect(queue.jobs.first { $0.id == second }?.state == .running)
        #expect(registry.hasActivity(sessionID: session.id))
        await service.finish("/first"); await service.finish("/second")
        try await waitFor { !registry.hasActivity(sessionID: session.id) }
        #expect(await !service.started.contains("/paused"))
    }

    @Test func anotherSessionCannotResumeOrRestartAPausedFile() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "same-host")
        let queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        _ = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/first"), SFTPPath("/first")), session: session)
        let paused = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/second"), SFTPPath("/second")), session: session)
        queue.pause(paused)
        let other = factory.ready(alias: "same-host")
        queue.resume(paused, session: other); queue.restart(paused, session: other)
        #expect(queue.jobs.first { $0.id == paused }?.state == .paused)
        try await waitFor { await service.started.contains("/first") }
        queue.cancelBatch(UUID())
        queue.cancel(paused)
        await service.finish("/first")
        try await waitFor { queue.jobs.allSatisfy { !$0.state.isActive } }
        #expect(await !service.started.contains("/second"))
    }

    @Test func cancellingManyPausedFilesLimitsCleanupChannelsAndRetainsActivityUntilClose() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "cleanup-limit"), registry = SFTPActivityRegistry()
        await service.retainCheckpoints()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        for index in 0..<4 {
            let id = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/source"), SFTPPath("/target-\(index)")), session: session)
            try await waitFor { queue.jobs.first { $0.id == id }?.progress?.bytesTransferred == 1 }
            queue.pause(id)
            try await waitFor { queue.jobs.first { $0.id == id }?.state == .paused }
        }
        queue.cancel(ids: Set(queue.jobs.map(\.id)))
        try await waitFor { await service.started.count == 2 }
        #expect(queue.jobs.allSatisfy { $0.state == .cancelling })
        #expect(registry.hasActivity(sessionID: session.id))
        #expect(await service.peak == 2)
        let first = await service.started
        for path in first { await service.finish(path) }
        try await waitFor { await service.started.count == 4 }
        #expect(queue.jobs.filter { $0.state == .cancelled }.count == 2)
        let later = await service.started.filter { !first.contains($0) }
        for path in later { await service.finish(path) }
        try await waitFor { queue.jobs.allSatisfy { $0.state == .cancelled } }
        #expect(await service.peak == 2)
        #expect(!registry.hasActivity(sessionID: session.id))
    }

    @Test(arguments: [false, true])
    func failedPartialCleanupRetainsPathAndCannotBeRetriedOrCleared(pauseFirst: Bool) async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "cleanup-error")
        await service.retainCheckpoints()
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry(), connect: { _ in service })
        let id = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/source"), SFTPPath("/target")), session: session)
        try await waitFor { queue.jobs.first?.progress?.bytesTransferred == 1 }
        if pauseFirst { queue.pause(id); try await waitFor { queue.jobs.first?.state == .paused } }
        queue.cancel(id)
        try await waitFor { await service.started.count == 1 }
        let path = try #require(await service.started.first)
        try await waitFor { queue.jobs.first?.progress?.verification?.stage == .cleanup }
        #expect(queue.jobs.first?.progress?.verification?.bytesRead == 0)
        #expect(queue.jobs.first?.progress?.bytesTransferred == 1)
        await service.finish(path, error: .server(code: 3, message: "denied"))
        try await waitFor { queue.jobs.first?.state == .cancelled }
        #expect(queue.jobs.first?.partialPath == path)
        #expect(queue.jobs.first?.partialBytes == 1)
        #expect(queue.jobs.first?.canRetry == false)
        queue.clearFinished()
        #expect(queue.jobs.count == 1)
        #expect(SFTPTaskSummary(queue.jobs).attention == 1)
        #expect(SFTPTransferMenuSummary(jobs: queue.jobs, batches: []).attentionCount == 1)
        let other = factory.ready(alias: "cleanup-error")
        queue.retryCleanup(id, session: other); queue.retry(id, session: session)
        #expect(await service.started.count == 1)
        queue.retryCleanup(id, session: session)
        try await waitFor { await service.started.count == 2 }
        await service.finish(path)
        try await waitFor { queue.jobs.first?.state == .cancelled }
        #expect(queue.jobs.first?.cleanupNeedsAttention == false && queue.jobs.first?.partialPath == nil)
        #expect(SFTPTaskSummary(queue.jobs).attention == 0)
        queue.clearFinished()
        #expect(queue.jobs.isEmpty)
    }

    @Test func abandoningCleanupRecordDoesNotAttemptAnotherDelete() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "cleanup-forget")
        await service.retainCheckpoints()
        let queue = SFTPTransferQueue(registry: SFTPActivityRegistry(), connect: { _ in service })
        let id = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/source"), SFTPPath("/target")), session: session)
        try await waitFor { queue.jobs.first?.progress?.bytesTransferred == 1 }
        queue.pause(id); try await waitFor { queue.jobs.first?.state == .paused }
        let path = try #require(queue.jobs.first?.partialPath)
        queue.cancel(id); try await waitFor { await service.started.count == 1 }
        await service.finish(path, error: .connectionClosed)
        try await waitFor { queue.jobs.first?.state == .cancelled }
        try Data().write(to: URL(fileURLWithPath: session.terminalExitPath))
        queue.retryCleanup(id, session: session)
        #expect(await service.started.count == 1)
        #expect(queue.jobs.first?.cleanupNeedsAttention == true)
        queue.forgetCleanup(id)
        #expect(queue.jobs.first?.cleanupNeedsAttention == false && queue.jobs.first?.partialPath == nil)
        #expect(queue.jobs.first?.message?.contains(L10n.tr("Cleanup record removed. The partial file was not deleted.")) == true)
        #expect(await service.started.count == 1)
        queue.clearFinished()
        #expect(queue.jobs.isEmpty)
    }

    @Test func cancellationWhileResumeConflictChannelClosesStillCleansPartial() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "resume-cancel-race"), registry = SFTPActivityRegistry()
        await service.retainCheckpoints(); await service.automaticallyFinish()
        let queue = SFTPTransferQueue(registry: registry, connect: { _ in service })
        let id = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/source"), SFTPPath("/target")), session: session)
        try await waitFor { queue.jobs.first?.progress?.bytesTransferred == 1 }
        queue.pause(id); try await waitFor { queue.jobs.first?.state == .paused }
        await service.setConflict("/target"); await service.holdNextClose()
        queue.resume(id, session: session)
        try await waitFor { await service.isClosing }
        queue.cancel(id); await service.releaseClose()
        try await waitFor { queue.jobs.first?.state == .cancelled }
        #expect(await service.started.count == 1)
        #expect(queue.jobs.first?.message == L10n.tr("Cancelled; partial file removed."))
        #expect(!registry.hasActivity(sessionID: session.id))
    }

    @Test func missingResumeMetadataFallsBackBeforeWritingAndDisablesRunningPause() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "metadata-fallback")
        await service.advertiseUnsupportedResume()
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueue(.upload(URL(fileURLWithPath: "/tmp/source"), SFTPPath("/target")), session: session)
        try await waitFor { await service.started.contains("/target") }
        let job = queue.jobs.first { $0.id == id }!
        #expect(job.state == .running && !job.supportsPause && !job.canPause)
        await service.finish("/target")
        try await waitFor { queue.jobs.first { $0.id == id }?.state == .completed }
        #expect(queue.jobs.first { $0.id == id }?.forceFromBeginning == true)
        #expect(queue.jobs.first { $0.id == id }?.message?.contains(L10n.tr("Transfer completed. Pause is unavailable on this server.")) == true)
    }

    @Test func verificationDoesNotProduceTransferSpeedOrInflateProgress() throws {
        var metrics = SFTPTransferMetrics()
        metrics.record(.init(bytesTransferred: 1048576, totalBytes: 4194304, phase: .transferring), at: 0)
        metrics.record(.init(bytesTransferred: 2097152, totalBytes: 4194304, phase: .transferring), at: 1)
        #expect(metrics.bytesPerSecond != nil)
        metrics.record(.init(bytesTransferred: 2097152, totalBytes: 4194304, phase: .verifying), at: 2)
        #expect(metrics.bytesPerSecond == nil && metrics.secondsRemaining == nil)
        var job = SFTPTransferJob(id: UUID(), session: factory.ready(alias: "verify"),
            operation: .upload(URL(fileURLWithPath: "/tmp/source"), try SFTPPath("/target")), accessURL: nil)
        job.state = .running; job.supportsPause = true
        job.progress = .init(bytesTransferred: 2097152, totalBytes: 4194304, phase: .verifying)
        #expect(job.statusDescription == L10n.tr("Verifying contents…"))
        job.progress = .init(bytesTransferred: 2097152, totalBytes: 4194304, phase: .verifying,
            verification: .init(stage: .source, bytesRead: 3145728, totalBytes: 4194304))
        #expect(job.statusDescription == L10n.tr("Checking source file"))
        #expect(SFTPBatchSummary([job]).transferredBytes == 2097152)
        job.progress = .init(bytesTransferred: 4194304, totalBytes: 4194304, phase: .committing)
        #expect(!job.canPause && !SFTPBatchSummary([job]).isFinishedSuccessfully)
    }
}

@MainActor
struct SFTPConflictResolutionTests {
    private let factory = SFTPTestSessionFactory()
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<10000 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }
    private func batch(_ queue: SFTPTransferQueue, _ session: SSHSession, paths: [String]) throws -> UUID {
        try queue.enqueueBatch(paths.map { .init(operation: .upload(URL(fileURLWithPath: "/tmp/fixture"), try SFTPPath($0))) },
            session: session, direction: .upload, sourceDirectories: ["/tmp"], destinationDirectory: "/")
    }
    @Test func laterKeepsWholeBatchWaitingWithoutSuppressingAnotherConnection() async throws {
        let service = ControlledFileService(), first = factory.ready(alias: "same"), second = factory.ready(alias: "same")
        await service.setConflict("/one"); await service.setConflict("/two"); await service.setConflict("/other")
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try batch(queue, first, paths: ["/one", "/two"])
        _ = try batch(queue, second, paths: ["/other"])
        try await waitFor { queue.conflictDecisions.waiting().count == 3 }
        let current = try #require(queue.conflictDecisions.next(in: [first.id]))
        #expect(queue.conflictDecisions.choose(.later, for: current, applyToBatch: false))
        #expect(queue.conflictDecisions.next(in: [first.id]) == nil)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .awaitingOverwrite })
        #expect(queue.conflictDecisions.next(in: [second.id]) != nil)
        queue.conflictDecisions.activate(in: [first.id])
        #expect(queue.conflictDecisions.next(in: [first.id]) != nil)
        queue.cancel(sessionID: first.id); queue.cancel(sessionID: second.id)
    }
    @Test func batchSkipIsScopedAndStaleDecisionsAreIgnored() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "conflicts")
        for name in ["/one", "/two", "/other"] { await service.setConflict(name) }
        let queue = SFTPTransferQueue(connect: { _ in service })
        let first = try batch(queue, session, paths: ["/one", "/two"])
        let other = try batch(queue, session, paths: ["/other"])
        try await waitFor { queue.conflictDecisions.waiting().count == 3 }
        let job = queue.jobs(in: first)[0]
        #expect(queue.conflictDecisions.choose(.skip, for: job, applyToBatch: true))
        #expect(queue.jobs(in: first).allSatisfy { $0.state == .skipped })
        #expect(queue.jobs(in: other)[0].state == .awaitingOverwrite)
        #expect(!queue.conflictDecisions.choose(.replace, for: job, applyToBatch: true))
        #expect(queue.batches.first { $0.id == first }?.policy == .skip)
        queue.cancelBatch(other)
    }
    @Test func replacementAppliesToChosenBatchAndCancelledPromptCannotWrite() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "replace")
        await service.automaticallyFinish()
        for name in ["/one", "/two", "/other"] { await service.setConflict(name) }
        let queue = SFTPTransferQueue(connect: { _ in service })
        let first = try batch(queue, session, paths: ["/one", "/two"])
        let second = try batch(queue, session, paths: ["/other"])
        try await waitFor { queue.conflictDecisions.waiting().count == 3 }
        let cancelled = queue.jobs(in: second)[0]
        queue.cancelBatch(second)
        #expect(!queue.conflictDecisions.choose(.replace, for: cancelled, applyToBatch: true))
        #expect(queue.conflictDecisions.choose(.replace, for: queue.jobs(in: first)[0], applyToBatch: true))
        try await waitFor { queue.jobs(in: first).allSatisfy { $0.state == .completed } }
        #expect(await service.policies["/one"] == .replace)
        #expect(await service.policies["/two"] == .replace)
        #expect(await !service.started.contains("/other"))
    }
    @Test func conflictMetadataDistinguishesFileAndDirectoryAndShowsSourceSize() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "metadata")
        await service.setConflict("/target")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.txt")
        try Data("source".utf8).write(to: source)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueue(.upload(source, SFTPPath("/target")), session: session)
        try await waitFor { queue.jobs.first?.state == .awaitingOverwrite }
        #expect(queue.jobs.first?.conflictDetails?.source?.size == 6)
        #expect(queue.jobs.first?.conflictDetails?.allowsReplacement == true)
        #expect(!SFTPConflictDetails(source: nil, target: .init(permissions: 0o040755)).allowsReplacement)
        #expect(!SFTPConflictDetails(source: nil, target: .init(permissions: 0o120777)).allowsReplacement)
        queue.cancel(id)
    }
    @Test func resumedPartialCannotInheritBatchReplacementConsent() async throws {
        let service = ControlledFileService(), session = factory.ready(alias: "resume-consent")
        await service.retainCheckpoints(); await service.automaticallyFinish()
        let queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        let id = try batch(queue, session, paths: ["/resumed"])
        try await waitFor { queue.jobs(in: id)[0].progress?.bytesTransferred == 1 }
        let file = queue.jobs(in: id)[0].id
        queue.pause(file); try await waitFor { queue.jobs(in: id)[0].state == .paused }
        await service.setConflict("/resumed")
        queue.resume(file, session: session)
        try await waitFor { queue.jobs(in: id)[0].state == .awaitingOverwrite }
        let job = queue.jobs(in: id)[0]
        #expect(!queue.conflictDecisions.canApplyToBatch(job))
        queue.setPolicy(.replace, batchID: id, session: session)
        #expect(queue.jobs(in: id)[0].state == .awaitingOverwrite)
        #expect(queue.conflictDecisions.choose(.skip, for: job, applyToBatch: true))
        try await waitFor { queue.jobs(in: id)[0].state == .skipped }
    }

    @Test func expiredSessionCannotApproveReplacementButCanSkip() async throws {
        let service = ControlledFileService()
        var session = try SSHSession.create(alias: "expired")
        session.state = .ready
        defer { session.removeDirectory() }
        await service.setConflict("/target")
        let queue = SFTPTransferQueue(connect: { _ in service })
        _ = try batch(queue, session, paths: ["/target"])
        try await waitFor { queue.conflictDecisions.waiting().count == 1 }
        let job = queue.jobs[0]
        try Data().write(to: URL(fileURLWithPath: session.terminalExitPath))
        #expect(!queue.conflictDecisions.choose(.replace, for: job, applyToBatch: false))
        #expect(queue.conflictDecisions.choose(.skip, for: job, applyToBatch: true))
        #expect(queue.jobs[0].state == .skipped)
        #expect(queue.batches[0].policy == .ask)
    }
}
