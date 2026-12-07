import Foundation
import Testing
@testable import Ghostty

private actor RefreshDirectoryService: SFTPBrowserService {
    private var pending: [String: CheckedContinuation<[SFTPEntry], Error>] = [:]
    private(set) var requests: [String] = []
    var automatic = false
    func useAutomaticReplies() { automatic = true }
    func realPath(_ path: SFTPPath) async throws -> SFTPPath { try path.displayName == "." ? SFTPPath("/home") : path }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] {
        requests.append(path.displayName)
        if automatic { return [] }
        return try await withCheckedThrowingContinuation { pending[path.displayName] = $0 }
    }
    func complete(_ path: String, entries: [SFTPEntry] = []) { pending.removeValue(forKey: path)?.resume(returning: entries) }
    func fail(_ path: String) { pending.removeValue(forKey: path)?.resume(throwing: SFTPError.server(code: 3, message: "denied")) }
    func close() async {}
}

private actor RefreshMutationService: SFTPFileService {
    private var pending: [String: CheckedContinuation<Void, Error>] = [:]
    private(set) var started: [String] = []
    var held = false
    func holdUploads() { held = true }
    func finish(_ path: String) { pending.removeValue(forKey: path)?.resume() }
    func realPath(_ path: SFTPPath) async throws -> SFTPPath { path }
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] { [] }
    func close() async {}
    func attributes(_ path: SFTPPath, followSymbolicLinks: Bool) async throws -> SFTPAttributes {
        throw SFTPError.server(code: 2, message: "missing")
    }
    func upload(local: URL, to destination: SFTPPath, overwrite: SFTPOverwritePolicy,
                progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {
        started.append(destination.displayName)
        if held { try await withCheckedThrowingContinuation { pending[destination.displayName] = $0 } }
        try Task.checkCancellation()
    }
    func download(_ source: SFTPPath, to destination: URL, overwrite: SFTPOverwritePolicy,
                  progress: @escaping @Sendable (SFTPTransferProgress) -> Void) async throws {}
    func createDirectory(_ path: SFTPPath, permissions: UInt32) async throws {}
    func rename(_ source: SFTPPath, to destination: SFTPPath, overwrite: SFTPOverwritePolicy) async throws {}
    func removeFile(_ path: SFTPPath) async throws {}
    func removeEmptyDirectory(_ path: SFTPPath) async throws {}
}

@MainActor
struct SFTPDirectoryRefreshTests {
    private let refreshInterval: TimeInterval = 0.15
    private let sessionFactory = SFTPTestSessionFactory()
    private func session() -> SSHSession { sessionFactory.ready(alias: "refresh-host") }
    private func entry(_ name: String) -> SFTPEntry { .init(filename: Data(name.utf8), attributes: .init(permissions: 0o100600)) }
    private func wait(_ predicate: () async -> Bool) async throws {
        for _ in 0..<10000 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw SFTPError.timeout
    }
    private func ready(_ service: RefreshDirectoryService, queue: SFTPTransferQueue? = nil,
                       ssh: SSHSession? = nil) async throws -> SFTPBrowserModel {
        let model = SFTPBrowserModel(session: ssh ?? session(), queue: queue,
                                     refreshTiming: .init(interval: refreshInterval, coalescing: 0.02, indicator: 0.06), connect: { _ in service })
        model.resumeBrowsing()
        try await wait { await service.requests.count == 1 }
        await service.complete("/home", entries: [entry("keep")])
        try await wait { !model.isLoading }
        return model
    }
    private func job(_ operation: SFTPTransferJob.Operation, ssh: SSHSession, group: UUID? = nil) -> SFTPTransferJob {
        SFTPTransferJob(id: UUID(), session: ssh, operation: operation, accessURL: nil, batchID: group)
    }

    @Test func policyFiltersDownloadsAndReportsAndKeepsBothRenameDirectories() throws {
        let local = URL(fileURLWithPath: "/tmp/download")
        #expect(SFTPTransferJob.Operation.download(try SFTPPath("/home/file"), local).affectedRemoteDirectories.isEmpty)
        #expect(SFTPTransferJob.Operation.scanReport(try SFTPPath("/home/file"), nil).affectedRemoteDirectories.isEmpty)
        let rename = SFTPTransferJob.Operation.rename(try SFTPPath("/source/file"), try SFTPPath("/target/file"))
        #expect(Set(rename.affectedRemoteDirectories) == Set([try SFTPPath("/source"), try SFTPPath("/target")]))
        let raw = try SFTPPath(bytes: Data([47, 255, 47, 97]))
        #expect(raw.parentDirectory?.bytes == Data([47, 255]))
    }

    @Test func policyWaitsForWholeBatchAndScanThenEmitsFinalDirectoryUpdate() throws {
        let ssh = session(), group = UUID()
        var first = job(.createDirectory(try SFTPPath("/home/tree")), ssh: ssh, group: group)
        var child = job(.upload(URL(fileURLWithPath: "/tmp/f"), try SFTPPath("/home/tree/f")), ssh: ssh, group: group)
        var batch = SFTPTransferBatch(id: group, sessionID: ssh.id, host: ssh.alias, direction: .upload,
                                      sourceDirectories: ["/tmp"], destinationDirectory: "/home", jobIDs: [first.id, child.id],
                                      scanState: .scanning, createdAt: Date())
        var policy = SFTPDirectoryRefreshPolicy()
        #expect(policy.observe(jobs: [first, child], batches: [batch], sessionID: ssh.id).directories.isEmpty)
        first.state = .completed
        let initial = policy.observe(jobs: [first, child], batches: [batch], sessionID: ssh.id)
        #expect(initial.directories.contains(try SFTPPath("/home")))
        #expect(initial.settledDirectories.isEmpty)
        child.state = .completed
        #expect(policy.observe(jobs: [first, child], batches: [batch], sessionID: ssh.id).settledDirectories.isEmpty)
        batch.scanState = .complete
        let final = policy.observe(jobs: [first, child], batches: [batch], sessionID: ssh.id)
        #expect(final.settledDirectories == Set([try SFTPPath("/home"), try SFTPPath("/home/tree")]))
        #expect(policy.observe(jobs: [first, child], batches: [batch], sessionID: ssh.id).settledDirectories.isEmpty)
    }

    @Test func policyHandlesFailureCancellationUncertaintyRetriesAndSessionIsolation() throws {
        let ssh = session(), other = session()
        var item = job(.delete(try SFTPPath("/home/file"), directory: false), ssh: ssh)
        var foreign = job(.createDirectory(try SFTPPath("/home/other")), ssh: other)
        var policy = SFTPDirectoryRefreshPolicy()
        _ = policy.observe(jobs: [item, foreign], batches: [], sessionID: ssh.id)
        foreign.state = .completed
        #expect(policy.observe(jobs: [item, foreign], batches: [], sessionID: ssh.id).directories.isEmpty)
        for state in [SFTPTransferJob.State.failed, .cancelled, .uncertain] {
            item.attempt = UUID(); item.state = .running
            _ = policy.observe(jobs: [item], batches: [], sessionID: ssh.id)
            item.state = state
            #expect(policy.observe(jobs: [item], batches: [], sessionID: ssh.id).settledDirectories.contains(try SFTPPath("/home")))
        }
        item.state = .verified
        #expect(policy.observe(jobs: [item], batches: [], sessionID: ssh.id).directories.isEmpty)
    }

    @Test func backgroundRefreshKeepsListAndSelectionAndOnlyShowsDelayedIndicator() async throws {
        let service = RefreshDirectoryService(), model = try await ready(service)
        model.selection = Data("keep".utf8)
        model.refresh()
        #expect(!model.isLoading && model.isRefreshing && !model.showsRefreshIndicator)
        #expect(model.selectedEntries.count == 1 && model.entries.count == 1)
        try await wait { model.showsRefreshIndicator }
        // The delayed indicator can appear while connect/list is still waiting
        // for MainActor. A fixture reply must follow the registered request.
        try await wait { await service.requests.count == 2 }
        await service.complete("/home", entries: [entry("keep"), entry("new")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.selection == Data("keep".utf8))
        #expect(!model.showsRefreshIndicator && model.entries.count == 2)
        model.refresh()
        try await wait { await service.requests.count == 3 }
        await service.complete("/home", entries: [entry("keep")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(!model.showsRefreshIndicator)
        model.shutdown()
    }

    @Test func backgroundFailureKeepsResultsAndRetryDoesNotCreateNavigationError() async throws {
        let service = RefreshDirectoryService(), model = try await ready(service)
        model.selection = Data("keep".utf8)
        model.refresh()
        try await wait { await service.requests.count == 2 }
        await service.fail("/home")
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.refreshError != nil && model.errorMessage == nil)
        #expect(model.selection == Data("keep".utf8) && model.entries.count == 1)
        try await Task.sleep(nanoseconds: 180_000_000)
        #expect(await service.requests.count == 2)
        model.refresh()
        try await wait { await service.requests.count == 3 }
        await service.complete("/home", entries: [entry("keep")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.refreshError == nil)
        model.shutdown()
    }

    @Test func navigationAndHidingRejectOldBackgroundResponses() async throws {
        let service = RefreshDirectoryService(), model = try await ready(service)
        model.refresh()
        try await wait { await service.requests.count == 2 }
        model.navigate(text: "/other")
        try await wait { await service.requests.contains("/other") }
        await service.complete("/other", entries: [entry("other")])
        try await wait { !model.isLoading }
        await service.complete("/home", entries: [entry("obsolete")])
        #expect(model.path?.displayName == "/other")
        #expect(model.entries.first?.displayName == "other")
        model.refresh()
        try await wait { await service.requests.count == 4 }
        model.suspendBrowsing()
        await service.complete("/other", entries: [entry("hidden stale")])
        #expect(!model.isLoading && !model.hasPendingDirectoryUpdate && !model.showsRefreshIndicator)
        #expect(model.entries.first?.displayName == "other")
        model.shutdown()
    }

    @Test func downloadsAndOtherDirectoriesDoNotRefreshVisibleDirectory() async throws {
        let service = RefreshDirectoryService(), mutations = RefreshMutationService(), ssh = session()
        let queue = SFTPTransferQueue(connect: { _ in mutations })
        let model = try await ready(service, queue: queue, ssh: ssh)
        let root = URL(fileURLWithPath: "/tmp/ion-refresh-" + UUID().uuidString)
        _ = try queue.enqueue(.download(SFTPPath("/home/file"), root), session: ssh)
        _ = try queue.enqueue(.createDirectory(SFTPPath("/other/directory")), session: ssh)
        try await wait { !queue.jobs.contains { $0.state.isActive } }
        try await Task.sleep(nanoseconds: 180_000_000)
        #expect(await service.requests.count == 1)
        #expect(!model.isLoading && !model.hasPendingDirectoryUpdate)
        model.shutdown()
    }

    @Test func continuousBatchCompletionsAreThrottledWithoutStarvingAndGetFinalUpdate() async throws {
        let service = RefreshDirectoryService(), mutations = RefreshMutationService(), ssh = session()
        await mutations.holdUploads()
        let queue = SFTPTransferQueue(concurrency: 1, connect: { _ in mutations })
        let model = try await ready(service, queue: queue, ssh: ssh)
        await service.useAutomaticReplies()
        let requests = try (0..<12).map { index in
            SFTPTransferRequest(operation: .upload(URL(fileURLWithPath: "/tmp/source"), try SFTPPath("/home/\(index)")))
        }
        let id = try queue.enqueueBatch(requests, session: ssh, direction: .upload,
                                        sourceDirectories: ["/tmp"], destinationDirectory: "/home")
        try await wait { await mutations.started.count == 1 }
        let startedAt = ProcessInfo.processInfo.systemUptime
        for index in 0..<10 {
            await mutations.finish("/home/\(index)")
            try await wait { await mutations.started.count >= index + 2 }
            try await Task.sleep(nanoseconds: 30_000_000)
            #expect(!model.isLoading)
        }
        let intermediate = await service.requests.count
        // Scheduler delays extend the stream under load. Bound the refresh rate by
        // elapsed time, including the initial listing and first background refresh.
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        let maximum = 2 + Int(elapsed / refreshInterval)
        #expect(intermediate >= 3 && intermediate <= maximum)
        #expect(queue.jobs(in: id).contains { $0.state.isActive })
        queue.cancelBatch(id)
        await mutations.finish("/home/10")
        try await wait { !queue.jobs(in: id).contains { $0.state.isActive } && !model.hasPendingDirectoryUpdate }
        #expect(await service.requests.count > intermediate)
        model.shutdown()
    }

    @Test func changesDuringBackgroundRequestGetOneFollowupAndManualClicksCoalesce() async throws {
        let service = RefreshDirectoryService(), mutations = RefreshMutationService(), ssh = session()
        let queue = SFTPTransferQueue(connect: { _ in mutations })
        let model = try await ready(service, queue: queue, ssh: ssh)
        model.refresh()
        model.refresh()
        try await wait { await service.requests.count == 2 }
        _ = try queue.enqueue(.createDirectory(SFTPPath("/home/new")), session: ssh)
        try await wait { !queue.jobs.contains { $0.state.isActive } }
        #expect(await service.requests.count == 2)
        #expect(!model.isLoading && model.isRefreshing)
        await service.complete("/home", entries: [entry("keep")])
        try await wait { await service.requests.count == 3 }
        await service.complete("/home", entries: [entry("keep"), entry("new")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.entries.count == 2 && !model.isLoading)
        try await Task.sleep(nanoseconds: 180_000_000)
        #expect(await service.requests.count == 3)
        model.shutdown()
    }

    @Test func automaticRefreshDoesNotClearForegroundNavigationError() async throws {
        let service = RefreshDirectoryService(), mutations = RefreshMutationService(), ssh = session()
        let queue = SFTPTransferQueue(connect: { _ in mutations })
        let model = try await ready(service, queue: queue, ssh: ssh)
        model.navigate(text: "/missing")
        try await wait { await service.requests.count == 2 }
        await service.fail("/missing")
        try await wait { !model.isLoading }
        let navigationError = model.errorMessage
        #expect(navigationError != nil && model.path?.displayName == "/home")
        _ = try queue.enqueue(.createDirectory(SFTPPath("/home/new")), session: ssh)
        try await wait { await service.requests.count == 3 }
        await service.complete("/home", entries: [entry("new")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.errorMessage == navigationError)
        #expect(model.refreshError == nil)
        model.refresh()
        try await wait { await service.requests.count == 4 }
        await service.complete("/home")
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.errorMessage == nil)
        model.shutdown()
    }

    @Test func mutationsDuringInitialNavigationAreRecheckedQuietly() async throws {
        let service = RefreshDirectoryService(), mutations = RefreshMutationService(), ssh = session()
        let queue = SFTPTransferQueue(connect: { _ in mutations })
        let model = SFTPBrowserModel(session: ssh, queue: queue, refreshTiming: .init(coalescing: 0.02), connect: { _ in service })
        model.resumeBrowsing()
        try await wait { await service.requests.count == 1 }
        _ = try queue.enqueue(.createDirectory(SFTPPath("/home/new")), session: ssh)
        try await wait { !queue.jobs.contains { $0.state.isActive } }
        await service.complete("/home")
        try await wait { await service.requests.count == 2 }
        #expect(!model.isLoading && model.isRefreshing)
        await service.complete("/home", entries: [entry("new")])
        try await wait { !model.hasPendingDirectoryUpdate }
        #expect(model.entries.first?.displayName == "new")
        model.shutdown()
    }
}
