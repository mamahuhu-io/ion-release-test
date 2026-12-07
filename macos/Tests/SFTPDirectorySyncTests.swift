import Foundation
import Testing
@testable import Ghostty

@MainActor
struct SFTPDirectorySyncTests {
    private let sessionFactory = SFTPTestSessionFactory()
    private func session() -> SSHSession { sessionFactory.ready(alias: "sync-test") }
    private func temporary() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/ion-sync-" + UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    private func preview(_ root: URL, _ service: RecursiveFileService, direction: SFTPTransferBatch.Direction = .upload,
                         options: SFTPSyncOptions = .init(), limits: SFTPDirectoryScanner.Limits = .init()) async throws -> SFTPSyncPlan {
        try await SFTPDirectorySyncPlanner(limits: limits).build(localRoot: root, remoteRoot: SFTPPath("/"),
            direction: direction, options: options, session: session(), client: service)
    }
    private func finish(_ queue: SFTPTransferQueue, _ id: UUID) async throws {
        for _ in 0..<5000 {
            if !queue.jobs(in: id).contains(where: { $0.state.isActive }) { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }
    @Test func previewSummaryLocalizesSkippedAndConflictingItems() throws {
        let snapshot = SFTPSyncSnapshot(attributes: .init(), identity: nil)
        let items = [SFTPSyncItem(components: ["skip"], action: .skip, reason: "fixture", local: nil, remote: nil),
                     SFTPSyncItem(components: ["conflict"], action: .conflict, reason: "fixture", local: nil, remote: nil)]
        let plan = SFTPSyncPlan(session: session(), localRoot: URL(fileURLWithPath: "/tmp"),
            remoteRoot: try SFTPPath("/"), direction: .upload, options: .init(), items: items,
            localRootSnapshot: snapshot, remoteRootSnapshot: snapshot)
        let expected = L10n.tr("\(2) items") + " · 1 " + L10n.tr("skipped") + " · 1 " + L10n.tr("conflicts")
        #expect(plan.previewSummary == expected)
        #expect(plan.hasConflicts && plan.changeCount == 0 && plan.skippedItems.count == 1)
    }

    @Test func synchronizationWindowIdentityUsesSessionUUIDAndRawRoot() throws {
        let first = session(), second = session()
        let path = try SFTPPath("/中文 root")
        let key = SFTPSyncWindowContext(sessionID: first.id, remoteRoot: path.bytes)
        #expect(key == SFTPSyncWindowContext(sessionID: first.id, remoteRoot: path.bytes))
        #expect(key != SFTPSyncWindowContext(sessionID: second.id, remoteRoot: path.bytes))
        #expect(key != SFTPSyncWindowContext(sessionID: first.id, remoteRoot: try SFTPPath("/other").bytes))
    }

    @Test(arguments: [SFTPTransferBatch.Direction.upload, .download])
    func retainedTargetIsNotReportedAsMatching(_ direction: SFTPTransferBatch.Direction) async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        var remote: [String: Data] = [:]
        for index in 0..<21 {
            let name = "file-\(index)"
            try Data((index == 0 ? "local changed" : "same").utf8).write(to: root.appendingPathComponent(name))
            remote["/" + name] = Data((index == 0 ? "remote changed" : "same").utf8)
        }
        if direction == .upload { remote["/extra"] = Data("preserve".utf8) } else {
            try Data("preserve".utf8).write(to: root.appendingPathComponent("extra"))
        }
        await service.configure(files: remote)
        let plan = try await preview(root, service, direction: direction, options: .init(comparesContents: true))
        #expect(plan.previewSummary == (L10n.tr("\(22) items") + " · " + "1 " + L10n.tr("to update") + " · " + L10n.tr("\(20) unchanged") + " · " + L10n.tr("\(1) kept")))
        #expect(plan.unchangedCount == 20 && plan.keptCount == 1)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let batch = try queue.enqueueSynchronization(plan)
        try await finish(queue, batch)
        let jobs = queue.jobs(in: batch), summary = SFTPBatchSummary(jobs)
        #expect(summary.synchronizationText == (L10n.tr("\(22) items") + " · " + "1 " + L10n.tr("updated") + " · " + "20 " + L10n.tr("unchanged") + " · " + "1 " + L10n.tr("kept")))
        #expect(summary.isFinishedSuccessfully && summary.skipped == 0)
        #expect(SFTPBatchSummary.visibleJobs(jobs).count == 1)
        #expect(SFTPBatchSummary.visibleJobs(jobs, showUnchanged: true).count == 22)
        let kept = try #require(jobs.first { $0.isKept })
        #expect(kept.statusDescription == L10n.tr("Keep") && kept.message?.contains(L10n.tr("Target-only item retained; synchronization does not delete.")) == true)
        let next = try await preview(root, service, direction: direction, options: .init(comparesContents: true))
        #expect(next.changeCount == 0 && next.unchangedCount == 21 && next.keptCount == 1)
        #expect(next.noChangesDescription.contains(L10n.tr("\(1) kept")))
    }

    @Test func manyReportsUseRecordBudgetButOnlyChangesUseActiveBudget() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("source".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let seed = try await preview(root, service)
        let change = try #require(seed.items.first)
        let reports = (0..<SFTPTransferQueue.activeLimit).map { index in
            SFTPSyncItem(components: ["report-\(index)"], action: .keep, reason: "retained", local: nil, remote: change.local)
        }
        func plan(_ items: [SFTPSyncItem]) -> SFTPSyncPlan {
            .init(session: seed.session, localRoot: seed.localRoot, remoteRoot: seed.remoteRoot, direction: seed.direction,
                options: seed.options, items: items, localRootSnapshot: seed.localRootSnapshot, remoteRootSnapshot: seed.remoteRootSnapshot)
        }
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan([change] + reports))
        // The running change protects its entire report before this actor yields.
        #expect(queue.jobs.count == 10001 && queue.jobs.filter { $0.state.isActive }.count == 1)
        #expect(SFTPBatchSummary(queue.jobs).kept == 10000)
        #expect(throws: (any Error).self) { try queue.enqueueSynchronization(plan([change] + reports)) }
        #expect(queue.jobs.count == 10001 && queue.batches.count == 1)
        #expect(throws: (any Error).self) {
            try queue.enqueueSynchronization(plan(Array(repeating: change, count: SFTPTransferQueue.activeLimit)))
        }
        #expect(queue.jobs.count == 10001 && queue.batches.count == 1)
        queue.cancelBatch(id)
        try await finish(queue, id)
    }

    @Test func rejectedSynchronizationDoesNotPruneHistoryAndSuccessfulAdmissionReclaimsWholeBatch() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("source".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let seed = try await preview(root, service)
        let change = try #require(seed.items.first)
        func plan(_ items: [SFTPSyncItem]) -> SFTPSyncPlan {
            .init(session: seed.session, localRoot: seed.localRoot, remoteRoot: seed.remoteRoot, direction: seed.direction,
                options: seed.options, items: items, localRootSnapshot: seed.localRootSnapshot, remoteRootSnapshot: seed.remoteRootSnapshot)
        }
        let report = SFTPSyncItem(components: ["report"], action: .keep, reason: "retained", local: nil, remote: change.local)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let history = try queue.enqueueSynchronization(plan([change] + Array(repeating: report, count: 200)))
        try await finish(queue, history)
        let oldIDs = queue.jobs.map(\.id)
        #expect(throws: (any Error).self) {
            try queue.enqueueSynchronization(plan([change] + Array(repeating: report, count: SFTPTransferQueue.retainedLimit)))
        }
        #expect(queue.jobs.map(\.id) == oldIDs && queue.batches.map(\.id) == [history])
        let invalid = SFTPSyncItem(components: [".."], action: .add, reason: "invalid fixture", local: change.local, remote: nil)
        #expect(throws: (any Error).self) { try queue.enqueueSynchronization(plan([change, invalid])) }
        #expect(queue.jobs.map(\.id) == oldIDs && queue.batches.map(\.id) == [history])
        let next = try queue.enqueueSynchronization(plan([change]))
        #expect(queue.jobs.count == 1 && queue.batches.map(\.id) == [next])
        try await finish(queue, next)
    }

    @Test func synchronizationCapacitySeparatesExecutionAndRetainedLimits() throws {
        try SFTPTransferQueue.validateSynchronizationCapacity(executions: 1, records: 10001, active: 9999, retained: 0)
        try SFTPTransferQueue.validateSynchronizationCapacity(executions: 10000, records: 20000, active: 0, retained: 0)
        #expect(throws: (any Error).self) {
            try SFTPTransferQueue.validateSynchronizationCapacity(executions: 2, records: 2, active: 9999, retained: 0)
        }
        #expect(throws: (any Error).self) {
            try SFTPTransferQueue.validateSynchronizationCapacity(executions: 1, records: 10001, active: 0, retained: 10000)
        }
    }

    @Test func executionFailureIsVisibleAlongsidePreviewAndClearedOnInvalidation() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        await service.configure(files: ["/remove": Data("keep until confirmed".utf8)])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let model = SFTPDirectorySyncModel(session: session(), remoteRoot: try SFTPPath("/"), queue: queue)
        model.localRoot = root; model.deletesTargetOnly = true
        model.preview()
        for _ in 0..<5000 {
            if !model.isScanning { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(model.plan?.deletionCount == 1)
        #expect(!model.execute()) // Missing separate confirmation must not enqueue a deletion.
        #expect(model.executionError?.contains(L10n.tr("Mirror deletions require a separate confirmation.")) == true)
        #expect(model.plan != nil && queue.jobs.isEmpty && queue.batches.isEmpty)
        #expect(await service.files["/remove"] != nil)
        model.invalidate()
        #expect(model.executionError == nil && model.plan == nil)
    }

    @Test func capacityFailureKeepsPreviewAndCanRetryAfterQueueClears() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("new".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService(), ssh = session()
        let queue = SFTPTransferQueue(connect: { _ in service })
        let model = SFTPDirectorySyncModel(session: ssh, remoteRoot: try SFTPPath("/"), queue: queue)
        model.localRoot = root; model.preview()
        for _ in 0..<5000 {
            if !model.isScanning { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let previewID = try #require(model.plan?.id)
        let requests = try (0..<SFTPTransferQueue.activeLimit).map { index in
            SFTPTransferRequest(operation: .upload(root.appendingPathComponent("file"), try SFTPPath("/busy-\(index)")))
        }
        let busy = try queue.enqueueBatch(requests, session: ssh, direction: .upload, sourceDirectories: [root.path], destinationDirectory: "/")
        #expect(!model.execute())
        #expect(model.executionError?.contains(L10n.tr("Not enough active queue capacity for synchronization changes. Nothing was accepted. Wait for active tasks to finish, then try again.")) == true && model.plan?.id == previewID)
        #expect(queue.jobs.count == requests.count && queue.batches.count == 1)
        queue.cancelBatch(busy)
        try await finish(queue, busy)
        queue.clearFinished()
        #expect(model.execute())
        #expect(model.executionError == nil && model.plan == nil)
        let accepted = try #require(queue.batches.first?.id)
        try await finish(queue, accepted)
        #expect(await service.files["/file"] == Data("new".utf8))
    }

    @Test(arguments: [SFTPTransferBatch.Direction.upload, .download])
    func queuedSynchronizationUpdateCanResumeWithValidatedReplacement(_ direction: SFTPTransferBatch.Direction) async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let localFile = root.appendingPathComponent("file")
        try Data("local".utf8).write(to: localFile)
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("remote".utf8)])
        await service.enforceOverwritePolicy()
        let plan = try await preview(root, service, direction: direction)
        let queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        _ = try queue.enqueue(.createDirectory(SFTPPath("/blocker")), session: plan.session)
        let batch = try queue.enqueueSynchronization(plan)
        let file = try #require(queue.jobs(in: batch).first { $0.synchronizationAction == .update })
        queue.pause(file.id)
        #expect(queue.jobs(in: batch).first?.state == .paused)
        queue.resume(file.id, session: plan.session)
        try await finish(queue, batch)
        #expect(queue.jobs(in: batch).first?.state == .completed)
        let expected = Data((direction == .upload ? "local" : "remote").utf8)
        #expect(try Data(contentsOf: localFile) == expected)
        #expect(await service.files["/file"] == expected)
    }

    @Test(arguments: [SFTPTransferBatch.Direction.upload, .download], [false, true])
    func failedSynchronizationUpdateRetriesOnlyAfterRevalidation(_ direction: SFTPTransferBatch.Direction, batchRetry: Bool) async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("local".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("remote".utf8)])
        await service.enforceOverwritePolicy(); await service.failNextTransfer()
        let plan = try await preview(root, service, direction: direction)
        let queue = SFTPTransferQueue(connect: { _ in service }), batch = try queue.enqueueSynchronization(plan)
        try await finish(queue, batch)
        let file = try #require(queue.jobs(in: batch).first)
        #expect(file.state == .failed)
        if batchRetry { queue.retryBatch(batch, session: plan.session) } else { queue.retry(file.id, session: plan.session) }
        try await finish(queue, batch)
        #expect(queue.jobs(in: batch).first?.state == .completed)
        let expected = Data((direction == .upload ? "local" : "remote").utf8)
        #expect(try Data(contentsOf: root.appendingPathComponent("file")) == expected)
        #expect(await service.files["/file"] == expected)
    }

    @Test(arguments: [SFTPTransferBatch.Direction.upload, .download])
    func pausedSynchronizationRejectsChangedTargetBeforeReplacement(_ direction: SFTPTransferBatch.Direction) async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let localFile = root.appendingPathComponent("file"), changed = Data("target changed while paused".utf8)
        try Data("local".utf8).write(to: localFile)
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("remote".utf8)])
        await service.enforceOverwritePolicy()
        let plan = try await preview(root, service, direction: direction)
        let queue = SFTPTransferQueue(concurrency: 1, connect: { _ in service })
        _ = try queue.enqueue(.createDirectory(SFTPPath("/blocker")), session: plan.session)
        let batch = try queue.enqueueSynchronization(plan), file = try #require(queue.jobs(in: batch).first)
        queue.pause(file.id)
        if direction == .upload { await service.configure(files: ["/file": changed]) } else { try changed.write(to: localFile) }
        queue.resume(file.id, session: plan.session)
        try await finish(queue, batch)
        #expect(queue.jobs(in: batch).first?.state == .failed)
        #expect(await service.writes.isEmpty)
        if direction == .upload { #expect(await service.files["/file"] == changed) } else { #expect(try Data(contentsOf: localFile) == changed) }
    }

    @Test func singleLineExclusionsPreserveSpacesQuotedSeparatorsAndLegacyLines() throws {
        #expect(try SFTPSyncOptions.parseExclusions(" cache ; build/output ; 中文 空格 ") == ["cache", "build/output", "中文 空格"])
        #expect(try SFTPSyncOptions.parseExclusions("cache\nbuild/output\r\n\n") == ["cache", "build/output"])
        #expect(try SFTPSyncOptions.parseExclusions("\"cache;old\"; \"a\"\"b\";comma,path") == ["cache;old", "a\"b", "comma,path"])
        #expect(throws: (any Error).self) { try SFTPSyncOptions.parseExclusions("\"unterminated") }
        #expect(throws: (any Error).self) { try SFTPSyncOptions.parseExclusions("\"cache\"other") }
        #expect(throws: (any Error).self) { try SFTPSyncOptions.parseExclusions("\"\"") }
    }

    @Test func singleLineExclusionsProtectTargetOnlySubtreesDuringMirrorPreview() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        await service.configure(directories: ["/cache;old", "/中文 空格"], files: ["/cache;old/keep": Data(), "/中文 空格/keep": Data(), "/remove": Data()])
        let exclusions = try SFTPSyncOptions.parseExclusions("\"cache;old\";中文 空格")
        let plan = try await preview(root, service, options: .init(exclusions: exclusions, deletesTargetOnly: true))
        #expect(plan.items.filter { $0.action == .delete }.map(\.relativePath) == ["remove"])
        #expect(plan.items.contains { $0.relativePath == "cache;old" && $0.action == .skip })
    }

    @Test func staleSynchronizationPlanCannotRunAfterTerminalExit() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("pending".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let plan = try await preview(root, service)
        #expect(plan.changeCount == 1)
        try Data().write(to: URL(fileURLWithPath: plan.session.terminalExitPath))
        let queue = SFTPTransferQueue(connect: { _ in service })
        #expect(throws: SSHSessionError.self) { try queue.enqueueSynchronization(plan) }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        #expect(await service.files.isEmpty)
    }

    @Test func uploadPlanPreservesTargetOnlyAndCreatesEmptyAndNestedDirectories() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("中文 空/empty"), withIntermediateDirectories: true)
        try Data("new".utf8).write(to: root.appendingPathComponent("中文 空/file"))
        let service = RecursiveFileService()
        await service.configure(files: ["/keep": Data("target".utf8)])
        let plan = try await preview(root, service)
        #expect(!plan.hasConflicts && plan.changeCount == 3)
        #expect(plan.items.first { $0.relativePath == "keep" }?.action == .keep)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).count == plan.items.count)
        #expect(queue.jobs(in: id).filter { $0.state == .completed }.count == 3)
        #expect(await service.files["/keep"] == Data("target".utf8))
        #expect(await service.files["/中文 空/file"] == Data("new".utf8))
        #expect(await service.directories.contains("/中文 空/empty"))
    }
    @Test func downloadPlanCopiesContentsIntoRootAndKeepsLocalOnly() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("keep".utf8).write(to: root.appendingPathComponent("local-only"))
        let service = RecursiveFileService()
        await service.configure(directories: ["/dir", "/dir/empty"], files: ["/dir/file": Data("remote".utf8)])
        let plan = try await preview(root, service, direction: .download)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).filter { $0.state == .failed }.isEmpty)
        #expect(try Data(contentsOf: root.appendingPathComponent("dir/file")) == Data("remote".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("local-only")) == Data("keep".utf8))
    }
    @Test func hiddenExclusionsAndLinksAreVisibleAndNeverTraversed() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        for name in [".hidden", "excluded", "visible"] { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("loop").path, withDestinationPath: root.path)
        let service = RecursiveFileService()
        let plan = try await preview(root, service, options: .init(exclusions: ["excluded"]))
        #expect(plan.changeCount == 1)
        #expect(plan.items.filter { $0.action == .skip }.count == 3)
        let hidden = try await preview(root, service, options: .init(includesHidden: true))
        #expect(hidden.items.first { $0.relativePath == ".hidden" }?.action == .add)
    }
    @Test func exactComparisonFindsEqualContentsDespiteDifferentMetadata() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("same".utf8).write(to: root.appendingPathComponent("same"))
        try Data("aaaa".utf8).write(to: root.appendingPathComponent("diff"))
        let service = RecursiveFileService()
        await service.configure(files: ["/same": Data("same".utf8), "/diff": Data("bbbb".utf8)])
        let plan = try await preview(root, service, options: .init(comparesContents: true))
        #expect(plan.items.first { $0.relativePath == "same" }?.action == .keep)
        #expect(plan.items.first { $0.relativePath == "diff" }?.action == .update)
        #expect(plan.items.allSatisfy { $0.local?.digest != nil && $0.remote?.digest != nil })
    }
    @Test func modifiedSourceAndTargetAfterPreviewCannotBeOverwritten() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("source".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let plan = try await preview(root, service)
        await service.configure(files: ["/file": Data("appeared".utf8)])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).first?.state == .failed)
        #expect(await service.files["/file"] == Data("appeared".utf8))
        let next = try await preview(root, service)
        try Data("changed source".utf8).write(to: root.appendingPathComponent("file"))
        let nextID = try queue.enqueueSynchronization(next)
        try await finish(queue, nextID)
        #expect(queue.jobs(in: nextID).first?.state == .failed)
        #expect(await service.writes.isEmpty)
    }
    @Test func exactGuardDetectsSameSizeSameTimeContentChange() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file")
        try Data("aaaa".utf8).write(to: file)
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("bbbb".utf8)])
        let plan = try await preview(root, service, options: .init(comparesContents: true))
        await service.configure(files: ["/file": Data("cccc".utf8)])
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).first?.state == .failed)
        #expect(await service.writes.isEmpty)
    }
    @Test func typeAndCrossSideCaseConflictsBlockWholeAdmission() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("Foo"))
        try Data().write(to: root.appendingPathComponent("dir"))
        let service = RecursiveFileService()
        await service.configure(directories: ["/dir"], files: ["/foo": Data()])
        let plan = try await preview(root, service)
        #expect(plan.hasConflicts)
        #expect(plan.items.filter { $0.action == .conflict }.count >= 2)
        let queue = SFTPTransferQueue(connect: { _ in service })
        #expect(throws: (any Error).self) { try queue.enqueueSynchronization(plan) }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
    }
    @Test func unreadableDirectoryNeverProducesExecutablePartialPlan() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("good"))
        let service = RecursiveFileService()
        await service.configure(directories: ["/denied"], deny: ["/denied"])
        let plan = try await preview(root, service)
        #expect(plan.hasConflicts)
        #expect(plan.items.contains { $0.reason.contains(L10n.tr("Cannot scan: ")) })
    }
    @Test func limitsInvalidExclusionsAndCancellationAreExplicitFailures() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        for name in ["a", "b", "c"] { try Data().write(to: root.appendingPathComponent(name)) }
        let service = RecursiveFileService()
        await #expect(throws: (any Error).self) { try await preview(root, service, limits: .init(items: 1)) }
        await #expect(throws: (any Error).self) { try await preview(root, service, options: .init(exclusions: ["../escape"])) }
        let task = Task { try await preview(root, service) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
    }
    @Test func cancellationDoesNotRunQueuedChangesAndPlanRootsStayFixed() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("data".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let plan = try await preview(root, service)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan)
        queue.cancelBatch(id)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .cancelled })
        #expect(plan.remoteRoot == (try SFTPPath("/")))
        #expect(plan.session.alias == "sync-test")
        #expect(await service.writes.isEmpty)
    }
    @Test func mirrorRequiresSeparateConfirmationAndDeletesDeepestFirst() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let service = RecursiveFileService()
        await service.configure(directories: ["/extra", "/extra/deep"], files: ["/extra/deep/file": Data()])
        let plan = try await preview(root, service, options: .init(deletesTargetOnly: true))
        #expect(plan.deletionCount == 3 && !plan.hasConflicts)
        let queue = SFTPTransferQueue(connect: { _ in service })
        #expect(throws: (any Error).self) { try queue.enqueueSynchronization(plan) }
        #expect(queue.jobs.isEmpty)
        let id = try queue.enqueueSynchronization(plan, deletionConfirmed: true)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .completed })
        #expect(await service.directories == ["/"])
        #expect(await service.files.isEmpty)
    }
    @Test func downloadMirrorProtectsExcludedDescendantsAndDeletesOtherExtras() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("extra/deep"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("extra/deep/file"))
        try Data().write(to: root.appendingPathComponent("extra/.protected"))
        let service = RecursiveFileService()
        let plan = try await preview(root, service, direction: .download, options: .init(deletesTargetOnly: true))
        #expect(plan.deletionCount == 2 && !plan.hasConflicts)
        #expect(plan.items.first { $0.relativePath == "extra" }?.action == .keep)
        #expect(plan.items.first { $0.relativePath == "extra" }?.reportKind == .kept)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan, deletionConfirmed: true)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).filter { $0.state == .failed }.isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("extra/.protected").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("extra/deep").path))
    }

    @Test func synchronizationCapacityRejectsTheWholePlan() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        let plan = try await preview(root, service)
        let oversized = SFTPSyncPlan(session: plan.session, localRoot: root, remoteRoot: plan.remoteRoot, direction: .upload,
            options: plan.options, items: Array(repeating: plan.items[0], count: SFTPTransferQueue.activeLimit + 1),
            localRootSnapshot: plan.localRootSnapshot, remoteRootSnapshot: plan.remoteRootSnapshot)
        let queue = SFTPTransferQueue(connect: { _ in service })
        #expect(throws: (any Error).self) { try queue.enqueueSynchronization(oversized) }
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
    }
    @Test func metadataComparisonDoesNotClaimContentEquality() async throws {
        let attributes = SFTPAttributes(size: 4, permissions: 0o100600, times: .init(access: 1, modification: 10))
        let first = SFTPSyncSnapshot(attributes: attributes, identity: nil)
        let second = SFTPSyncSnapshot(attributes: attributes, identity: nil)
        #expect(first.matches(second))
        var hashed = first
        hashed.digest = Data([1])
        var different = second
        different.digest = Data([2])
        #expect(!hashed.matches(different))
    }

    @Test func crossSideUnicodeNormalizationConflictIsNotSilentlyMerged() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("café"))
        let localName = try SFTPLocalPath(root: root, components: []).openDirectory().names(limit: 10)[0]
        let composed = localName.precomposedStringWithCanonicalMapping
        let decomposed = localName.decomposedStringWithCanonicalMapping
        let other = Data(localName.utf8) == Data(composed.utf8) ? decomposed : composed
        let service = RecursiveFileService()
        await service.configure(files: ["/" + other: Data()])
        let plan = try await preview(root, service)
        #expect(plan.hasConflicts)
    }

    @Test func mirrorDoesNotDeleteExtrasWhenACopyFailsRevalidation() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("source".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        await service.configure(files: ["/extra": Data("keep".utf8)])
        let plan = try await preview(root, service, options: .init(deletesTargetOnly: true))
        try Data("source changed".utf8).write(to: root.appendingPathComponent("file"))
        let queue = SFTPTransferQueue(connect: { _ in service })
        let id = try queue.enqueueSynchronization(plan, deletionConfirmed: true)
        try await finish(queue, id)
        #expect(queue.jobs(in: id).allSatisfy { $0.state == .failed })
        #expect(await service.files["/extra"] == Data("keep".utf8))
    }

    @Test func disappearingFileAfterHashBecomesConflictInsteadOfCrashing() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("same".utf8).write(to: root.appendingPathComponent("file"))
        let service = RecursiveFileService()
        await service.configure(files: ["/file": Data("same".utf8)])
        await service.disappear("/file", afterAttributeReads: 5)
        let plan = try await preview(root, service, options: .init(comparesContents: true))
        #expect(plan.hasConflicts)
        #expect(plan.items.contains { $0.action == .conflict && $0.reason.contains(L10n.tr("Content comparison failed: ")) })
    }

    @Test func twentyTwoFilesWithOneUpdateOnlyCountChangedBytesInBothDirections() async throws {
        for direction in [SFTPTransferBatch.Direction.upload, .download] {
            let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let service = RecursiveFileService()
            var remote: [String: Data] = [:]
            for index in 0..<22 {
                let name = "file-\(index)"
                let localBytes = Data((index == 0 ? "local changed contents" : "same contents").utf8)
                try localBytes.write(to: root.appendingPathComponent(name))
                remote["/" + name] = Data((index == 0 ? "remote changed" : "same contents").utf8)
            }
            await service.configure(files: remote)
            let plan = try await preview(root, service, direction: direction, options: .init(comparesContents: true))
            #expect(plan.items.count == 22 && plan.changeCount == 1)
            #expect(plan.items.filter { $0.action == .keep }.count == 21)
            let expected = UInt64((direction == .upload ? "local changed contents" : "remote changed").utf8.count)
            let queue = SFTPTransferQueue(connect: { _ in service })
            let id = try queue.enqueueSynchronization(plan)
            #expect(queue.batches.first { $0.id == id }?.comparison == .contents)
            #expect(queue.jobs(in: id).allSatisfy { $0.compactName == $0.operation.remotePath.displayName.dropFirst().description })
            let pending = SFTPBatchSummary(queue.jobs(in: id))
            #expect(pending.totalBytes == expected)
            #expect(!pending.isFinishedSuccessfully)
            try await finish(queue, id)
            let summary = SFTPBatchSummary(queue.jobs(in: id))
            #expect(summary.totalBytes == expected && summary.transferredBytes == expected)
            #expect(summary.completed == 1 && summary.unchanged == 21 && summary.skipped == 0 && summary.active == 0)
            #expect(summary.isFinishedSuccessfully)
            #expect(summary.synchronizationText == (L10n.tr("\(22) items") + " · " + "1 " + L10n.tr("updated") + " · " + "21 " + L10n.tr("unchanged")))
            let jobs = queue.jobs(in: id)
            #expect(SFTPBatchSummary.visibleJobs(jobs).count == 1)
            #expect(SFTPBatchSummary.visibleJobs(jobs, showUnchanged: true).count == 22)
            #expect(jobs.filter(\.isUnchanged).allSatisfy { $0.statusDescription == L10n.tr("Unchanged") && $0.displayTitle == L10n.tr("Unchanged") && $0.progress == nil })
        }
    }

    @Test func hiddenFinderMetadataDoesNotInflateFilesCountInEitherDirection() async throws {
        for direction in [SFTPTransferBatch.Direction.upload, .download] {
            let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
            let service = RecursiveFileService()
            var remote: [String: Data] = [:]
            for index in 0..<21 {
                let name = "file-\(index)"
                try Data((index == 0 ? "local edit" : "same").utf8).write(to: root.appendingPathComponent(name))
                remote["/" + name] = Data((index == 0 ? "remote edit" : "same").utf8)
            }
            try Data("Finder metadata".utf8).write(to: root.appendingPathComponent(".DS_Store"))
            await service.configure(files: remote)
            let plan = try await preview(root, service, direction: direction, options: .init(comparesContents: true))
            let queue = SFTPTransferQueue(connect: { _ in service })
            let id = try queue.enqueueSynchronization(plan)
            try await finish(queue, id)
            let jobs = queue.jobs(in: id), summary = SFTPBatchSummary(jobs)
            #expect(summary.synchronizationText == (L10n.tr("\(22) items") + " · " + "1 " + L10n.tr("updated") + " · " + "20 " + L10n.tr("unchanged") + " · " + "1 " + L10n.tr("skipped")))
            let visible = SFTPBatchSummary.visibleJobs(jobs)
            #expect(SFTPBatchSummary.fileJobs(visible).count == 1)
            #expect(visible.filter(\.isSkippedSynchronizationReport).count == 1)
            #expect(SFTPBatchSummary.fileJobs(visible).first?.operation.remotePath.displayName == "/file-0")
            #expect(visible.first { $0.isSkippedSynchronizationReport }?.operation.remotePath.displayName == "/.DS_Store")
            #expect(SFTPBatchSummary.fileJobs(SFTPBatchSummary.visibleJobs(jobs, showUnchanged: true)).count == 21)
            #expect(summary.isFinishedSuccessfully && summary.totalBytes == summary.transferredBytes)
        }
    }

    @Test func batchComparisonAndNestedRelativeNamesStayBoundToThePlan() async throws {
        for exact in [false, true] {
            let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root.appendingPathComponent("components"), withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("other"), withIntermediateDirectories: false)
            for name in ["components/common.css", "other/common.css"] {
                try Data("css".utf8).write(to: root.appendingPathComponent(name))
            }
            let service = RecursiveFileService()
            let plan = try await preview(root, service, options: .init(comparesContents: exact))
            let queue = SFTPTransferQueue(connect: { _ in service })
            let id = try queue.enqueueSynchronization(plan)
            #expect(queue.batches.first { $0.id == id }?.comparison == (exact ? .contents : .metadata))
            #expect(Set(queue.jobs(in: id).filter { $0.compactName.hasSuffix("common.css") }.map(\.compactName)) ==
                    ["components/common.css", "other/common.css"])
            try await finish(queue, id)
            #expect(queue.jobs(in: id).allSatisfy { $0.state == .completed })
            #expect(queue.batches.first { $0.id == id }?.comparison == (exact ? .contents : .metadata))
        }
    }

    @Test func previewFilterDefaultsToDifferencesAndKeepsConflictsVisible() {
        let actions: [SFTPSyncItem.Action] = [.add, .update, .delete, .keep, .skip, .conflict]
        let items = actions.map { SFTPSyncItem(components: [$0.rawValue], action: $0, reason: "test", local: nil, remote: nil) }
        var filter = SFTPSyncPreviewFilter()
        #expect(filter.differencesOnly && !filter.deletionsOnly)
        #expect(filter.visibleItems(items).map(\.action) == [.add, .update, .delete, .conflict])
        filter.differencesOnly = false
        #expect(filter.visibleItems(items).map(\.action) == [.add, .update, .delete, .keep, .conflict])
        filter.deletionsOnly = true
        #expect(filter.visibleItems(items).map(\.action) == [.delete, .conflict])
        filter.differencesOnly = true
        #expect(filter.visibleItems(items).map(\.action) == [.delete, .conflict])
        #expect(items.count == 6 && items.filter(\.transfers).count == 3)
    }
    @Test func previewFilterLeavesFullPlanSummaryAndExecutionUnchanged() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try Data("new source".utf8).write(to: root.appendingPathComponent("changed"))
        try Data("same".utf8).write(to: root.appendingPathComponent("same"))
        try Data().write(to: root.appendingPathComponent(".DS_Store"))
        let service = RecursiveFileService()
        await service.configure(files: ["/changed": Data("old".utf8), "/same": Data("same".utf8)])
        let plan = try await preview(root, service, options: .init(comparesContents: true))
        let id = plan.id, summary = plan.previewSummary
        #expect(summary == (L10n.tr("\(3) items") + " · " + "1 " + L10n.tr("to update") + " · " + L10n.tr("\(1) unchanged") + " · " + "1 " + L10n.tr("skipped")))
        var filter = SFTPSyncPreviewFilter()
        #expect(filter.visibleItems(plan.items).count == 1 && plan.skippedItems.count == 1)
        filter.differencesOnly = false
        #expect(filter.visibleItems(plan.items).count == 2)
        filter.deletionsOnly = true
        #expect(filter.visibleItems(plan.items).isEmpty)
        filter.searchQuery = "no matching path"
        #expect(filter.hiddenChangeCount(plan.items) == 1)
        #expect(plan.id == id && plan.previewSummary == summary && plan.changeCount == 1)
        let queue = SFTPTransferQueue(connect: { _ in service })
        let batch = try queue.enqueueSynchronization(plan)
        try await finish(queue, batch)
        #expect(queue.jobs(in: batch).count == 3)
        #expect(queue.jobs(in: batch).filter { $0.state == .completed }.count == 1)
        #expect(await service.files["/changed"] == Data("new source".utf8))
        let unchanged = try await preview(root, service, options: .init(comparesContents: true))
        #expect(unchanged.changeCount == 0 && !unchanged.hasConflicts && unchanged.unchangedCount == 2)
        #expect(SFTPSyncPreviewFilter().visibleItems(unchanged.items).isEmpty)
        #expect(unchanged.skippedItems.count == 1)
    }

    @Test func pathSearchCombinesWithStatusFiltersAndReportsHiddenActions() {
        let items = [
            SFTPSyncItem(components: ["components", "Style 中文.css"], action: .update, reason: "changed", local: nil, remote: nil),
            SFTPSyncItem(components: ["components", "same.css"], action: .keep, reason: "same", local: nil, remote: nil),
            SFTPSyncItem(components: ["other", "old.css"], action: .delete, reason: "target only", local: nil, remote: nil),
            SFTPSyncItem(components: ["other", "conflict"], action: .conflict, reason: "conflict", local: nil, remote: nil),
            SFTPSyncItem(components: ["components", "skip.css"], action: .skip, reason: "excluded", local: nil, remote: nil)
        ]
        var filter = SFTPSyncPreviewFilter()
        filter.searchQuery = "COMPONENTS/"
        #expect(filter.visibleItems(items).map(\.action) == [.update])
        #expect(filter.eligibleItems(items).count == 3)
        #expect(filter.visibleSkippedItems(items).count == 1)
        #expect(filter.hiddenChangeCount(items) == 1 && filter.hiddenConflictCount(items) == 1)
        filter.differencesOnly = false
        #expect(filter.visibleItems(items).map(\.action) == [.update, .keep])
        filter.deletionsOnly = true
        #expect(filter.visibleItems(items).isEmpty && filter.visibleSkippedItems(items).isEmpty)
        #expect(filter.hiddenChangeCount(items) == 2)
        filter.searchQuery = ""
        #expect(filter.visibleItems(items).map(\.action) == [.delete, .conflict])
        #expect(filter.hiddenConflictCount(items) == 0)
        filter.deletionsOnly = false
        filter.searchQuery = "style 中文"
        #expect(filter.visibleItems(items).first?.id == items.first?.id)
        filter.searchQuery = "not found"
        #expect(filter.visibleItems(items).isEmpty && filter.visibleSkippedItems(items).isEmpty)
        #expect(items.filter(\.transfers).count == 2)
    }

}
