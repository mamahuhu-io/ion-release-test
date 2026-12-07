#if os(macOS)
import AppKit
import Combine
import SwiftUI

struct SFTPConflictBanner: View {
    @ObservedObject var queue: SFTPTransferQueue
    var sessions: Set<UUID>?
    var body: some View {
        let count = queue.conflictDecisions.waiting(in: sessions).count
        if count > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Label(L10n.tr("\(count) file(s) need a conflict decision"), systemImage: "exclamationmark.triangle")
                Button(L10n.tr("Resolve now…")) { SFTPConflictPresenter.forQueue(queue).show(in: sessions) }
            }.font(.caption).foregroundColor(.orange)
        }
    }
}

/// The anchor limits automatic prompts to a visible, foreground window showing the relevant queue.
struct SFTPConflictPresentation: NSViewRepresentable {
    let queue: SFTPTransferQueue
    var sessions: Set<UUID>?
    func makeNSView(context: Context) -> SFTPConflictAnchor {
        SFTPConflictAnchor(presenter: .forQueue(queue), sessions: sessions)
    }
    func updateNSView(_ view: SFTPConflictAnchor, context: Context) {
        view.sessions = sessions; view.presenter.refresh()
    }
    static func dismantleNSView(_ view: SFTPConflictAnchor, coordinator: ()) { view.presenter.remove(view) }
}

@MainActor
final class SFTPConflictAnchor: NSView {
    let presenter: SFTPConflictPresenter
    var sessions: Set<UUID>?
    init(presenter: SFTPConflictPresenter, sessions: Set<UUID>?) {
        self.presenter = presenter; self.sessions = sessions
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); presenter.add(self) }
    var canPresent: Bool { window?.isVisible == true && window?.isMiniaturized == false && !NSApp.isHidden && !isHiddenOrHasHiddenAncestor }
    func owns(_ job: SFTPTransferJob) -> Bool { sessions == nil || sessions!.contains(job.session.id) }
}

@MainActor
final class SFTPConflictPresenter: NSObject, NSWindowDelegate {
    private static var presenters: [ObjectIdentifier: SFTPConflictPresenter] = [:]
    static func forQueue(_ queue: SFTPTransferQueue) -> SFTPConflictPresenter {
        let key = ObjectIdentifier(queue)
        if let presenter = presenters[key] { return presenter }
        let presenter = SFTPConflictPresenter(queue: queue); presenters[key] = presenter
        return presenter
    }
    private final class WeakAnchor {
        weak var value: SFTPConflictAnchor?
        init(_ value: SFTPConflictAnchor) { self.value = value }
    }
    private let queue: SFTPTransferQueue
    private var subscriptions: Set<AnyCancellable> = []
    private var anchors: [ObjectIdentifier: WeakAnchor] = [:]
    private weak var owner: SFTPConflictAnchor?
    private var sheet: NSWindow?
    private var current: SFTPTransferJob?
    private var refreshScheduled = false
    private init(queue: SFTPTransferQueue) {
        self.queue = queue
        super.init()
        queue.$jobs.sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification, NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification, NSWindow.didChangeOcclusionStateNotification, NSApplication.didHideNotification] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        }
    }
    func add(_ anchor: SFTPConflictAnchor) { anchors[ObjectIdentifier(anchor)] = WeakAnchor(anchor); refresh() }
    func remove(_ anchor: SFTPConflictAnchor) {
        anchors.removeValue(forKey: ObjectIdentifier(anchor))
        if owner === anchor, let current { queue.conflictDecisions.deferPresentation(current); dismiss() }
    }
    func refresh() {
        guard !refreshScheduled else { return }; refreshScheduled = true
        // Published values arrive before the queue mutation; evaluate on the next main-loop pass.
        DispatchQueue.main.async { [weak self] in self?.refreshScheduled = false; self?.evaluate() }
    }
    private func evaluate() {
        anchors = anchors.filter { $0.value.value != nil }
        if let current {
            if !queue.conflictDecisions.isCurrent(current) { dismiss(); refresh() } else if owner?.canPresent != true || owner?.owns(current) != true {
                queue.conflictDecisions.deferPresentation(current); dismiss()
            }
            return
        }
        guard NSApp.isActive else { return }
        for anchor in anchors.values.compactMap(\.value) where anchor.canPresent && anchor.window?.isKeyWindow == true && anchor.window?.attachedSheet == nil {
            if let job = queue.conflictDecisions.next(in: anchor.sessions) { present(job, on: anchor); return }
        }
    }
    func show(in sessions: Set<UUID>?) {
        queue.conflictDecisions.activate(in: sessions)
        if let sheet { sheet.sheetParent?.makeKeyAndOrderFront(nil); sheet.makeKeyAndOrderFront(nil); return }
        for anchor in anchors.values.compactMap(\.value).sorted(by: { $0.window?.isKeyWindow == true && $1.window?.isKeyWindow != true }) where anchor.canPresent && anchor.window?.attachedSheet == nil {
            if let job = queue.conflictDecisions.next(in: sessions, automatically: false), anchor.owns(job) { present(job, on: anchor); return }
        }
    }
    func show(job: SFTPTransferJob) {
        guard queue.conflictDecisions.isCurrent(job) else { return }
        if let sheet { sheet.sheetParent?.makeKeyAndOrderFront(nil); sheet.makeKeyAndOrderFront(nil); return }
        queue.conflictDecisions.activate(in: [job.session.id])
        for anchor in anchors.values.compactMap(\.value).sorted(by: { $0.window?.isKeyWindow == true && $1.window?.isKeyWindow != true }) where anchor.canPresent && anchor.owns(job) && anchor.window?.attachedSheet == nil {
            present(job, on: anchor); return
        }
    }
    private func present(_ job: SFTPTransferJob, on anchor: SFTPConflictAnchor) {
        guard let parent = anchor.window else { return }
        current = job; owner = anchor
        let view = SFTPConflictSheet(queue: queue, job: job) { [weak self] choice, batch in
            guard let self else { return }
            _ = self.queue.conflictDecisions.choose(choice, for: job, applyToBatch: batch)
            self.dismiss(); self.refresh()
        }
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        let sheet = NSWindow(contentViewController: controller)
        sheet.title = L10n.tr("File already exists")
        sheet.setContentSize(NSSize(width: 560, height: 490))
        sheet.contentMinSize = NSSize(width: 560, height: 490)
        sheet.contentMaxSize = NSSize(width: 560, height: 490)
        SFTPWindowChrome.apply(to: sheet, role: .confirmation)
        sheet.isReleasedWhenClosed = false; sheet.delegate = self
        self.sheet = sheet
        WindowAppearanceCoordinator.shared.bind(sheet, source: parent)
        parent.beginSheet(sheet)
    }
    private func dismiss() {
        let old = sheet
        sheet = nil; current = nil; owner = nil
        if let old { old.sheetParent?.endSheet(old); old.orderOut(nil) }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let current { queue.conflictDecisions.deferPresentation(current) }
        dismiss(); return false
    }
}

private struct SFTPConflictSheet: View {
    @ObservedObject var queue: SFTPTransferQueue
    let job: SFTPTransferJob
    let decide: (SFTPConflictDecisions.Choice, Bool) -> Void
    @State private var applyToBatch = false
    private var isUpload: Bool { if case .upload = job.operation { return true }; return false }
    private var canReplace: Bool { job.session.acceptsNewOperations && job.conflictDetails?.allowsReplacement != false }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("The destination already contains this name")).font(.headline)
            Text(isUpload ? String(job.operation.remotePath.displayName.split(separator: "/").last ?? "") : job.operation.localURL?.lastPathComponent ?? job.operation.remotePath.displayName).font(.title3).textSelection(.enabled)
            Text(isUpload ? L10n.tr("Upload · Local → Remote · \(job.session.alias)") : L10n.tr("Download · Remote → Local · \(job.session.alias)"))
                .font(.subheadline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    metadata(isUpload ? L10n.tr("Local source") : L10n.tr("Remote source"), job.conflictDetails?.source)
                    metadata(isUpload ? L10n.tr("Existing remote target") : L10n.tr("Existing local target"), job.conflictDetails?.target)
                    Text(L10n.tr("Size and dates do not prove that file contents match.")).font(.caption).foregroundColor(.secondary)
                    DisclosureGroup(L10n.tr("Full paths")) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("Local: ") + (job.operation.localURL?.path ?? L10n.tr("Unavailable")))
                            Text(L10n.tr("Remote: ") + job.operation.remotePath.displayName)
                        }.font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let batch = queue.batches.first(where: { $0.id == job.batchID }) {
                        let count = queue.conflictDecisions.waiting().filter { $0.batchID == batch.id }.count
                        Text(L10n.tr("\(count) conflict(s) waiting in this batch") + (batch.scanState.isActive ? L10n.tr(" · Still scanning; more may be found.") : ""))
                            .font(.caption).foregroundColor(.secondary)
                    }
                    if job.conflictDetails?.allowsReplacement == false {
                        Text(L10n.tr("A directory or symbolic link cannot be replaced here. Skip this item and inspect the destination.")).font(.caption).foregroundColor(.orange)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if queue.conflictDecisions.canApplyToBatch(job) {
                Toggle(L10n.tr("Use this choice for remaining conflicts in this batch"), isOn: $applyToBatch).toggleStyle(.checkbox)
                if applyToBatch { Text(L10n.tr("Includes conflicts waiting now and found later in this batch only.")).font(.caption).foregroundColor(.secondary) }
            } else if job.partialPath != nil {
                Text(L10n.tr("Resuming a paused file requires an individual replacement decision.")).font(.caption).foregroundColor(.secondary)
            }
            Text(L10n.tr("Later keeps this item waiting. Other files can continue.")).font(.caption).foregroundColor(.secondary)
            HStack {
                Button(L10n.tr("Later")) { decide(.later, false) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(applyToBatch ? L10n.tr("Skip all in this batch") : L10n.tr("Skip this file")) { decide(.skip, applyToBatch) }
                Button(applyToBatch ? L10n.tr("Replace all in this batch") : isUpload ? L10n.tr("Replace remote file") : L10n.tr("Replace local file")) { decide(.replace, applyToBatch) }
                    .disabled(!canReplace)
            }.controlSize(.regular)
        }.padding(20).frame(width: 560, height: 490)
    }
    private func metadata(_ title: String, _ value: SFTPAttributes?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            let size = value?.size.map(SFTPTransferMetrics.size) ?? L10n.tr("Size unavailable")
            let date = value?.times.map { Date(timeIntervalSince1970: TimeInterval($0.modification)).formatted(date: .abbreviated, time: .standard) } ?? L10n.tr("Date unavailable")
            Text(size + " · " + date).foregroundColor(.secondary)
        }.font(.caption)
    }
}
#endif
