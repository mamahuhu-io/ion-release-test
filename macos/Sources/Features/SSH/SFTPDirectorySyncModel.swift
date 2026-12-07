#if os(macOS)
import AppKit
import Combine

private final class SFTPSyncAccess {
    let url: URL
    let scoped: Bool
    init(_ url: URL) { self.url = url; scoped = url.startAccessingSecurityScopedResource() }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

struct SFTPSyncWindowContext: Hashable {
    let sessionID: UUID
    let remoteRoot: Data
}

@MainActor
final class SFTPDirectorySyncModel: ObservableObject {
    let session: SSHSession
    let remoteRoot: SFTPPath
    let queue: SFTPTransferQueue
    @Published var localRoot: URL?
    @Published var direction = SFTPTransferBatch.Direction.upload
    @Published var includesHidden = false
    @Published var comparesContents = false
    @Published var deletesTargetOnly = false
    @Published var exclusions = ""
    @Published private(set) var plan: SFTPSyncPlan?
    @Published private(set) var isScanning = false
    @Published private(set) var message: String?
    @Published private(set) var executionError: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var access: SFTPSyncAccess?
    @Published private(set) var connectionEnded = false
    var canSubmit: Bool { !connectionEnded && session.acceptsNewOperations }

    func connectionChanged() {
        guard !session.acceptsNewOperations else { return }
        executionError = nil
        connectionEnded = true
        cancel()
        plan = nil
        message = L10n.tr("Terminal SSH is no longer available. Reconnect and open a new synchronization preview.")
    }

    init(session: SSHSession, remoteRoot: SFTPPath, queue: SFTPTransferQueue) {
        self.session = session; self.remoteRoot = remoteRoot; self.queue = queue
    }
    func chooseFolder() {
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel, surfaceID: session.surfaceID)
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.prompt = L10n.tr("Choose synchronization directory")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        access = SFTPSyncAccess(url)
        localRoot = url
        invalidate()
    }
    func invalidate() { cancel(); plan = nil; message = nil; executionError = nil }
    func cancel() { generation = UUID(); task?.cancel(); task = nil; isScanning = false }
    func preview() {
        invalidate()
        guard canSubmit else { connectionChanged(); return }
        guard let localRoot else { message = L10n.tr("Choose a local directory first."); return }
        let parsedExclusions: [String]
        do { parsedExclusions = try SFTPSyncOptions.parseExclusions(exclusions) } catch { message = error.localizedDescription; return }
        let generation = generation
        let options = SFTPSyncOptions(includesHidden: includesHidden,
            exclusions: parsedExclusions,
            comparesContents: comparesContents, deletesTargetOnly: deletesTargetOnly)
        let session = session, remoteRoot = remoteRoot, direction = direction, connect = queue.recursiveConnect
        isScanning = true
        let access = access
        task = Task { [weak self, access] in
            defer { withExtendedLifetime(access) {} }
            do {
                let client = try await connect(session)
                let plan: SFTPSyncPlan
                do {
                    plan = try await SFTPDirectorySyncPlanner().build(localRoot: localRoot, remoteRoot: remoteRoot,
                        direction: direction, options: options, session: session, client: client)
                    await client.close()
                } catch { await client.close(); throw error }
                guard let self, self.generation == generation, !Task.isCancelled, self.canSubmit else { return }
                self.plan = plan; self.isScanning = false; self.task = nil
                self.message = plan.hasConflicts ? L10n.tr("Resolve conflicts and preview again before running.") : L10n.tr("Preview ready. Review every change before running.")
            } catch {
                guard let self, self.generation == generation else { return }
                self.isScanning = false; self.task = nil
                self.message = error.localizedDescription
            }
        }
    }
    @discardableResult
    func execute(deletionConfirmed: Bool = false) -> Bool {
        executionError = nil
        guard canSubmit else { connectionChanged(); return false }
        guard let plan else { return false }
        do {
            _ = try queue.enqueueSynchronization(plan, deletionConfirmed: deletionConfirmed)
            self.plan = nil
            message = L10n.tr("Synchronization queued. Completed files remain if you cancel; cancellation does not undo changes.")
            return true
        } catch { executionError = error.localizedDescription; return false }
    }
    deinit {
        task?.cancel()
    }
}

#endif
