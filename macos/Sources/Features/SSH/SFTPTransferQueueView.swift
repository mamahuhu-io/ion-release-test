#if os(macOS)
import AppKit
import Combine
import SwiftUI

struct SFTPTransferQueueView: View {
    @ObservedObject var queue: SFTPTransferQueue
    let session: SSHSession?
    let surfaceID: UUID?
    @ObservedObject private var tabScope: SFTPTabTransferScope
    private let isTabScoped: Bool
    @ObservedObject private var sessions = SSHSessionManager.shared
    @State private var currentHostOnly: Bool
    @State private var filter = Filter.all
    @State private var expanded: Set<UUID> = []
    @State private var showUnchanged: Set<UUID> = []
    @State private var locations: Set<UUID> = []
    @State private var selected: Set<UUID> = []
    @State private var details: Set<UUID> = []

    private enum Filter: String, CaseIterable {
        case all = "All files", active = "Active", failed = "Failed", attention = "Needs attention"
        func matches(_ job: SFTPTransferJob) -> Bool {
            switch self {
            case .all: return true
            case .active: return job.state.isActive
            case .failed: return job.state == .failed
            case .attention: return [.failed, .uncertain, .awaitingOverwrite].contains(job.state) || job.resumeNeedsAttention || job.cleanupNeedsAttention
            }
        }
    }

    init(queue: SFTPTransferQueue, session: SSHSession?, surfaceID: UUID? = nil, tabScope: SFTPTabTransferScope? = nil) {
        self.queue = queue
        self.session = session
        self.surfaceID = surfaceID
        self.tabScope = tabScope ?? SFTPTabTransferScope()
        isTabScoped = tabScope != nil
        _currentHostOnly = State(initialValue: session != nil || surfaceID != nil || tabScope != nil)
    }

    private var scopedSessionIDs: Set<UUID> {
        if isTabScoped {
            return SFTPToolbarPresentation.ownedSessionIDs(surfaceIDs: tabScope.surfaceIDs, sessions: sessions.sessions, jobs: queue.jobs)
        }
        if surfaceID != nil { return SFTPToolbarPresentation.ownedSessionIDs(surfaceID: surfaceID, sessions: sessions.sessions, jobs: queue.jobs) }
        return Set(session.map { [$0.id] } ?? [])
    }
    private var scopedJobs: [SFTPTransferJob] {
        guard currentHostOnly else { return queue.jobs }
        let ids = scopedSessionIDs
        return queue.jobs.filter { ids.contains($0.session.id) }
    }
    private var summary: SFTPTransferMenuSummary {
        let ids = scopedSessionIDs
        let batches = queue.batches.filter { !currentHostOnly || ids.contains($0.sessionID) }
        return SFTPTransferMenuSummary(jobs: scopedJobs, batches: batches)
    }
    private var canClearFinished: Bool {
        let ids = scopedSessionIDs
        let protected = Set(queue.jobs.filter { $0.protectsHistory }.compactMap(\.batchID))
        if queue.batches.contains(where: {
            (!currentHostOnly || ids.contains($0.sessionID)) && !$0.scanState.isActive && !protected.contains($0.id)
        }) { return true }
        return scopedJobs.contains { $0.batchID == nil && !$0.protectsHistory }
    }
    private var cancellableIDs: Set<UUID> { Set(queue.jobs.filter(\.canCancel).map(\.id)) }
    private var selectedCancellableIDs: Set<UUID> {
        selected.intersection(Set(scopedJobs.filter(\.canCancel).map(\.id)))
    }
    private var visibleJobs: [SFTPTransferJob] { scopedJobs.filter(filter.matches) }
    private func visibleBatches(protected: Set<UUID>) -> [SFTPTransferBatch] {
        let ids = Set(visibleJobs.compactMap(\.batchID))
        let owned = scopedSessionIDs
        return queue.batches.filter { batch in
            guard !currentHostOnly || owned.contains(batch.sessionID) else { return false }
            return ids.contains(batch.id) || (batch.scanState.isActive && (filter == .all || filter == .active)) ||
                (batch.scanState == .failed && (filter == .all || filter == .attention))
        }.sorted {
            let first = protected.contains($0.id)
            let second = protected.contains($1.id)
            return first != second ? first : $0.createdAt > $1.createdAt
        }
    }
    private func currentSession(_ job: SFTPTransferJob) -> SSHSession? {
        sessions.sessions[job.session.id] ?? (queue !== SFTPTransferQueue.shared && session?.id == job.session.id ? session : nil)
    }
    private func currentSession(_ batch: SFTPTransferBatch) -> SSHSession? {
        sessions.sessions[batch.sessionID] ?? (queue !== SFTPTransferQueue.shared && session?.id == batch.sessionID ? session : nil)
    }

    var body: some View {
        let index = SFTPTransferBatchIndex(queue.jobs)
        let batches = visibleBatches(protected: index.protectedBatchIDs)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("Transfers")).font(.title2).fixedSize()
                Spacer()
                if isTabScoped {
                    Toggle(L10n.tr("This tab"), isOn: $currentHostOnly).toggleStyle(.checkbox)
                } else if surfaceID != nil {
                    Toggle(L10n.tr("This terminal"), isOn: $currentHostOnly).toggleStyle(.checkbox)
                } else if let session {
                    Toggle(L10n.tr("This connection · ") + session.alias, isOn: $currentHostOnly).toggleStyle(.checkbox)
                }
                Picker(L10n.tr("Show"), selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(width: 210)
            }.lineLimit(1).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(summary.text).foregroundColor(.secondary).lineLimit(1).help(summary.text)
                Spacer()
                Button(L10n.tr("Cancel selected")) { queue.cancel(ids: selectedCancellableIDs) }
                    .disabled(selectedCancellableIDs.isEmpty)
                Button(L10n.tr("Clear finished")) {
                    if currentHostOnly {
                        for id in scopedSessionIDs { queue.clearFinished(sessionID: id) }
                    } else { queue.clearFinished() }
                }
                    .disabled(!canClearFinished)
            }.fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("Cancel keeps completed files. Tasks continue when this window closes."))
                .font(.caption).foregroundColor(.secondary)
            SFTPConflictBanner(queue: queue, sessions: currentHostOnly ? scopedSessionIDs : nil)
            if let error = queue.managementError { SFTPInlineNotice(title: L10n.tr("Queue operation could not finish"), detail: error) }
            if visibleJobs.isEmpty && batches.isEmpty {
                Text(scopedJobs.isEmpty ? L10n.tr("No file tasks yet.") : L10n.tr("No tasks match this filter.")).foregroundColor(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(batches) { batch in batchRow(batch, children: index.jobs[batch.id] ?? []) }
                    ForEach(visibleJobs.filter { $0.batchID == nil }) { job in
                        jobRow(job)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(16)
        .background(SFTPConflictPresentation(queue: queue, sessions: currentHostOnly ? scopedSessionIDs : nil).frame(width: 0, height: 0))
        .onChange(of: cancellableIDs) { selected.formIntersection($0) }
    }

    private func batchRow(_ batch: SFTPTransferBatch, children: [SFTPTransferJob]) -> some View {
        let summary = SFTPBatchSummary(children)
        let displayed = SFTPBatchSummary.visibleJobs(children.filter(filter.matches), showUnchanged: showUnchanged.contains(batch.id))
        let files = SFTPBatchSummary.fileJobs(displayed)
        let skippedReports = displayed.filter(\.isSkippedSynchronizationReport)
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(batch.synchronizationMode.map { $0 + " · " } ?? "")\(batch.direction.rawValue) · \(batch.host)").font(.headline)
            SFTPPathLabel(title: L10n.tr("To"), path: batch.destinationDirectory)
            if let comparison = batch.comparison { Text(L10n.tr("Comparison: ") + comparison.rawValue).font(.caption).foregroundColor(.secondary) }
            DisclosureGroup(L10n.tr("Locations"), isExpanded: Binding(get: { locations.contains(batch.id) }, set: { value in
                if value { locations.insert(batch.id) } else { locations.remove(batch.id) }
            })) {
                SFTPPathLabel(title: L10n.tr("From"), path: batch.sourceDirectories.joined(separator: ", "))
                SFTPPathLabel(title: L10n.tr("To"), path: batch.destinationDirectory)
            }.font(.caption)
            Text(batch.synchronizationMode == nil ? summary.text : summary.synchronizationText).font(.caption).foregroundColor(.secondary)
            if let phase = summary.phaseDescription { Text(phase).font(.caption).foregroundColor(.secondary) }
            if batch.scanState.isActive {
                ProgressView(L10n.tr("\(batch.scanState.rawValue) · \(summary.count) items discovered")).controlSize(.small)
            } else if let total = summary.totalBytes {
                if total > 0 {
                    ProgressView(value: Double(summary.transferredBytes), total: Double(total))
                }
                Text(L10n.tr("Transferred: \(SFTPTransferMetrics.size(summary.transferredBytes)) / \(SFTPTransferMetrics.size(total))"))
                    .font(.caption)
            } else {
                Text(L10n.tr("Total size not yet known · \(summary.count) files accepted")).font(.caption)
            }
            if batch.scanState != .notRequired {
                Text(batch.scanState.rawValue).font(.caption)
                if let message = batch.scanMessage { Text(message).font(.caption).foregroundColor(.secondary).textSelection(.enabled) }
                if batch.scanState == .cancelled || batch.scanState == .failed {
                    Text(L10n.tr("Retry affects discovered items only. Select the source again to scan remaining items."))
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            if !batch.scanState.isActive, batch.scanState != .failed, batch.scanState != .cancelled,
               summary.isFinishedSuccessfully { Text(L10n.tr("Completed")).font(.caption) }
            if summary.active > 0 || batch.scanState.isActive || children.contains(where: { $0.canRetry }) {
                HStack {
                    Button(L10n.tr("Cancel batch")) { queue.cancelBatch(batch.id) }.disabled(summary.active == 0 && !batch.scanState.isActive)
                    Button(L10n.tr("Retry failed / cancelled")) {
                        if let current = currentSession(batch) { queue.retryBatch(batch.id, session: current) }
                    }.disabled(batch.scanState.isActive || !children.contains(where: { $0.canRetry }) || currentSession(batch)?.acceptsNewOperations != true)
                    if batch.synchronizationMode == nil {
                        Menu(L10n.tr("Conflicts: ") + batch.policy.rawValue) {
                            Button(L10n.tr("Ask for each file")) { apply(.ask, batch: batch) }
                            Button(L10n.tr("Skip all existing files")) { apply(.skip, batch: batch) }
                            Button(L10n.tr("Replace all existing files…")) { confirmBatchReplacement(batch) }
                        }.disabled(summary.active == 0 || currentSession(batch)?.acceptsNewOperations != true)
                    }
                }.font(.caption)
            }
            if batch.synchronizationMode != nil && summary.active > 0 {
                Text(L10n.tr("Replacements follow the confirmed preview. Changed files require a new preview.")).font(.caption).foregroundColor(.secondary)
            }
            if summary.conflicts > 0 { Text(L10n.tr("\(summary.conflicts) file(s) waiting for a conflict decision.")).font(.caption) }
            DisclosureGroup(batch.synchronizationMode == nil ? L10n.tr("Files") : L10n.tr("Files (\(files.count))"), isExpanded: Binding(get: { expanded.contains(batch.id) }, set: { value in
                if value { expanded.insert(batch.id) } else { expanded.remove(batch.id) }
            })) {
                if summary.unchanged + summary.kept > 0 && filter == .all {
                    Toggle(L10n.tr("Show unchanged and kept items (\(summary.unchanged + summary.kept))"), isOn: Binding(get: { showUnchanged.contains(batch.id) }, set: { value in
                        if value { showUnchanged.insert(batch.id) } else { showUnchanged.remove(batch.id) }
                    })).toggleStyle(.checkbox).font(.caption)
                }
                if files.isEmpty {
                    Text(L10n.tr("No changed items match this filter.")).font(.caption).foregroundColor(.secondary)
                }
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(files) { job in jobRow(job, batch: batch); Divider() }
                }.padding(.top, 6)
            }
            if !skippedReports.isEmpty {
                DisclosureGroup(L10n.tr("Skipped items (\(skippedReports.count))")) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(skippedReports) { job in jobRow(job, batch: batch); Divider() }
                    }.padding(.top, 6)
                }
            }
            Divider()
        }
    }

    private func apply(_ policy: SFTPTransferBatch.ConflictPolicy, batch: SFTPTransferBatch) {
        if let current = currentSession(batch) { queue.setPolicy(policy, batchID: batch.id, session: current) }
    }

    private func confirmBatchReplacement(_ batch: SFTPTransferBatch) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window)
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Replace existing files in this batch?")
        alert.informativeText = L10n.tr("Host: \(batch.host)\nDestination: \(batch.destinationDirectory)\nThis applies to conflicts still waiting or found later in this batch. Completed files are kept. Remote replacement requires atomic rename support. Retrying resets this choice.")
        alert.addButton(withTitle: L10n.tr("Replace in this batch"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { apply(.replace, batch: batch) }
    }

    private func confirmForgetCleanup(_ job: SFTPTransferJob, path: String) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window)
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("Remove partial cleanup record?")
        alert.informativeText = L10n.tr("The partial file will remain at:\n") + path + L10n.tr("\nCopy this path first if you need to remove it manually. This task will lose its cleanup retry action.")
        alert.addButton(withTitle: L10n.tr("Remove record")); alert.addButton(withTitle: L10n.tr("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { queue.forgetCleanup(job.id) }
    }

    private func jobRow(_ job: SFTPTransferJob, batch: SFTPTransferBatch? = nil) -> some View {
        let name = batch == nil ? job.displayTitle + ": " + job.operation.remotePath.displayName : job.compactName
        let expanded = details.contains(job.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if job.canCancel {
                    Toggle(L10n.tr("Select task for cancellation"), isOn: Binding(get: { selected.contains(job.id) }, set: { value in
                        if value { selected.insert(job.id) } else { selected.remove(job.id) }
                    })).labelsHidden().accessibilityLabel(L10n.tr("Select for cancellation: ") + job.operation.remotePath.displayName)
                        .help(L10n.tr("Select this task, then use Cancel selected to cancel it."))
                }
                Button {
                    if expanded { details.remove(job.id) } else { details.insert(job.id) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                }
                .buttonStyle(.plain)
                .accessibilityLabel((expanded ? L10n.tr("Hide details for ") : L10n.tr("Show details for ")) + name)
                .help(expanded ? L10n.tr("Hide file details") : L10n.tr("Show full paths and file details"))
                Text(name).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .help(job.operation.remotePath.displayName)
                Spacer(minLength: 8)
                Label(job.statusDescription, systemImage: statusSymbol(job))
                    .foregroundColor(statusColor(job)).fixedSize(horizontal: true, vertical: false)
            }.font(.caption)
            if batch == nil {
                Text(job.session.alias).font(.caption).foregroundColor(.secondary)
            }
            if job.state.isActive { jobProgress(job) }
            if [.paused, .pausing, .failed, .cancelled, .uncertain, .awaitingOverwrite, .skipped].contains(job.state),
               !job.isUnchanged, let message = job.message {
                if [.failed, .uncertain].contains(job.state) {
                    SFTPInlineNotice(title: job.state == .uncertain ? L10n.tr("Check destination before retrying") : L10n.tr("Transfer failed"), detail: message, color: job.state == .uncertain ? .orange : .red)
                } else {
                    Text(message).font(.caption).lineLimit(2).foregroundColor(statusColor(job)).help(message)
                }
            }
            if job.state == .paused || job.cleanupNeedsAttention, let path = job.partialPath {
                Text(L10n.tr("Retained partial data: at least \(SFTPTransferMetrics.size(job.partialBytes))")).font(.caption).help(path)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("Operation: ") + job.operation.title)
                    Text(L10n.tr("Remote: ") + job.operation.remotePath.displayName)
                    if let local = job.operation.localURL { Text(L10n.tr("Local: ") + local.path) }
                    if let message = job.message { Text(message) }
                    if !job.state.isActive { jobProgress(job) }
                }
                .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                .padding(.leading, 20)
            }
            if job.cleanupNeedsAttention, let path = job.partialPath {
                HStack {
                    Text(L10n.tr("Partial cleanup needs attention.")).foregroundColor(.orange)
                    Button(L10n.tr("Retry cleanup")) { if let current = currentSession(job) { queue.retryCleanup(job.id, session: current) } }
                        .disabled(job.state.isActive || currentSession(job)?.acceptsNewOperations != true)
                    Button(L10n.tr("Copy partial path")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
                    Button(L10n.tr("Remove record…")) { confirmForgetCleanup(job, path: path) }.disabled(job.state.isActive)
                }.font(.caption)
                if currentSession(job)?.acceptsNewOperations != true {
                    Text(L10n.tr("Original SSH connection unavailable. Copy the path for manual cleanup.")).font(.caption).foregroundColor(.secondary)
                }
            }
            if job.state.isActive || job.canRetry || job.state == .uncertain {
                HStack {
                    if job.canPause { Button(L10n.tr("Pause")) { queue.pause(job.id) } }
                    if job.state == .paused {
                        Button(L10n.tr("Resume")) { if let current = currentSession(job) { queue.resume(job.id, session: current) } }
                            .disabled(job.resumeBlocked || currentSession(job)?.acceptsNewOperations != true)
                        Button(L10n.tr("Restart…")) { confirmRestart(job) }.disabled(currentSession(job)?.acceptsNewOperations != true)
                    }
                    if job.state.isActive {
                        Button(job.state == .awaitingOverwrite ? L10n.tr("Skip") : L10n.tr("Cancel")) { job.state == .awaitingOverwrite ? queue.skip(job.id) : queue.cancel(job.id) }
                            .disabled(job.state == .cancelling)
                    }
                    if job.state == .awaitingOverwrite {
                        Button(L10n.tr("Replace…")) { confirmReplacement(job) }.disabled(currentSession(job)?.acceptsNewOperations != true)
                    }
                    if job.canRetry {
                        Button(L10n.tr("Retry")) { if let current = currentSession(job) { queue.retry(job.id, session: current) } }.disabled(currentSession(job)?.acceptsNewOperations != true)
                    }
                    if job.state == .uncertain {
                        Button(L10n.tr("Verified…")) { acknowledge(job) }
                    }
                }.font(.caption)
            }
        }
    }

    @ViewBuilder
    private func jobProgress(_ job: SFTPTransferJob) -> some View {
        if job.state == .queued {
            Text(L10n.tr("Waiting for an available transfer slot.")).font(.caption).foregroundColor(.secondary)
        } else if job.state == .cancelling && job.progress == nil {
            Text(job.cleanupRestarting ? L10n.tr("Waiting to check partial data before restarting…") : L10n.tr("Waiting to check partial data…"))
                .font(.caption).foregroundColor(.secondary)
        } else if let progress = job.progress, let verification = progress.verification, job.state.isActive {
            if verification.totalBytes > 0 {
                ProgressView(value: Double(min(verification.bytesRead, verification.totalBytes)), total: Double(verification.totalBytes))
            }
            HStack {
                Text(L10n.tr("Checked \(SFTPTransferMetrics.size(verification.bytesRead)) / \(SFTPTransferMetrics.size(verification.totalBytes))"))
                Spacer()
                Text(L10n.tr("Transferred: ") + SFTPTransferMetrics.size(progress.bytesTransferred))
            }.font(.caption2).foregroundColor(.secondary)
        } else if let progress = job.progress {
            if progress.phase == .verifying && job.state == .running { ProgressView(L10n.tr("Verifying contents…")).controlSize(.small) }
            if let total = progress.totalBytes, total > 0 {
                ProgressView(value: Double(min(progress.bytesTransferred, total)), total: Double(total))
                Text("\(SFTPTransferMetrics.size(progress.bytesTransferred)) / \(SFTPTransferMetrics.size(total))").font(.caption2)
            } else {
                if job.state == .running { ProgressView().controlSize(.small) }
                Text(progress.totalBytes == 0 ? L10n.tr("Empty file · 0 B") : SFTPTransferMetrics.size(progress.bytesTransferred)).font(.caption2)
            }
            if job.state == .running, case .transferring = progress.phase,
               let speed = job.metrics.bytesPerSecond {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if job.metrics.isCurrent(at: ProcessInfo.processInfo.systemUptime) {
                        VStack(alignment: .leading) {
                            Text(L10n.tr("\(SFTPTransferMetrics.size(UInt64(min(speed, Double(Int64.max))))) / s")).font(.caption2)
                            if let remaining = job.metrics.secondsRemaining {
                                Text(SFTPTransferMetrics.remaining(remaining)).font(.caption2)
                            }
                        }
                    } else {
                        Text(L10n.tr("Waiting for transfer data…")).font(.caption2)
                    }
                }
            }
        }
    }

    private func statusSymbol(_ job: SFTPTransferJob) -> String {
        if job.isUnchanged { return "equal.circle" }
        if job.isKept { return "archivebox" }
        switch job.state {
        case .completed: return "checkmark.circle"
        case .failed: return "xmark.circle"
        case .uncertain, .awaitingOverwrite: return "exclamationmark.triangle"
        case .cancelled, .cancelling: return "stop.circle"
        case .paused: return "pause.circle"
        case .pausing: return "pause.circle.dotted"
        case .running: return "arrow.up.arrow.down"
        case .queued: return "clock"
        case .skipped: return "forward.end"
        case .verified: return "checkmark.seal"
        }
    }

    private func statusColor(_ job: SFTPTransferJob) -> Color {
        switch job.state {
        case .failed: return .red
        case .uncertain, .awaitingOverwrite: return .orange
        case .completed, .verified: return .green
        default: return .secondary
        }
    }

    private func confirmRestart(_ job: SFTPTransferJob) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window); alert.messageText = L10n.tr("Restart this file from the beginning?")
        alert.informativeText = L10n.tr("The retained partial file will be checked and removed first. Host: ") + job.session.alias + L10n.tr("\nTarget: ") + job.operation.remotePath.displayName + L10n.tr("\nReplacement requires fresh confirmation.")
        alert.addButton(withTitle: L10n.tr("Restart")); alert.addButton(withTitle: L10n.tr("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn, let current = currentSession(job) { queue.restart(job.id, session: current) }
    }

    private func acknowledge(_ job: SFTPTransferJob) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window)
        alert.messageText = L10n.tr("Remove verification reminder?")
        alert.informativeText = L10n.tr("Host: \(job.session.alias)\nPath: \(job.operation.remotePath.displayName)\nCheck the destination first. This only removes the task record and does not retry or modify any file.")
        alert.addButton(withTitle: L10n.tr("I checked the destination"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { queue.acknowledgeUncertain(job.id) }
    }

    private func confirmReplacement(_ job: SFTPTransferJob) {
        SFTPConflictPresenter.forQueue(queue).show(job: job)
    }

}

/// One reusable window per queue; hiding it never changes the transfer lifecycle.
@MainActor
final class SFTPTransferWindowController: NSWindowController, NSWindowDelegate {
    private static var controllers: [ObjectIdentifier: SFTPTransferWindowController] = [:]
    private let hosting: NSHostingController<AnyView>

    private init(queue: SFTPTransferQueue, session: SSHSession?, surfaceID: UUID?, tabScope: SFTPTabTransferScope?) {
        hosting = NSHostingController(rootView: AnyView(SFTPTransferQueueView(queue: queue, session: session, surfaceID: surfaceID, tabScope: tabScope).id(tabScope?.id.uuidString ?? surfaceID?.uuidString ?? session?.id.uuidString ?? "all")))
        // AppKit owns the window size. Intrinsic SwiftUI content must not shrink it on reopening.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.tr("File transfers")
        window.setContentSize(NSSize(width: 840, height: 600))
        window.contentMinSize = NSSize(width: 600, height: 380)
        SFTPWindowChrome.apply(to: window, role: .transfers)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    static func show(queue: SFTPTransferQueue, session: SSHSession?, surfaceID: UUID? = nil, tabScope: SFTPTabTransferScope? = nil) {
        let key = ObjectIdentifier(queue)
        let controller = controllers[key] ?? SFTPTransferWindowController(queue: queue, session: session, surfaceID: surfaceID, tabScope: tabScope)
        controllers[key] = controller
        if let window = controller.window { WindowAppearanceCoordinator.shared.bind(window, surfaceID: surfaceID ?? session?.surfaceID) }
        controller.hosting.rootView = AnyView(SFTPTransferQueueView(queue: queue, session: session, surfaceID: surfaceID, tabScope: tabScope).id(tabScope?.id.uuidString ?? surfaceID?.uuidString ?? session?.id.uuidString ?? "all"))
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.orderOut(nil); return false }
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }
}

struct SFTPTransferSummaryView: View {
    @ObservedObject var queue: SFTPTransferQueue
    let session: SSHSession?
    var refresh: (() -> Void)?
    private var jobs: [SFTPTransferJob] { session.map { queue.jobs(for: $0.id) } ?? queue.jobs }

    private var scanCount: Int {
        queue.batches.filter { $0.scanState.isActive && (session == nil || $0.sessionID == session?.id) }.count
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SFTPConflictBanner(queue: queue, sessions: session.map { [$0.id] })
            Button { SFTPTransferWindowController.show(queue: queue, session: session) } label: {
                Label(L10n.tr("File tasks · ") + (scanCount > 0 ? L10n.tr("\(scanCount) scanning · ") : "") + SFTPTaskSummary(jobs).text, systemImage: "arrow.up.arrow.down")
                    .font(.caption).lineLimit(2)
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("Open the transfer window to manage batches, cancel tasks, or resolve conflicts."))
        }.background(SFTPConflictPresentation(queue: queue, sessions: session.map { [$0.id] }).frame(width: 0, height: 0))
    }
}
/// Reused by the terminal and standalone visual checks; no transfer lifetime belongs to this view.
struct SFTPTerminalToolbarView: View {
    let presentation: SFTPToolbarPresentation
    let showTransfers: () -> Void
    let toggleFiles: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            if presentation.showsTransfers {
                Button(action: showTransfers) {
                    HStack(spacing: 4) {
                        Image(systemName: presentation.summary.attentionCount > 0 ? "exclamationmark.triangle" : "arrow.up.arrow.down")
                            .frame(width: 16)
                        Text(presentation.badgeText).monospacedDigit().frame(width: 24, alignment: .trailing)
                    }.frame(width: 48, height: 24)
                }
                .buttonStyle(.borderless)
                .help(presentation.transferTitle)
                .accessibilityLabel(presentation.transferTitle)
            }
            Button(action: toggleFiles) {
                Image(systemName: "sidebar.right")
                    .frame(width: 28, height: 24)
                    .background(presentation.panelVisible ? Color.primary.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.borderless)
            .disabled(!presentation.canToggleFiles)
            .help(presentation.panelVisible ? L10n.tr("Hide remote files (⌘⇧B). Transfers continue.") : presentation.canOpenFiles ? L10n.tr("Show remote files for the selected terminal (⌘⇧B)") : L10n.tr("Connect SSH successfully in the selected terminal to open remote files."))
            .accessibilityLabel(presentation.panelVisible ? L10n.tr("Hide remote files") : L10n.tr("Show remote files"))
            .accessibilityValue(presentation.panelVisible ? L10n.tr("Expanded") : L10n.tr("Collapsed"))
        }
        .font(.system(size: 12))
    }
}

/// Global transfer access and attention badges remain available without terminal chrome.
@MainActor
final class SFTPTransferMenuController: NSObject {
    private let queue: SFTPTransferQueue
    private var observation: AnyCancellable?
    init(queue: SFTPTransferQueue, mainMenu: NSMenu, index: Int) {
        self.queue = queue
        super.init()
        let root = NSMenuItem(title: L10n.tr("Transfers"), action: nil, keyEquivalent: "")
        let menu = NSMenu(title: L10n.tr("Transfers"))
        root.submenu = menu
        let open = NSMenuItem(title: L10n.tr("Show Transfers…"), action: #selector(showTransfers(_:)), keyEquivalent: "")
        open.target = self
        open.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
        menu.addItem(open)
        menu.addItem(.separator())
        let status = NSMenuItem(title: L10n.tr("No active transfers"), action: nil, keyEquivalent: "")
        let attention = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        menu.addItem(status)
        menu.addItem(attention)
        mainMenu.insertItem(root, at: index)
        observation = queue.$jobs.combineLatest(queue.$batches)
            .map { SFTPTransferMenuSummary(jobs: $0, batches: $1) }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { summary in
                root.title = summary.menuTitle
                menu.title = summary.menuTitle
                status.title = summary.status
                attention.title = L10n.tr("\(summary.attentionCount) need attention")
                attention.isHidden = summary.attentionCount == 0
                open.toolTip = L10n.tr("View all connections, history, and results that need attention.")
            }
    }
    @objc private func showTransfers(_ sender: Any?) {
        SFTPTransferWindowController.show(queue: queue, session: nil)
    }
}
#endif
