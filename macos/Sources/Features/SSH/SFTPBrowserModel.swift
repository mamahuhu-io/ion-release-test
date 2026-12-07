#if os(macOS)
import Combine
import Foundation

struct SFTPDirectoryReport: Equatable {
    let sessionID: UUID
    let url: String
}

/// Injectable boundary for browsing state tests; production uses the existing SFTP client.
protocol SFTPBrowserService: Sendable {
    func realPath(_ path: SFTPPath) async throws -> SFTPPath
    func listDirectory(_ path: SFTPPath, limit: Int) async throws -> [SFTPEntry]
    func close() async
}

extension SFTPClient: SFTPBrowserService {}

@MainActor
final class SFTPBrowserModel: ObservableObject {
    typealias Connect = @Sendable (SSHSession) async throws -> any SFTPBrowserService

    @Published private(set) var session: SSHSession
    @Published private(set) var path: SFTPPath?
    @Published private(set) var entries: [SFTPEntry] = [] {
        didSet {
            entryIndices = Dictionary(entries.enumerated().map { ($0.element.filename, $0.offset) }, uniquingKeysWith: { first, _ in first })
            rebuildVisibleEntries()
            rebuildSelectedEntries()
        }
    }
    @Published private(set) var isLoading = false
    @Published private(set) var isRefreshing = false
    @Published private(set) var showsRefreshIndicator = false
    @Published private(set) var refreshError: String?
    struct RefreshTiming {
        var interval: TimeInterval = 2
        var coalescing: TimeInterval = 0.2
        var indicator: TimeInterval = 0.5
    }
    var hasPendingDirectoryUpdate: Bool { isRefreshing || completionRefreshTask != nil }
    @Published private(set) var errorMessage: String?
    @Published var searchQuery = "" {
        didSet { if oldValue != searchQuery { rebuildVisibleEntries() } }
    }
    @Published var selections: Set<Data> = [] {
        didSet { if oldValue != selections { rebuildSelectedEntries(); selectionRevision = UUID() } }
    }
    private var entryIndices: [Data: Int] = [:]
    private var visibleNames: Set<Data> = []
    private var cachedVisibleEntries: [SFTPEntry] = []
    private var cachedVisibleSelections: Set<Data> = []
    private var cachedSelectedEntries: [SFTPEntry] = []
    private var firstSelection: Data?
    private var cachedListedEntryCount = 0
    private var rowsRevision = UUID()
    private var selectionRevision = UUID()
    var fileListVersion: SFTPFileListVersion {
        SFTPFileListVersion(rows: rowsRevision, selection: selectionRevision, isLoading: isLoading)
    }
    /// A native List sees only its visible selection; hidden selections survive filtering.
    var visibleSelections: Set<Data> {
        get { cachedVisibleSelections }
        set {
            let updated = selections.filter { !visibleNames.contains($0) }.union(newValue.intersection(visibleNames))
            if updated != selections { selections = updated }
        }
    }
    var hiddenSelectionCount: Int { selections.count - visibleSelections.count }
    func selectAllVisibleEntries() { visibleSelections = visibleNames }
    var selection: Data? {
        get { firstSelection }
        set { selections = newValue.map { [$0] } ?? [] }
    }
    var selectedEntries: [SFTPEntry] { cachedSelectedEntries }
    var selectionDescription: String {
        let selected = selectedEntries
        guard !selected.isEmpty else { return L10n.tr("Select files to download.") }
        let folders = selected.filter { $0.attributes.isDirectory }.count
        if folders > 0 { return L10n.tr("\(selected.count) selected · \(folders) folder(s). Folders include their contents; symbolic links are skipped.") }
        return L10n.tr("\(selected.count) file(s) selected")
    }

    @Published var followsTerminalDirectory = true {
        didSet {
            guard oldValue != followsTerminalDirectory else { return }
            followTask?.cancel()
            if followsTerminalDirectory { refresh() } else { invalidateLoading() }
        }
    }
    @Published private(set) var terminalDirectory: SFTPPath?
    @Published private(set) var terminalDirectoryMessage = L10n.tr("Waiting for the remote shell to report its directory.")
    @Published var showsHiddenFiles = false {
        didSet { if oldValue != showsHiddenFiles { rebuildVisibleEntries() } }
    }
    @Published private(set) var operationError: String?
    @Published private(set) var pendingDroppedUpload: SFTPDroppedUpload?
    @Published private(set) var isPreparingDroppedUpload = false
    @Published private(set) var uploadDropHover: String?
    private var dropTask: Task<Void, Never>?
    private var dropGeneration = UUID()
    var canReceiveUploadDrop: Bool {
        isActive && session.acceptsNewOperations && path != nil && !isLoading && !isPreparingDroppedUpload && pendingDroppedUpload == nil
    }
    var canConfirmDroppedUpload: Bool { isActive && session.acceptsNewOperations && pendingDroppedUpload?.session.id == session.id }
    let queue: SFTPTransferQueue
    var transferJobs: [SFTPTransferJob] { queue.jobs(for: session.id) }
    var isTransferring: Bool { transferJobs.contains { $0.state.isActive } }
    var transferMessage: String? { transferJobs.last?.message ?? operationError }

    private let connect: Connect
    private var generation = UUID()
    private var loadTask: Task<Void, Never>?
    private var queueObservation: AnyCancellable?
    private var refreshPolicy = SFTPDirectoryRefreshPolicy()
    private let refreshTiming: RefreshTiming
    private var dirtyRevision: UInt64 = 0
    private var appliedRevision: UInt64 = 0
    private var needsFinalRefresh = false
    private var mutationsDuringNavigation: Set<SFTPPath> = []
    private var scheduledAt: TimeInterval?
    private var lastBackgroundStart = -Double.infinity
    private var indicatorTask: Task<Void, Never>?
    private var isActive = false
    private var followTask: Task<Void, Never>?
    private var completionRefreshTask: Task<Void, Never>?

    init(session: SSHSession, queue: SFTPTransferQueue? = nil, refreshTiming: RefreshTiming = .init(), connect: @escaping Connect = { try await SFTPClient.connect(session: $0) }) {
        self.session = session
        self.connect = connect
        self.refreshTiming = refreshTiming
        self.queue = queue ?? .shared
        queueObservation = self.queue.$jobs.combineLatest(self.queue.$batches).sink { [weak self] jobs, batches in
            guard let self else { return }
            let change = self.refreshPolicy.observe(jobs: jobs, batches: batches, sessionID: self.session.id)
            guard self.isActive else { return }
            let affected = change.directories.union(change.settledDirectories)
            if self.isLoading { self.mutationsDuringNavigation.formUnion(affected) }
            guard let path = self.path, affected.contains(path) else { return }
            self.dirtyRevision &+= 1
            self.needsFinalRefresh = self.needsFinalRefresh || change.settledDirectories.contains(path)
            self.scheduleCompletionRefresh()
        }
    }

    var listedEntryCount: Int { cachedListedEntryCount }
    var visibleEntries: [SFTPEntry] { cachedVisibleEntries }
    var selectedEntry: SFTPEntry? { selection.flatMap { entryIndices[$0] }.map { entries[$0] } }

    private func rebuildVisibleEntries() {
        let filter = SFTPListFilter(query: searchQuery)
        var listed = 0
        cachedVisibleEntries = entries.filter { entry in
            guard showsHiddenFiles || entry.filename.first != 46 else { return false }
            listed += 1
            return filter.matches(entry.displayName)
        }
        cachedListedEntryCount = listed
        visibleNames = Set(cachedVisibleEntries.map(\.filename))
        cachedVisibleSelections = selections.intersection(visibleNames)
        rowsRevision = UUID()
    }

    private func rebuildSelectedEntries() {
        // Visit selected names rather than scanning up to 10,000 directory rows per click.
        cachedSelectedEntries = selections.compactMap { entryIndices[$0] }.sorted().map { entries[$0] }
        firstSelection = selections.min { $0.lexicographicallyPrecedes($1) }
        cachedVisibleSelections = selections.intersection(visibleNames)
    }

    func update(session: SSHSession) {
        if self.session.id != session.id || !session.acceptsNewOperations { cancelDroppedUpload() }
        let becameReady = !self.session.acceptsNewOperations && session.acceptsNewOperations
        self.session = session
        if !session.acceptsNewOperations {
            followTask?.cancel()
            if session.state != .connecting {
                terminalDirectory = nil
                terminalDirectoryMessage = session.isTerminalEnded ? L10n.tr("Terminal SSH has exited. Directory following stopped.") : L10n.tr("Waiting for the remote shell to report its directory.")
            }
            invalidateLoading()
            if !session.isTerminalEnded { cancelTransfer() }
        } else if becameReady { refresh() }
    }

    private func scheduleCompletionRefresh() {
        guard isActive, session.acceptsNewOperations, path != nil, !isLoading, !isRefreshing,
              dirtyRevision != appliedRevision else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let delay = needsFinalRefresh ? refreshTiming.coalescing :
            max(refreshTiming.coalescing, lastBackgroundStart + refreshTiming.interval - now)
        let due = now + delay
        // Keep the earliest scheduled update: a continuous stream cannot postpone it forever.
        if let scheduledAt, scheduledAt <= due { return }
        completionRefreshTask?.cancel()
        scheduledAt = due
        completionRefreshTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000)) } catch { return }
            guard let self else { return }
            self.completionRefreshTask = nil
            self.scheduledAt = nil
            guard self.isActive, !self.isLoading, !self.isRefreshing, let path = self.path else { return }
            self.loadDirectory(path, background: true)
        }
    }

    func resumeBrowsing() { isActive = true; refresh() }
    func refresh() {
        guard isActive else { return }
        let target = followsTerminalDirectory ? terminalDirectory ?? path : path
        guard let path, target == path else { navigate(to: target); return }
        guard !isRefreshing, !isLoading else { return }
        dirtyRevision &+= 1
        completionRefreshTask?.cancel()
        completionRefreshTask = nil
        scheduledAt = nil
        errorMessage = nil
        loadDirectory(path, background: true)
    }

    /// Shell output is advisory: it can only navigate this session, never change its account or host.
    func receiveTerminalDirectory(_ report: SFTPDirectoryReport) {
        var parsedURL = report.url
        var rawPath: String?
        if report.url.hasPrefix("kitty-shell-cwd://"),
           let slash = report.url.dropFirst("kitty-shell-cwd://".count).firstIndex(of: "/") {
            rawPath = String(report.url[slash...])
            parsedURL = String(report.url[..<slash]) + "/"
        }
        guard report.sessionID == session.id, [.connecting, .ready].contains(session.state),
              let components = URLComponents(string: parsedURL),
              components.scheme == "file" || components.scheme == "kitty-shell-cwd",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              let host = components.host?.lowercased(), !host.isEmpty else { return }
        let allowed = [session.alias, session.destination?.hostname].compactMap { $0?.lowercased() }
        guard allowed.contains(host) else {
            // A nested SSH or a different hostname must not redirect the current account's browser.
            followTask?.cancel()
            terminalDirectory = nil
            terminalDirectoryMessage = L10n.tr("Directory report is from a different host. Browse manually or report this connection's configured host.")
            return
        }
        let decoded = rawPath ?? components.percentEncodedPath.removingPercentEncoding
        guard let text = decoded,
              text.hasPrefix("/"), !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              let next = try? SFTPPath(text) else { return }
        terminalDirectoryMessage = L10n.tr("Remote directory reported by the shell.")
        guard terminalDirectory != next else { return }
        terminalDirectory = next
        followTask?.cancel()
        guard isActive, followsTerminalDirectory, session.acceptsNewOperations else { return }
        followTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
            guard let self, self.isActive, self.followsTerminalDirectory, self.session.acceptsNewOperations else { return }
            if self.path != next { self.navigate(to: next) }
        }
    }

    func navigate(text: String) {
        followsTerminalDirectory = false
        do { navigate(to: try SFTPPath(text)) } catch { errorMessage = error.localizedDescription }
    }

    func navigate(to requested: SFTPPath? = nil) {
        if let path, requested == path, isActive, !isLoading { refresh(); return }
        invalidateLoading()
        loadDirectory(requested, background: false)
    }

    private func loadDirectory(_ requested: SFTPPath?, background: Bool) {
        guard session.acceptsNewOperations else { return }
        generation = UUID()
        let version = generation
        let revision = dirtyRevision
        let session = session
        let connect = connect
        needsFinalRefresh = false
        if background {
            isRefreshing = true
            lastBackgroundStart = ProcessInfo.processInfo.systemUptime
            indicatorTask?.cancel()
            let delay = refreshTiming.indicator
            indicatorTask = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000)) } catch { return }
                guard let self, self.generation == version, self.isRefreshing else { return }
                self.showsRefreshIndicator = true
            }
        } else {
            isLoading = true
            errorMessage = nil
            refreshError = nil
        }
        loadTask = Task { [weak self] in
            do {
                let client = try await connect(session)
                let resolved: SFTPPath
                let entries: [SFTPEntry]
                do {
                    try Task.checkCancellation()
                    resolved = try await client.realPath(requested ?? SFTPPath("."))
                    if background, resolved != requested {
                        throw SFTPError.localIO(L10n.tr("This directory has moved. Open the directory again."))
                    }
                    entries = try await client.listDirectory(resolved, limit: 10000).sorted {
                        if $0.attributes.isDirectory != $1.attributes.isDirectory { return $0.attributes.isDirectory }
                        return $0.filename.lexicographicallyPrecedes($1.filename)
                    }
                } catch {
                    await client.close()
                    throw error
                }
                await client.close()
                try Task.checkCancellation()
                guard let self, self.generation == version, self.session.acceptsNewOperations else { return }
                if !background {
                    if self.path != resolved { self.selection = nil; self.searchQuery = "" }
                    self.path = resolved
                }
                if self.entries != entries { self.entries = entries }
                let selections = self.selections.intersection(Set(entries.map(\.filename)))
                if self.selections != selections { self.selections = selections }
                self.refreshError = nil
                if !background { self.errorMessage = nil }
                self.finishDirectoryLoad(revision: background ? revision : self.dirtyRevision)
                if self.mutationsDuringNavigation.contains(resolved) {
                    self.dirtyRevision &+= 1
                    self.needsFinalRefresh = true
                }
                self.mutationsDuringNavigation.removeAll()
                self.scheduleCompletionRefresh()
            } catch {
                guard let self, self.generation == version, self.session.acceptsNewOperations else { return }
                self.finishDirectoryLoad(revision: background ? revision : self.dirtyRevision)
                if background { self.refreshError = error.localizedDescription } else {
                    self.errorMessage = error.localizedDescription
                    self.mutationsDuringNavigation.removeAll()
                }
                self.scheduleCompletionRefresh()
            }
        }
    }

    private func finishDirectoryLoad(revision: UInt64) {
        isLoading = false
        isRefreshing = false
        showsRefreshIndicator = false
        indicatorTask?.cancel()
        indicatorTask = nil
        loadTask = nil
        appliedRevision = revision
    }

    func enter(_ entry: SFTPEntry) {
        guard entry.attributes.isDirectory || entry.attributes.isSymbolicLink, let path else { return }
        followsTerminalDirectory = false
        do { navigate(to: try path.appending(component: entry.filename)) } catch { errorMessage = error.localizedDescription }
    }

    func goUp() {
        followsTerminalDirectory = false
        guard let path else { return }
        var bytes = path.bytes
        while bytes.count > 1 && bytes.last == 47 { bytes.removeLast() }
        guard let slash = bytes.lastIndex(of: 47) else { navigate(text: ".."); return }
        do { navigate(to: try SFTPPath(bytes: slash == bytes.startIndex ? Data([47]) : Data(bytes[..<slash]))) } catch { errorMessage = error.localizedDescription }
    }

    /// Collapsing the panel cancels its browse channel, but keeps directory and transfer state.
    func suspendBrowsing() {
        cancelDroppedUpload()
        isActive = false
        followTask?.cancel()
        invalidateLoading()
    }

    func cancelLoading() { followTask?.cancel(); invalidateLoading() }

    private func invalidateLoading() {
        completionRefreshTask?.cancel()
        completionRefreshTask = nil
        scheduledAt = nil
        indicatorTask?.cancel()
        indicatorTask = nil
        showsRefreshIndicator = false
        isRefreshing = false
        needsFinalRefresh = false
        appliedRevision = dirtyRevision
        mutationsDuringNavigation.removeAll()
        generation = UUID()
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    func upload(_ local: URL, directory: SFTPPath) {
        do { enqueue(.upload(local, try directory.appending(component: Data(local.lastPathComponent.utf8)))) } catch { operationError = error.localizedDescription }
    }

    func download(_ entry: SFTPEntry, directory: SFTPPath, to local: URL, accessURL: URL? = nil) {
        do { enqueue(.download(try directory.appending(component: entry.filename), local), accessURL: accessURL) } catch { operationError = error.localizedDescription }
    }

    func uploadBatch(_ urls: [URL], directory: SFTPPath, session captured: SSHSession) {
        do {
            guard captured.id == session.id, session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
            let requests = try urls.map { url in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      FileManager.default.isReadableFile(atPath: url.path) else {
                    throw SFTPError.localIO(L10n.tr("One or more sources are not readable regular files. No files were accepted."))
                }
                return SFTPTransferRequest(operation: .upload(url, try directory.appending(component: Data(url.lastPathComponent.utf8))),
                                           accessURL: url, expectedBytes: values.fileSize.map { UInt64(max(0, $0)) })
            }
            try queue.enqueueBatch(requests, session: captured, direction: .upload,
                                   sourceDirectories: Array(Set(urls.map { $0.deletingLastPathComponent().path })).sorted(),
                                   destinationDirectory: directory.displayName)
            operationError = nil
        } catch { operationError = L10n.tr("No files were accepted. ") + error.localizedDescription }
    }

    func downloadBatch(_ entries: [SFTPEntry], directory: SFTPPath, destinations: [URL],
                       accessURL: URL?, session captured: SSHSession) {
        do {
            guard captured.id == session.id, session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
            guard entries.count == destinations.count else { throw SFTPError.invalidPath }
            let requests = try zip(entries, destinations).map { entry, url in
                SFTPTransferRequest(operation: .download(try directory.appending(component: entry.filename), url),
                                    accessURL: accessURL ?? url, expectedBytes: entry.attributes.size)
            }
            try queue.enqueueBatch(requests, session: captured, direction: .download,
                                   sourceDirectories: [directory.displayName],
                                   destinationDirectory: destinations.first?.deletingLastPathComponent().path ?? "")
            operationError = nil
        } catch { operationError = L10n.tr("No files were accepted. ") + error.localizedDescription }
    }

    func setUploadDropHover(_ message: String?) {
        if uploadDropHover != message { uploadDropHover = message }
    }

    @discardableResult
    func receiveDroppedURLs(_ urls: [URL], directory capturedDirectory: SFTPPath? = nil, session capturedSession: SSHSession? = nil) -> Bool {
        guard canReceiveUploadDrop, let directory = capturedDirectory ?? path,
              (capturedSession?.id ?? session.id) == session.id else { return false }
        do { try SFTPDroppedUpload.validateURLs(urls) } catch { operationError = error.localizedDescription; return false }
        let captured = capturedSession ?? session, access = SFTPDropAccess(urls), id = UUID()
        dropGeneration = id; isPreparingDroppedUpload = true; operationError = nil
        let worker = Task.detached(priority: .userInitiated) {
            try SFTPDroppedUpload.prepare(urls, session: captured, directory: directory, access: access)
        }
        dropTask = Task { [weak self] in
            do {
                let intent = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.dropGeneration == id, !Task.isCancelled else { return }
                self.isPreparingDroppedUpload = false; self.dropTask = nil
                guard self.session.id == captured.id, self.session.acceptsNewOperations, self.isActive else { return }
                try self.queue.validateDroppedUploadCapacity(intent.sources.count)
                self.pendingDroppedUpload = intent
            } catch {
                guard let self, self.dropGeneration == id, !Task.isCancelled else { return }
                self.isPreparingDroppedUpload = false; self.dropTask = nil
                self.operationError = L10n.tr("Nothing was accepted. ") + error.localizedDescription
            }
        }
        return true
    }

    func droppedUploadFailed(_ error: Error) { operationError = L10n.tr("Nothing was accepted. ") + error.localizedDescription }

    func cancelDroppedUpload() {
        dropGeneration = UUID(); dropTask?.cancel(); dropTask = nil
        isPreparingDroppedUpload = false; pendingDroppedUpload = nil; setUploadDropHover(nil)
    }

    func confirmDroppedUpload(_ id: UUID) {
        guard let intent = pendingDroppedUpload, intent.id == id else { return }
        guard canConfirmDroppedUpload else {
            cancelDroppedUpload(); operationError = L10n.tr("The original SSH connection is unavailable. Nothing was accepted."); return
        }
        do {
            try queue.enqueueDroppedUpload(intent)
            cancelDroppedUpload(); operationError = nil
        } catch { cancelDroppedUpload(); operationError = L10n.tr("Nothing was accepted. ") + error.localizedDescription }
    }

    func uploadSelection(_ urls: [URL], directory: SFTPPath, session captured: SSHSession) {
        let includesDirectories = urls.contains { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true || values?.isSymbolicLink == true
        }
        guard includesDirectories else { uploadBatch(urls, directory: directory, session: captured); return }
        do {
            guard captured.id == session.id, session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
            try queue.uploadRecursively(urls, directory: directory, session: captured)
            operationError = nil
        } catch { operationError = error.localizedDescription }
    }

    func downloadSelection(_ entries: [SFTPEntry], directory: SFTPPath, folder: URL, session captured: SSHSession) {
        do {
            guard captured.id == session.id, session.acceptsNewOperations else { throw SSHSessionError.connectionUnavailable }
            try queue.downloadRecursively(entries, directory: directory, folder: folder, session: captured)
            operationError = nil
        } catch { operationError = error.localizedDescription }
    }

    func createDirectory(name: String, directory: SFTPPath) {
        do { enqueue(.createDirectory(try directory.appending(component: Data(name.utf8)))) } catch { operationError = error.localizedDescription }
    }

    func rename(_ entry: SFTPEntry, name: String, directory: SFTPPath) {
        do {
            enqueue(.rename(try directory.appending(component: entry.filename),
                            try directory.appending(component: Data(name.utf8))))
        } catch { operationError = error.localizedDescription }
    }

    func delete(_ entry: SFTPEntry, directory: SFTPPath) {
        do { enqueue(.delete(try directory.appending(component: entry.filename), directory: entry.attributes.isDirectory)) } catch { operationError = error.localizedDescription }
    }

    private func enqueue(_ operation: SFTPTransferJob.Operation, accessURL: URL? = nil) {
        do { try queue.enqueue(operation, session: session, accessURL: accessURL); operationError = nil } catch { operationError = error.localizedDescription }
    }

    func cancelTransfer() { queue.cancel(sessionID: session.id) }
    func shutdown() { suspendBrowsing() }
    deinit {
        dropTask?.cancel(); loadTask?.cancel(); followTask?.cancel(); completionRefreshTask?.cancel(); indicatorTask?.cancel()
    }

}

/// Window-owned state indexed by session UUID, never by host alias or focus alone.
@MainActor
final class SFTPBrowserStore: ObservableObject {
    private var models: [UUID: SFTPBrowserModel] = [:]
    private let connect: SFTPBrowserModel.Connect

    init(connect: @escaping SFTPBrowserModel.Connect = { try await SFTPClient.connect(session: $0) }) {
        self.connect = connect
    }

    func model(for session: SSHSession) -> SFTPBrowserModel {
        if let model = models[session.id] { return model }
        let model = SFTPBrowserModel(session: session, connect: connect)
        models[session.id] = model
        return model
    }

    func reconcile(_ sessions: [UUID: SSHSession]) {
        for (id, model) in models {
            if let session = sessions[id] { model.update(session: session) } else { model.shutdown(); models.removeValue(forKey: id) }
        }
    }

    func suspendBrowsing() { models.values.forEach { $0.suspendBrowsing() } }
    func shutdown() { models.values.forEach { $0.shutdown() }; models.removeAll() }
}
#endif

#if os(macOS)
enum SFTPPanelLayout {
    static func width(preferred: Double, available: Double) -> Double {
        max(0, min(max(260, preferred), 600, available - 228))
    }
    static func stacked(available: Double) -> Bool { available < 520 }
}
#endif
