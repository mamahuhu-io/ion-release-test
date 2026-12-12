#if os(macOS)
import Combine
import Foundation

/// Preview reads have their own global bound and never occupy file-transfer slots.
actor SFTPTextPreviewLimiter {
    static let shared = SFTPTextPreviewLimiter()
    private var active = 0
    func acquire() async throws {
        while active >= 2 { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
        active += 1
    }
    func release() { active -= 1 }
}

@MainActor
final class SFTPTextPreviewModel: ObservableObject {
    let request: SFTPTextPreviewRequest
    let queue: SFTPTransferQueue
    @Published private(set) var content: SFTPTextPreviewContent?
    @Published private(set) var rows: [SFTPTextDiffRow] = []
    @Published private(set) var layout = SFTPTextLayout()
    @Published private(set) var isLoading = false
    @Published private(set) var isComparing = false
    @Published private(set) var message: String?
    @Published private(set) var diffMessage: String?
    @Published private(set) var connectionEnded = false
    @Published private(set) var revision = UUID()
    @Published var ignoresWhitespace = false { didSet { if oldValue != ignoresWhitespace { compare() } } }
    @Published var syntaxEnabled = true { didSet { if oldValue != syntaxEnabled { refreshSyntax() } } }
    @Published var syntaxLanguage = "auto" { didSet { if oldValue != syntaxLanguage { refreshSyntax() } } }
    @Published private(set) var localSyntax: SFTPHighlighterDocument?
    @Published private(set) var remoteSyntax: SFTPHighlighterDocument?
    @Published private(set) var syntaxLabel = L10n.tr("Plain text")
    @Published private(set) var syntaxStatus = L10n.tr("Optional highlighter is disabled.")
    let highlighter: SFTPHighlighterSettings
    private var syntaxTask: Task<Void, Never>?
    private var syntaxGeneration = UUID()
    private var syntaxLoading = false
    private var highlighterChanges: AnyCancellable?
    private var unalignedLayout = SFTPTextLayout()
    private var loadTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var generation = UUID()
    private var diffGeneration = UUID()
    private let registry: SFTPActivityRegistry
    private var activityID: UUID?
    var canRead: Bool { !connectionEnded && request.session.acceptsNewOperations }

    init(request: SFTPTextPreviewRequest, queue: SFTPTransferQueue, registry: SFTPActivityRegistry? = nil, highlighter: SFTPHighlighterSettings? = nil) {
        self.request = request; self.queue = queue; self.registry = registry ?? .shared
        self.highlighter = highlighter ?? .shared
        highlighterChanges = NotificationCenter.default.publisher(for: SFTPHighlighterSettings.changed, object: self.highlighter).sink { [weak self] _ in self?.refreshSyntax() }
    }

    func load() {
        cancel()
        guard canRead else { connectionChanged(); return }
        content = nil; rows = []; layout = SFTPTextLayout(); unalignedLayout = SFTPTextLayout(); message = nil; diffMessage = nil
        isLoading = true
        let id = generation, request = request, connect = queue.recursiveConnect
        activityID = id
        registry.register(id: id, session: request.session) { [weak self] in self?.connectionChanged() }
        loadTask = Task { [weak self] in
            do {
                let (content, layout) = try await Self.read(request, connect: connect)
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.finishLoading()
                guard self.canRead else { self.connectionChanged(); return }
                self.content = content
                self.layout = layout; self.unalignedLayout = layout
                self.revision = UUID()
                self.compare()
                self.refreshSyntax()
            } catch {
                guard let self, self.generation == id else { return }
                self.finishLoading()
                self.message = Task.isCancelled ? L10n.tr("Preview loading cancelled.") : error.localizedDescription
            }
        }
    }

    func refreshSyntax() {
        syntaxTask?.cancel(); syntaxGeneration = UUID(); localSyntax = nil; remoteSyntax = nil; syntaxLabel = L10n.tr("Plain text")
        syntaxLoading = false
        guard syntaxEnabled, let snapshot = highlighter.snapshot else { syntaxStatus = L10n.tr("Optional highlighter is disabled or needs verification."); return }
        guard let content else { syntaxStatus = L10n.tr("No text loaded."); return }
        let language = syntaxLanguage, id = syntaxGeneration
        let filename = (request.remote.displayName as NSString).lastPathComponent
        syntaxLabel = L10n.tr("Coloring…"); syntaxStatus = L10n.tr("Analyzing the loaded snapshot locally.")
        syntaxLoading = true
        syntaxTask = Task { [weak self] in
            do {
                var local: SFTPHighlighterDocument?, remote: SFTPHighlighterDocument?, notes: [String] = []
                if let document = content.local {
                    let result = try await SFTPHighlighterClient.shared.highlight(document, filename: filename, language: language, snapshot: snapshot)
                    local = result.0; notes.append(result.1)
                }
                if let document = content.remote {
                    let result = try await SFTPHighlighterClient.shared.highlight(document, filename: filename, language: language, snapshot: snapshot)
                    remote = result.0; notes.append(result.1)
                }
                guard let self, self.syntaxGeneration == id, !Task.isCancelled else { return }
                self.localSyntax = local; self.remoteSyntax = remote; self.syntaxTask = nil
                self.syntaxLoading = false
                let languages = Set([local?.language, remote?.language].compactMap { $0 }).sorted()
                self.syntaxLabel = languages.isEmpty ? L10n.tr("Plain text") : languages.joined(separator: "/")
                self.syntaxStatus = notes.joined(separator: " · ")
            } catch {
                guard let self, self.syntaxGeneration == id, !Task.isCancelled else { return }
                self.syntaxTask = nil; self.syntaxLabel = L10n.tr("Plain text"); self.syntaxStatus = error.localizedDescription
                self.syntaxLoading = false
                if case SFTPHighlighterError.changed = error { self.highlighter.identityChanged(generation: snapshot.generation) }
            }
        }
    }

    private nonisolated static func read(_ request: SFTPTextPreviewRequest, connect: @escaping SFTPTransferQueue.Connect) async throws -> (SFTPTextPreviewContent, SFTPTextLayout) {
        let result: SFTPTextPreviewContent
        try await SFTPTextPreviewLimiter.shared.acquire()
        do {
            let client = try await connect(request.session)
            do {
                result = try await SFTPTextPreviewReader.load(request, client: client)
                await client.close()
            } catch { await client.close(); throw error }
        } catch { await SFTPTextPreviewLimiter.shared.release(); throw error }
        await SFTPTextPreviewLimiter.shared.release()
        return try (result, SFTPTextLayout(content: result))
    }

    func compare() {
        diffTask?.cancel(); diffGeneration = UUID()
        guard request.presentation == .comparison, let content else { return }
        let id = diffGeneration, ignoresWhitespace = ignoresWhitespace
        rows = []; layout = unalignedLayout; diffMessage = nil; isComparing = true
        let worker = Task.detached(priority: .userInitiated) {
            let rows = try SFTPTextDiff.rows(local: content.local, remote: content.remote, ignoresWhitespace: ignoresWhitespace)
            return try (rows, SFTPTextLayout(source: rows))
        }
        diffTask = Task { [weak self] in
            do {
                let (rows, layout) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard let self, self.diffGeneration == id, !Task.isCancelled else { return }
                self.rows = rows; self.layout = layout; self.isComparing = false; self.diffTask = nil; self.revision = UUID()
            } catch {
                guard let self, self.diffGeneration == id, !Task.isCancelled else { return }
                self.diffMessage = error.localizedDescription; self.isComparing = false; self.diffTask = nil; self.revision = UUID()
            }
        }
    }

    func connectionChanged() {
        connectionEnded = true
        cancel()
        message = L10n.tr("Terminal SSH is no longer available. Loaded text remains read only; reopen from a new connection to load again.")
    }
    func cancelLoading() { cancel(); message = L10n.tr("Preview loading cancelled.") }
    func cancel() {
        syntaxGeneration = UUID(); syntaxTask?.cancel(); syntaxTask = nil
        if syntaxLoading {
            syntaxLabel = L10n.tr("Plain text")
            syntaxStatus = L10n.tr("Cancelled")
        }
        syntaxLoading = false
        generation = UUID(); loadTask?.cancel(); loadTask = nil
        diffGeneration = UUID(); diffTask?.cancel(); diffTask = nil
        isLoading = false; isComparing = false
        if let activityID { registry.remove(id: activityID); self.activityID = nil }
    }
    private func finishLoading() {
        isLoading = false; loadTask = nil
        if let activityID { registry.remove(id: activityID); self.activityID = nil }
    }
    deinit { loadTask?.cancel(); diffTask?.cancel(); syntaxTask?.cancel() }
}
#endif
