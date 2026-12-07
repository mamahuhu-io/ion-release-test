import Foundation
import Testing
@testable import Ghostty

/// Deliberately ignores cancellation until released: stale network responses must still be harmless.
private actor DelayedDirectoryService: SFTPBrowserService {
    private var pending: [String: CheckedContinuation<[SFTPEntry], Error>] = [:]
    private(set) var closeCount = 0

    func realPath(_ path: SFTPPath) async throws -> SFTPPath {
        try path.bytes == Data(".".utf8) ? SFTPPath("/home") : path
    }

    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry] {
        try await withCheckedThrowingContinuation { pending[path.displayName] = $0 }
    }

    func close() async { closeCount += 1 }
    func isWaiting(_ path: String) -> Bool { pending[path] != nil }

    func complete(_ path: String, entries: [SFTPEntry]) {
        pending.removeValue(forKey: path)?.resume(returning: entries)
    }
    func fail(_ path: String) {
        pending.removeValue(forKey: path)?.resume(throwing: SFTPError.server(code: 3, message: "denied"))
    }
}

@MainActor
struct SFTPBrowserModelTests {
    private let sessionFactory = SFTPTestSessionFactory()
    private func session() -> SSHSession { sessionFactory.ready(alias: "same-host") }

    private func entry(_ name: Data, directory: Bool = false) -> SFTPEntry {
        SFTPEntry(filename: name, attributes: SFTPAttributes(permissions: directory ? 0o040755 : 0o100600))
    }

    private func waitFor(_ predicate: () async -> Bool) async throws {
        for _ in 0..<2000 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        Issue.record("Timed out waiting for model state")
        throw SFTPError.timeout
    }

    @Test func nameFilterMatchesLiteralUnicodeAndPreservesSpaces() {
        #expect(SFTPListFilter(query: "STYLE").matches("my-style.css"))
        #expect(SFTPListFilter(query: "中文").matches("中文 样式.css"))
        #expect(SFTPListFilter(query: " ").matches("two words.txt"))
        #expect(!SFTPListFilter(query: " ").matches("one.txt"))
        #expect(!SFTPListFilter(query: "*.css").matches("style.css"))
        #expect(SFTPListFilter(query: "é").matches("cafe\u{301}.txt"))
        #expect(SFTPListFilter().matches("anything"))
    }

    @Test func selectionCachePreservesOrderAndDoesNotInvalidateDirectoryRows() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.navigate(text: "/files")
        try await waitFor { await service.isWaiting("/files") }
        let first = Data("a.txt".utf8), second = Data("b.txt".utf8)
        await service.complete("/files", entries: [entry(second), entry(first)])
        try await waitFor { !model.isLoading }
        let initial = model.fileListVersion
        model.visibleSelections = [second, first]
        #expect(model.selectedEntries.map(\.filename) == [first, second])
        #expect(model.selectedEntry?.filename == first)
        #expect(model.fileListVersion.rows == initial.rows)
        #expect(model.fileListVersion.selection != initial.selection)
        let selected = model.fileListVersion
        model.visibleSelections = [first, second]
        #expect(model.fileListVersion == selected)
        model.searchQuery = "a."
        #expect(model.fileListVersion.rows != selected.rows)
        #expect(model.fileListVersion.selection == selected.selection)
        #expect(model.visibleSelections == [first] && model.hiddenSelectionCount == 1)
        let filtered = model.fileListVersion
        model.searchQuery = "a."
        model.showsHiddenFiles = false
        #expect(model.fileListVersion == filtered)
        model.visibleSelections = []
        #expect(model.selectedEntries.map(\.filename) == [second])
        #expect(model.selectedEntry?.filename == second)
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/files") }
        await service.complete("/files", entries: [entry(first), entry(second, directory: true)])
        try await waitFor { !model.hasPendingDirectoryUpdate }
        #expect(model.selectedEntry?.attributes.isDirectory == true)
        #expect(model.selectedEntries.first?.attributes.isDirectory == true)
        #expect(model.visibleEntries.map(\.filename) == [first])
    }

    @Test func filteringPreservesHiddenSelectionAndOnlySelectsVisibleRawNames() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.navigate(text: "/files")
        try await waitFor { await service.isWaiting("/files") }
        let raw = Data([255, 32]), secret = Data(".secret.css".utf8)
        let style = Data("Style 中文.css".utf8), other = Data("other.txt".utf8)
        await service.complete("/files", entries: [entry(raw), entry(secret), entry(other), entry(style)])
        try await waitFor { !model.isLoading }
        model.selections = [raw, secret]
        model.searchQuery = "STYLE 中文"
        #expect(model.visibleEntries.map(\.filename) == [style])
        #expect(model.listedEntryCount == 3 && model.hiddenSelectionCount == 2)
        model.selectAllVisibleEntries()
        #expect(model.selections == [raw, secret, style])
        #expect(model.visibleSelections == [style])
        // Native List deselection must not drop selections currently hidden by either filter.
        model.visibleSelections = []
        #expect(model.selections == [raw, secret])
        model.visibleSelections = [style, other]
        #expect(model.selections == [raw, secret, style])
        model.searchQuery = ""
        model.showsHiddenFiles = true
        #expect(model.hiddenSelectionCount == 0 && model.selectedEntries.count == 3)
        #expect(model.selectedEntries.contains { $0.filename == raw })
        model.selections = []
        #expect(model.visibleSelections.isEmpty)
        #expect(await service.closeCount == 1)
        #expect(await !service.isWaiting("/files"))
    }

    @Test func refreshKeepsQueryAndSelectionWhileDirectoryChangeClearsBoth() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        let name = Data("same.css".utf8)
        await service.complete("/home", entries: [entry(name)])
        try await waitFor { !model.isLoading }
        model.searchQuery = "missing"
        model.selection = name
        model.refresh()
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [entry(name)])
        try await waitFor { !model.hasPendingDirectoryUpdate }
        #expect(model.searchQuery == "missing" && model.selection == name)
        #expect(model.visibleEntries.isEmpty && model.listedEntryCount == 1)
        model.navigate(text: "/denied")
        try await waitFor { await service.isWaiting("/denied") }
        await service.fail("/denied")
        try await waitFor { !model.isLoading }
        #expect(model.path?.displayName == "/home" && model.errorMessage != nil)
        #expect(model.searchQuery == "missing" && model.selection == name)
        // A successful change (including one with identical filenames) resets both states.
        model.navigate(text: "/next")
        try await waitFor { await service.isWaiting("/next") }
        await service.complete("/next", entries: [entry(name)])
        try await waitFor { !model.isLoading }
        #expect(model.searchQuery.isEmpty && model.selections.isEmpty)
        #expect(model.visibleEntries.count == 1)
    }

    @Test func filterHandlesListingLimitWithoutChangingRawIdentities() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.navigate(text: "/large")
        try await waitFor { await service.isWaiting("/large") }
        let entries = (0..<10000).map { entry(Data("file-\($0).css".utf8)) }
        await service.complete("/large", entries: entries)
        try await waitFor { !model.isLoading }
        model.searchQuery = "FILE-999"
        #expect(model.visibleEntries.count == 11)
        model.selectAllVisibleEntries()
        #expect(model.selections.count == 11 && model.listedEntryCount == 10000)
        model.searchQuery = ""
        #expect(model.visibleEntries.count == 10000 && model.selections.count == 11)
        #expect(await service.closeCount == 1)
    }

    @Test func terminalExitKeepsLastListingAndStopsNavigation() async throws {
        let service = DelayedDirectoryService()
        var ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.navigate(text: "/kept")
        try await waitFor { await service.isWaiting("/kept") }
        await service.complete("/kept", entries: [entry(Data("file".utf8))])
        try await waitFor { model.path?.displayName == "/kept" }
        model.followsTerminalDirectory = true
        try Data().write(to: URL(fileURLWithPath: ssh.terminalExitPath))
        ssh.state = .draining
        model.update(session: ssh)
        model.navigate(text: "/blocked")
        #expect(model.path?.displayName == "/kept")
        #expect(model.entries.first?.displayName == "file")
        #expect(!model.isLoading && !model.isRefreshing)
        #expect(model.terminalDirectory == nil)
        #expect(model.terminalDirectoryMessage.contains(L10n.tr("Terminal SSH has exited. Directory following stopped.")))
        #expect(await !service.isWaiting("/blocked"))
    }

    @Test func batchPickerUsesCapturedDestinationAndRejectsInvalidSourcesAtomically() throws {
        let root = URL(fileURLWithPath: "/tmp/ion-picker-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("file")
        try Data("contents".utf8).write(to: source)
        let queue = SFTPTransferQueue(connect: { _ in throw SFTPError.connectionClosed })
        let ssh = session(), model = SFTPBrowserModel(session: ssh, queue: queue)
        let destination = try SFTPPath("/captured")
        model.uploadBatch([source, root.appendingPathComponent("missing")], directory: destination, session: ssh)
        #expect(queue.jobs.isEmpty && queue.batches.isEmpty)
        #expect(model.operationError?.contains(L10n.tr("No files were accepted. ")) == true)
        model.uploadBatch([source], directory: destination, session: session())
        #expect(queue.jobs.isEmpty)
        model.uploadBatch([source], directory: destination, session: ssh)
        #expect(queue.jobs.first?.operation.remotePath.displayName == "/captured/file")
        #expect(queue.batches.first?.destinationDirectory == "/captured")
        #expect(queue.jobs.first?.expectedBytes == 8)
        queue.cancel(sessionID: ssh.id)
    }

    @Test func oldDirectoryCannotOverwriteNewDirectory() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.navigate(text: "/old")
        try await waitFor { await service.isWaiting("/old") }
        model.navigate(text: "/new")
        try await waitFor { await service.isWaiting("/new") }
        await service.complete("/new", entries: [entry(Data("new".utf8))])
        try await waitFor { model.path?.displayName == "/new" }
        await service.complete("/old", entries: [entry(Data("old".utf8))])
        try await waitFor { await service.closeCount == 2 }
        #expect(model.path?.displayName == "/new")
        #expect(model.entries.first?.displayName == "new")
        #expect(!model.isLoading)
    }

    @Test func closingPanelDiscardsPendingResult() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        model.suspendBrowsing()
        await service.complete("/home", entries: [])
        try await waitFor { await service.closeCount == 1 }
        #expect(model.path == nil)
        #expect(!model.isLoading)
        model.refresh()
        #expect(!model.isLoading)
    }

    @Test func disconnectRejectsLateResultAndReconnectionLoadsAgain() async throws {
        let service = DelayedDirectoryService()
        var ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        ssh.state = .disconnected
        model.update(session: ssh)
        await service.complete("/home", entries: [])
        try await waitFor { await service.closeCount == 1 }
        #expect(model.path == nil)
        ssh.state = .ready
        model.update(session: ssh)
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [])
        try await waitFor { model.path != nil }
        #expect(model.path?.displayName == "/home")
    }

    @Test func sameHostSessionsKeepSeparateDirectoryAndSelection() async throws {
        let service = DelayedDirectoryService()
        let store = SFTPBrowserStore(connect: { _ in service })
        let ssh1 = session(), ssh2 = session()
        let first = store.model(for: ssh1), second = store.model(for: ssh2)
        #expect(first !== second)
        first.navigate(text: "/one")
        second.navigate(text: "/two")
        try await waitFor { await service.isWaiting("/one") }
        try await waitFor { await service.isWaiting("/two") }
        let raw = Data([255, 39, 32])
        await service.complete("/one", entries: [entry(raw)])
        await service.complete("/two", entries: [])
        try await waitFor { first.path != nil && second.path != nil }
        first.selection = raw
        first.searchQuery = "only-this-session"
        #expect(store.model(for: ssh1) === first)
        #expect(store.model(for: ssh1).searchQuery == "only-this-session" && second.searchQuery.isEmpty)
        #expect(first.selectedEntry?.filename == raw)
        #expect(second.path?.displayName == "/two")
        store.reconcile([ssh2.id: ssh2])
        #expect(store.model(for: ssh1) !== first)
        store.shutdown()
    }

    @Test func refreshPreservesSelectionAndHiddenFilterPreservesRawNames() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        let raw = Data([255, 32]), hidden = Data(".secret".utf8)
        await service.complete("/home", entries: [entry(hidden), entry(raw)])
        try await waitFor { model.path != nil }
        model.selection = raw
        #expect(model.visibleEntries.count == 1)
        model.showsHiddenFiles = true
        #expect(model.visibleEntries.count == 2)
        model.refresh()
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [entry(raw)])
        try await waitFor { !model.hasPendingDirectoryUpdate }
        #expect(model.selection == raw)
        model.refresh()
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [])
        try await waitFor { !model.hasPendingDirectoryUpdate }
        #expect(model.selection == nil)
    }

    @Test func parentNavigationPreservesInvalidUTF8() async throws {
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        let raw = try SFTPPath(bytes: Data([47, 255, 47, 97]))
        model.navigate(to: raw)
        try await waitFor { await service.isWaiting(raw.displayName) }
        await service.complete(raw.displayName, entries: [])
        try await waitFor { model.path != nil }
        model.goUp()
        let parent = try SFTPPath(bytes: Data([47, 255]))
        try await waitFor { await service.isWaiting(parent.displayName) }
        await service.complete(parent.displayName, entries: [])
        try await waitFor { !model.isLoading }
        #expect(model.path?.bytes == parent.bytes)
    }
    @Test func terminalDirectoryFollowsDebouncedPathAndDecodesNames() async throws {
        let service = DelayedDirectoryService()
        let ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [])
        try await waitFor { !model.isLoading }
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/old"))
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/space%20%E4%B8%AD%E6%96%87"))
        try await waitFor { await service.isWaiting("/space 中文") }
        #expect(await service.isWaiting("/old") == false)
        await service.complete("/space 中文", entries: [])
        try await waitFor { !model.isLoading }
        #expect(model.path?.displayName == "/space 中文")
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/space%20%E4%B8%AD%E6%96%87"))
        #expect(!model.isLoading)
        model.shutdown()
    }

    @Test func activatingRegularFileKeepsFollowAndLaterDirectoryReportsWork() async throws {
        let service = DelayedDirectoryService(), ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [entry(Data("style.css".utf8))])
        try await waitFor { !model.isLoading }
        model.enter(entry(Data("style.css".utf8)))
        #expect(model.followsTerminalDirectory)
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/next"))
        // Complete any load so a failing regression does not leave a suspended fixture continuation.
        if model.followsTerminalDirectory {
            try await waitFor { await service.isWaiting("/next") }
            await service.complete("/next", entries: [])
            try await waitFor { !model.isLoading }
            #expect(model.path?.displayName == "/next")
        }
        model.shutdown()
    }

    @Test func manualNavigationPausesFollowAndToggleResumesLatestDirectory() async throws {
        let service = DelayedDirectoryService()
        let ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/terminal"))
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/terminal") }
        await service.complete("/terminal", entries: [])
        try await waitFor { !model.isLoading }
        model.navigate(text: "/manual")
        #expect(!model.followsTerminalDirectory)
        try await waitFor { await service.isWaiting("/manual") }
        await service.complete("/manual", entries: [])
        try await waitFor { !model.isLoading }
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/new-terminal"))
        #expect(model.path?.displayName == "/manual")
        model.followsTerminalDirectory = true
        try await waitFor { await service.isWaiting("/new-terminal") }
        await service.complete("/new-terminal", entries: [])
        try await waitFor { !model.isLoading }
        #expect(model.path?.displayName == "/new-terminal")
        model.shutdown()
    }

    @Test func terminalReportsAreSessionScopedAndValidateHostAndPath() throws {
        let service = DelayedDirectoryService()
        let ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        for url in ["file://other-host/a", "https://same-host/a", "file://same-host/a%00b",
                    "file://same-host/a?query", "file://user@same-host/a", "file://same-host:22/a"] {
            model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: url))
            #expect(model.terminalDirectory == nil)
        }
        model.receiveTerminalDirectory(.init(sessionID: UUID(), url: "file://same-host/a"))
        #expect(model.terminalDirectory == nil)
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "kitty-shell-cwd://same-host/a b%20?#"))
        #expect(model.terminalDirectory?.displayName == "/a b%20?#")
        #expect(!model.isLoading)
        model.shutdown()
    }

    @Test func hiddenPanelCachesDirectoryAndDisconnectClearsReport() async throws {
        let service = DelayedDirectoryService()
        var ssh = session()
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/hidden"))
        #expect(!model.isLoading)
        model.resumeBrowsing()
        try await waitFor { await service.isWaiting("/hidden") }
        await service.complete("/hidden", entries: [])
        try await waitFor { !model.isLoading }
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/cancelled"))
        model.suspendBrowsing()
        try await Task.sleep(nanoseconds: 250_000_000)
        #expect(await service.isWaiting("/cancelled") == false)
        ssh.state = .disconnected
        model.update(session: ssh)
        #expect(model.terminalDirectory == nil)
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/ignored"))
        #expect(model.terminalDirectory == nil)
        model.shutdown()
    }

    @Test func resolvedHostIsAcceptedWithoutOpeningHiddenPanel() {
        let service = DelayedDirectoryService()
        var ssh = session()
        ssh.destination = SSHResolvedHost(hostname: "server.example", user: "user", port: 2222,
                                         proxyJump: nil, identityFiles: [])
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://SERVER.EXAMPLE/a%2520b"))
        #expect(model.terminalDirectory?.displayName == "/a%20b")
        #expect(!model.isLoading)
        model.shutdown()
    }

    @Test func firstDirectoryReportSurvivesConnectingUntilReady() async throws {
        let service = DelayedDirectoryService()
        var ssh = session()
        ssh.state = .connecting
        let model = SFTPBrowserModel(session: ssh, connect: { _ in service })
        model.resumeBrowsing()
        model.receiveTerminalDirectory(.init(sessionID: ssh.id, url: "file://same-host/first-prompt"))
        #expect(!model.isLoading)
        model.update(session: ssh)
        #expect(model.terminalDirectory?.displayName == "/first-prompt")
        ssh.state = .ready
        model.update(session: ssh)
        try await waitFor { await service.isWaiting("/first-prompt") }
        await service.complete("/first-prompt", entries: [])
        try await waitFor { !model.isLoading }
        #expect(model.path?.displayName == "/first-prompt")
        model.shutdown()
    }

    @Test func panelLayoutPreservesTerminalAndSelectionExplainsSkippedFolders() async throws {
        #expect(SFTPPanelLayout.width(preferred: 900, available: 1000) == 600)
        #expect(SFTPPanelLayout.width(preferred: 600, available: 600) == 372)
        #expect(SFTPPanelLayout.stacked(available: 400))
        let service = DelayedDirectoryService()
        let model = SFTPBrowserModel(session: session(), connect: { _ in service })
        model.navigate(text: "/home")
        try await waitFor { await service.isWaiting("/home") }
        await service.complete("/home", entries: [entry(Data("file".utf8)), entry(Data("folder".utf8), directory: true)])
        try await waitFor { !model.isLoading }
        model.selections = [Data("file".utf8), Data("folder".utf8)]
        #expect(model.selectionDescription.contains(L10n.tr("\(2) selected · \(1) folder(s). Folders include their contents; symbolic links are skipped.")))
        model.shutdown()
    }

}
