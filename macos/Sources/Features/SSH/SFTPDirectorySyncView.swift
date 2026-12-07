#if os(macOS)
import AppKit
import SwiftUI

private struct SFTPSyncControlsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct SFTPDirectorySyncView: View {
    @ObservedObject var model: SFTPDirectorySyncModel
    @State private var previewFilter = SFTPSyncPreviewFilter()
    @State private var controlsHeight: CGFloat = .infinity
    @State private var showsMoreOptions = false
    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    controls.background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: SFTPSyncControlsHeight.self, value: proxy.size.height)
                        }
                    }
                }
                .frame(height: SFTPWindowChrome.syncControlsHeight(measured: controlsHeight, available: geometry.size.height))
                .onPreferenceChange(SFTPSyncControlsHeight.self) { controlsHeight = $0 }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    previewControls
                    previewList.frame(minHeight: 140)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .layoutPriority(1)
                Divider()
                actionBar.fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .onReceive(SSHSessionManager.shared.$sessions) { _ in model.connectionChanged() }
        .onChange(of: model.direction) { _ in model.invalidate() }
        .onChange(of: model.includesHidden) { _ in model.invalidate() }
        .onChange(of: model.comparesContents) { _ in model.invalidate() }
        .onChange(of: model.deletesTargetOnly) { _ in model.invalidate(); previewFilter.deletionsOnly = false }
        .onChange(of: model.exclusions) { _ in model.invalidate() }
        .onChange(of: model.plan?.id) { _ in previewFilter.deletionsOnly = false }
    }

    private var optionsSummary: String {
        let count = try? SFTPSyncOptions.parseExclusions(model.exclusions).count
        let exclusions = count.map { $0 == 0 ? L10n.tr("No excluded paths") : L10n.tr("\($0) excluded paths") } ?? L10n.tr("Review exclusion rules")
        return [model.includesHidden ? L10n.tr("Hidden files included") : L10n.tr("Hidden files excluded"),
                model.comparesContents ? L10n.tr("File contents") : L10n.tr("Size and date"), exclusions].joined(separator: " · ")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("Directory synchronization")).font(.headline)
                    .help(L10n.tr("Copies directory contents without following symbolic links. Terminal directory changes do not change these roots."))
                Spacer()
                Label(model.session.alias, systemImage: "network").font(.caption).foregroundColor(.secondary)
                    .lineLimit(1).help(L10n.tr("SSH connection: ") + model.session.alias)
            }
            Picker(L10n.tr("Direction"), selection: $model.direction) {
                Text(L10n.tr("Local → Remote")).tag(SFTPTransferBatch.Direction.upload)
                Text(L10n.tr("Remote → Local")).tag(SFTPTransferBatch.Direction.download)
            }.pickerStyle(.segmented).frame(maxWidth: 340)
            VStack(alignment: .leading, spacing: 6) {
                if model.direction == .upload {
                    directoryRow(local: true, source: true)
                    directoryRow(local: false, source: false)
                } else {
                    directoryRow(local: false, source: true)
                    directoryRow(local: true, source: false)
                }
            }
            DisclosureGroup(isExpanded: $showsMoreOptions) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(L10n.tr("Include hidden files"), isOn: $model.includesHidden)
                    HStack(spacing: 6) {
                        Toggle(L10n.tr("Compare file contents (SHA-256)"), isOn: $model.comparesContents).fixedSize()
                        SFTPSyncOptionHelp(title: L10n.tr("Compare file contents (SHA-256)"),
                            message: L10n.tr("Compares file contents instead of size and date. This is more accurate but reads compared files on both sides, adding network traffic and time."))
                    }
                    HStack(spacing: 6) {
                        Toggle(L10n.tr("Mirror target: delete target-only items"), isOn: $model.deletesTargetOnly).fixedSize()
                        SFTPSyncOptionHelp(title: L10n.tr("Mirror target"),
                            message: L10n.tr("Deletes files and directories in the target that are absent from the source. Deletions cannot be undone and require a separate confirmation before running. Default synchronization keeps target-only items."))
                        if model.deletesTargetOnly {
                            Text(L10n.tr("Deletes target-only items")).font(.caption).foregroundColor(.orange)
                                .lineLimit(1).help(L10n.tr("Mirror is on. Target-only items may be permanently deleted after separate confirmation."))
                        }
                    }
                    HStack {
                        Text(L10n.tr("Exclude relative paths")).font(.caption)
                        TextField("cache; build/output", text: $model.exclusions)
                            .font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                            .accessibilityLabel(L10n.tr("Excluded relative paths"))
                            .help(L10n.tr("Separate paths with semicolons (;). Quote a path containing a semicolon. Double a quote inside a quoted path. No wildcard patterns."))
                    }
                }.padding(.top, 6)
            } label: {
                HStack {
                    Text(L10n.tr("More options"))
                    if model.deletesTargetOnly {
                        Text(L10n.tr("Mirror on")).font(.caption).foregroundColor(.orange).fixedSize()
                    }
                    Text(optionsSummary).font(.caption).foregroundColor(.secondary).lineLimit(1).help(optionsSummary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func directoryRow(local: Bool, source: Bool) -> some View {
        let path: String? = local ? model.localRoot?.path : model.remoteRoot.displayName
        let title = (source ? L10n.tr("Source") : L10n.tr("Target")) + (local ? L10n.tr(" · Local") : L10n.tr(" · Remote"))
        return HStack(spacing: 8) {
            Text(title).font(.caption).foregroundColor(.secondary).frame(width: 112, alignment: .leading)
            Text(path ?? L10n.tr("Choose a directory")).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                .help(path ?? L10n.tr("Choose the local synchronization directory."))
            Button {
                if let path { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string) }
            } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).disabled(path == nil)
                .accessibilityLabel(local ? L10n.tr("Copy local directory path") : L10n.tr("Copy remote directory path"))
                .help(L10n.tr("Copy full path"))
            if local {
                Button(path == nil ? L10n.tr("Choose…") : L10n.tr("Change…")) { model.chooseFolder() }.frame(width: 84)
            } else { Color.clear.frame(width: 84, height: 1) }
        }
    }

    @ViewBuilder
    private var previewControls: some View {
        if let plan = model.plan {
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.previewSummary + " · " + (plan.options.comparesContents ? L10n.tr("Comparison: SHA-256 contents") : L10n.tr("Comparison: size and date (contents not verified)")))
                    .font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                HStack {
                    SFTPListSearchField(L10n.tr("Filter relative paths in this preview"), query: $previewFilter.searchQuery)
                    Toggle(L10n.tr("Show differences only"), isOn: $previewFilter.differencesOnly).fixedSize()
                    if plan.deletionCount > 0 {
                        Toggle(L10n.tr("Deletions only (\(plan.deletionCount))"), isOn: $previewFilter.deletionsOnly)
                            .fixedSize().help(L10n.tr("Conflicts remain visible because they block execution."))
                    }
                }.font(.caption)
                Text(L10n.tr("Showing \(previewFilter.visibleItems(plan.items).count) of \(previewFilter.eligibleItems(plan.items).count) items"))
                    .font(.caption).foregroundColor(.secondary)
                    .help(L10n.tr("Skipped items are grouped separately below the main list. Filters do not change what will run."))
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.executionError {
                SFTPInlineNotice(title: L10n.tr("Synchronization did not start"), detail: error)
            }
            if let plan = model.plan {
                let visibleItems = previewFilter.visibleItems(plan.items)
                let hiddenChanges = plan.items.filter(\.transfers).count - visibleItems.filter(\.transfers).count
                let hiddenConflicts = plan.conflictCount - visibleItems.filter { $0.action == .conflict }.count
                if plan.hasConflicts {
                    Text(L10n.tr("\(plan.conflictCount) conflict(s) block synchronization. Resolve them and preview again."))
                        .font(.caption).foregroundColor(.red)
                    if hiddenConflicts > 0 {
                        HStack {
                            Text(L10n.tr("\(hiddenConflicts) conflict(s) hidden by the path filter.")).foregroundColor(.red)
                            Button(L10n.tr("Clear path filter to review conflicts")) { previewFilter.searchQuery = "" }
                        }.font(.caption)
                    }
                } else if plan.changeCount == 0 {
                    Text(plan.noChangesDescription).font(.caption).foregroundColor(.secondary)
                }
                if plan.changeCount > 0 {
                    Text(hiddenChanges > 0 ? L10n.tr("Run includes all \(plan.changeCount) changes · \(hiddenChanges) hidden by filters") :
                         L10n.tr("Run includes all \(plan.changeCount) changes"))
                        .font(.caption).foregroundColor(hiddenChanges > 0 ? .orange : .secondary)
                        .help(L10n.tr("Filters affect display only. Review the full plan before running."))
                }
            } else if let message = model.message {
                Text(message).font(.caption).lineLimit(2).help(message).textSelection(.enabled)
            }
            HStack {
                Button(L10n.tr("Preview differences")) { model.preview() }.disabled(!model.canSubmit || model.localRoot == nil || model.isScanning)
                if model.isScanning { ProgressView().controlSize(.small); Button(L10n.tr("Cancel scan")) { model.cancel() } }
                Spacer()
                Button(model.plan.map { L10n.tr("Run \($0.changeCount) changes…") } ?? L10n.tr("Run changes…")) {
                    if let plan = model.plan { confirmExecution(plan) }
                }.disabled(!model.canSubmit || model.isScanning || model.plan == nil || model.plan?.hasConflicts == true || model.plan?.changeCount == 0)
            }
        }
    }

    private var previewList: some View {
        let items = model.plan?.items ?? []
        let visibleItems = previewFilter.visibleItems(items)
        let skippedItems = previewFilter.visibleSkippedItems(items)
        return List {
            if let plan = model.plan {
                ForEach(visibleItems) { item in previewRow(item) }
                if !previewFilter.deletionsOnly && !plan.skippedItems.isEmpty {
                    DisclosureGroup(L10n.tr("Skipped items (\(skippedItems.count) of \(plan.skippedItems.count))")) {
                        ForEach(skippedItems) { item in previewRow(item) }
                        if skippedItems.isEmpty {
                            Text(L10n.tr("No matching skipped items.")).foregroundColor(.secondary)
                        }
                    }.id(plan.id)
                }
                if visibleItems.isEmpty {
                    Text(previewFilter.searchQuery.isEmpty ? L10n.tr("No items match the current filters.") : L10n.tr("No matching paths in the main list."))
                        .foregroundColor(.secondary)
                }
            }
        }.accessibilityLabel(L10n.tr("Synchronization differences"))
    }
    private func previewRow(_ item: SFTPSyncItem) -> some View {
        let requiresAttention = item.action == .conflict || item.action == .delete
        let unchanged = item.reportKind == .unchanged
        let name = item.relativePath.isEmpty ? "/" : item.relativePath
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(item.displayAction).font(.caption).frame(width: 76, alignment: .leading)
                    .foregroundColor(requiresAttention ? .red : item.action == .skip || item.action == .keep ? .secondary : .primary)
                Text(name).lineLimit(1).truncationMode(.middle).help(name).layoutPriority(1)
                Spacer(minLength: 8)
                if let plan = model.plan, SFTPTextPreviewRequest.canCompare(item) {
                    Button(SFTPTextPreviewRequest.presentation(for: item).actionTitle) {
                        if let request = try? SFTPTextPreviewRequest.comparing(item, plan: plan) {
                            SFTPTextPreviewWindowController.show(request: request, queue: model.queue)
                        }
                    }.buttonStyle(.borderless).controlSize(.small).fixedSize().disabled(!model.canSubmit)
                }
            }
            if requiresAttention || item.action == .skip || (item.action == .keep && !unchanged) {
                Text(item.reason).font(.caption).foregroundColor(requiresAttention ? .red : .secondary)
                    .textSelection(.enabled).padding(.leading, 84)
            }
        }
        .contextMenu {
            if let plan = model.plan {
                Button(L10n.tr("Copy local full path")) {
                    copyPath(plan.localRoot.appendingPathComponent(item.relativePath).path)
                }
                Button(L10n.tr("Copy remote full path")) {
                    copyPath((plan.remoteRoot.displayName == "/" ? "/" : plan.remoteRoot.displayName + "/") + item.relativePath)
                }
            }
        }
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func confirmExecution(_ plan: SFTPSyncPlan) {
        let alert = NSAlert(); WindowAppearanceCoordinator.prepareModal(alert.window, surfaceID: model.session.surfaceID)
        alert.messageText = L10n.tr("Run one-way synchronization?")
        let direction = plan.direction == .upload ? L10n.tr("Local → Remote") : L10n.tr("Remote → Local")
        let deletionNotice = plan.deletionCount == 0
            ? L10n.tr("Target-only files will be kept.")
            : L10n.tr("Mirror mode will permanently delete \(plan.deletionCount) target-only items listed in the preview.")
        alert.informativeText = L10n.tr("Host: \(plan.session.alias)\nDirection: \(direction)\nLocal: \(plan.localRoot.path)\nRemote: \(plan.remoteRoot.displayName)\n\(plan.changeCount) changes. Existing files marked Update will be replaced. \(deletionNotice) Changed files will fail revalidation; generate a new preview.")
        alert.addButton(withTitle: L10n.tr("Run changes")); alert.addButton(withTitle: L10n.tr("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if plan.deletionCount > 0 {
            let confirmation = NSAlert(); WindowAppearanceCoordinator.prepareModal(confirmation.window, surfaceID: model.session.surfaceID)
            confirmation.alertStyle = .warning
            confirmation.messageText = L10n.tr("Confirm \(plan.deletionCount) permanent deletions")
            confirmation.informativeText = L10n.tr("Target: \(plan.direction == .upload ? plan.remoteRoot.displayName : plan.localRoot.path)\nReview Delete items in the preview first. Type DELETE to confirm. Completed deletions cannot be undone, including if synchronization is cancelled.")
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            confirmation.accessoryView = field
            confirmation.addButton(withTitle: L10n.tr("Delete and synchronize")); confirmation.addButton(withTitle: L10n.tr("Cancel"))
            confirmation.window.initialFirstResponder = field
            guard confirmation.runModal() == .alertFirstButtonReturn, field.stringValue == "DELETE" else { return }
            if model.execute(deletionConfirmed: true) { SFTPTransferWindowController.show(queue: model.queue, session: model.session) }
        } else if model.execute() { SFTPTransferWindowController.show(queue: model.queue, session: model.session) }
    }
}

private struct SFTPSyncOptionHelp: View {
    let title: String
    let message: String
    @State private var showsExplanation = false

    var body: some View {
        Button { showsExplanation.toggle() } label: {
            Image(systemName: "questionmark.circle").foregroundColor(.secondary)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.tr("About ") + title)
        .accessibilityHint(L10n.tr("Opens an explanation. Also available on hover."))
        .help(message)
        .popover(isPresented: $showsExplanation) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }.padding(14).frame(width: 320)
        }
    }
}

@MainActor
final class SFTPDirectorySyncWindowController: NSWindowController, NSWindowDelegate {
    private struct Key: Hashable {
        let context: SFTPSyncWindowContext
        let queue: ObjectIdentifier
    }
    private static var controllers: [Key: SFTPDirectorySyncWindowController] = [:]
    private let key: Key
    private let model: SFTPDirectorySyncModel
    private init(session: SSHSession, root: SFTPPath, queue: SFTPTransferQueue) {
        key = Key(context: .init(sessionID: session.id, remoteRoot: root.bytes), queue: ObjectIdentifier(queue))
        model = SFTPDirectorySyncModel(session: session, remoteRoot: root, queue: queue)
        let hosting = NSHostingController(rootView: SFTPDirectorySyncView(model: model))
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.tr("Directory synchronization · \(session.alias)")
        window.setContentSize(NSSize(width: 880, height: 700))
        window.contentMinSize = NSSize(width: 720, height: 600)
        SFTPWindowChrome.apply(to: window, role: .synchronization)
        window.isReleasedWhenClosed = false; window.isRestorable = false; window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self; window.center()
    }
    required init?(coder: NSCoder) { nil }
    static func show(session: SSHSession, root: SFTPPath, queue: SFTPTransferQueue) {
        guard session.acceptsNewOperations else { return }
        let key = Key(context: .init(sessionID: session.id, remoteRoot: root.bytes), queue: ObjectIdentifier(queue))
        if let existing = controllers[key] {
            if let window = existing.window { WindowAppearanceCoordinator.shared.bind(window, surfaceID: session.surfaceID) }
            existing.showWindow(nil); existing.window?.makeKeyAndOrderFront(nil)
            return // Keep the chosen local root, options and preview until explicitly refreshed.
        }
        let controller = SFTPDirectorySyncWindowController(session: session, root: root, queue: queue)
        controllers[key] = controller
        if let window = controller.window { WindowAppearanceCoordinator.shared.bind(window, surfaceID: session.surfaceID) }
        controller.showWindow(nil); controller.window?.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        model.cancel()
        Self.controllers.removeValue(forKey: key)
    }
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool { false }
}
#endif
