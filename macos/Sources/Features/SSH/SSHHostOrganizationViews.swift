import AppKit
import SwiftUI

struct SSHGroupSummary: Identifiable {
    let group: SSHHostGroup
    let path: String
    let depth: Int
    let hostCount: Int
    var id: UUID { group.id }
}

struct SSHGroupFeedback {
    let message: String
    let destination: UUID?
    let offersNavigation: Bool
}

struct SSHGroupFeedbackView: View {
    let feedback: SSHGroupFeedback
    let navigate: () -> Void
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
            Text(feedback.message).font(.callout).lineLimit(3).help(feedback.message)
                .frame(maxWidth: .infinity, alignment: .leading)
            if feedback.offersNavigation { Button(L10n.tr("View Group"), action: navigate) }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain).help(L10n.tr("Dismiss message")).accessibilityLabel(L10n.tr("Dismiss message"))
        }.padding(12)
    }
}

@MainActor
final class SSHGroupEditorDraft: ObservableObject, Identifiable {
    let id: UUID
    let isNew: Bool
    @Published var name: String
    @Published var parentID: UUID?
    @Published var errorMessage: String?
    init(_ group: SSHHostGroup, isNew: Bool = false) {
        id = group.id; name = group.name; parentID = group.parentID; self.isNew = isNew
    }
    var value: SSHHostGroup { .init(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), parentID: parentID) }
    func allowedParents(_ groups: [SSHHostGroup]) -> [SSHHostGroup] {
        let byID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        return groups.filter { group in
            var current: UUID? = group.id, seen = Set<UUID>()
            while let candidate = current {
                guard candidate != id, seen.insert(candidate).inserted else { return false }
                current = byID[candidate]?.parentID
            }
            return true
        }
    }
}

struct SSHGroupEditorView: View {
    @ObservedObject var draft: SSHGroupEditorDraft
    let groups: [SSHHostGroup]
    let groupPath: (UUID?) -> String
    let save: () -> Void
    let cancel: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.isNew ? (draft.parentID == nil ? L10n.tr("New Top-Level Group") : L10n.tr("New Subgroup")) : L10n.tr("Edit Group"))
                .font(.title2.bold())
            TextField(L10n.tr("Group name"), text: $draft.name)
            Picker(L10n.tr("Parent group"), selection: $draft.parentID) {
                Text(L10n.tr("None · Top level")).tag(Optional<UUID>.none)
                ForEach(draft.allowedParents(groups)) { group in Text(groupPath(group.id)).tag(Optional(group.id)) }
            }
            Text(draft.parentID.map { L10n.tr("This group will be inside “") + groupPath($0) + "”." } ?? L10n.tr("This group will appear at the top level."))
                .font(.callout).foregroundStyle(.secondary).lineLimit(3).help(groupPath(draft.parentID))
            if let error = draft.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), action: cancel).keyboardShortcut(.cancelAction)
                Button(draft.isNew ? L10n.tr("Create Group") : L10n.tr("Save"), action: save)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width: 420)
    }
}

/// Present edits only on their initiating window, never twice on the host window
/// and the independent group manager. Both routes share the same commands.
struct SSHGroupDialogs: ViewModifier {
    @ObservedObject var model: SSHHostManagerModel
    let managing: Bool
    private var active: Bool { model.showingGroupManager == managing }
    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { active ? model.groupEditor : nil }, set: { if active { model.groupEditor = $0 } })) { draft in
                SSHGroupEditorView(draft: draft, groups: model.groups, groupPath: model.groupPath, save: model.saveGroup) { model.groupEditor = nil }
                    .onChange(of: draft.name) { _ in model.recordGroupInteraction() }
                    .onChange(of: draft.parentID) { _ in model.recordGroupInteraction() }
            }
            .sheet(item: Binding(get: { active ? model.groupAssignmentTarget : nil }, set: { if active { model.groupAssignmentTarget = $0 } })) { group in
                SSHGroupHostAssignmentView(model: model, group: group)
            }
            .confirmationDialog(L10n.tr("Delete Group?"), isPresented: Binding(
                get: { active && model.pendingGroupDeletion != nil },
                set: { if active && !$0 { model.pendingGroupDeletion = nil } }
            ), presenting: model.pendingGroupDeletion) { group in
                Button(L10n.tr("Delete “\(group.name)”"), role: .destructive) { model.deleteGroup(group) }
                Button(L10n.tr("Cancel"), role: .cancel) { model.pendingGroupDeletion = nil }
            } message: { group in Text(model.groupDeletionMessage(group)) }
    }
}

private struct SSHGroupHostAssignmentView: View {
    @ObservedObject var model: SSHHostManagerModel
    let group: SSHHostGroup
    @State private var selected: Set<SSHHost> = []
    @State private var query = ""
    @State private var error: String?
    private var candidates: [SSHHost] {
        model.hosts.filter {
            model.organization($0)?.groupID != group.id && (query.isEmpty || model.displayName($0).localizedCaseInsensitiveContains(query) || $0.alias.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Move Hosts to “\(group.name)”")).font(.title2.weight(.semibold))
            Text(L10n.tr("Each host belongs to one group. Moving it here changes its group only, not its SSH configuration."))
                .font(.callout).foregroundStyle(.secondary)
            TextField(L10n.tr("Search hosts…"), text: $query)
                .onChange(of: query) { _ in model.recordGroupInteraction() }
            List(candidates, selection: $selected) { host in
                SSHHostRow(host: host, favorite: false, name: model.displayName(host), destination: model.destinationSummary(host),
                           sourceLabel: host.managed && model.repository.vault.exists ? L10n.tr("Encrypted vault") : L10n.tr("Config file")).tag(host)
            }
            .onChange(of: selected) { _ in model.recordGroupInteraction() }
            if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Text(L10n.tr("\(selected.count) selected")).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("Cancel")) { model.groupAssignmentTarget = nil }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("Move Selected")) {
                    do { try model.assignHosts(selected, to: group.id); model.groupAssignmentTarget = nil } catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || model.vaultLocked || model.operationBusy)
            }
        }
        .padding(24).frame(width: 500, height: 440)
    }
}

struct SSHGroupManagerView: View {
    @ObservedObject var model: SSHHostManagerModel
    private var selected: SSHHostGroup? { model.groups.first { $0.id == model.managedGroupID } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("SSH Groups")).font(.title2.weight(.semibold))
                Spacer()
                Text(L10n.tr("\(model.groups.count) groups")).font(.callout).foregroundStyle(.secondary)
            }
            Text(L10n.tr("Each host belongs to one group. Counts include all subgroups."))
                .font(.callout).foregroundStyle(.secondary)
            List(selection: $model.managedGroupID) {
                ForEach(model.groupRows) { row in
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(row.group.name).lineLimit(1)
                        Spacer()
                        Text("\(row.hostCount)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .padding(.leading, CGFloat(min(row.depth, 8)) * 16)
                    .help(row.path).tag(row.id)
                    .contextMenu {
                        Button(L10n.tr("New Subgroup…")) { model.createGroup(parent: row.id) }
                        Button(L10n.tr("Rename or Change Parent…")) { model.editGroup(id: row.id) }
                        Button(L10n.tr("Choose Hosts…")) { model.groupAssignmentTarget = row.group }
                        Button(L10n.tr("Delete Group…"), role: .destructive) { model.requestGroupDeletion(row.id) }
                    }
                }
            }
            .overlay {
                if model.groups.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: model.vaultLocked ? "lock" : "folder").font(.title)
                        Text(model.vaultLocked ? L10n.tr("Unlock the vault to manage groups.") : L10n.tr("No groups yet. Create one to organize your hosts."))
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if model.vaultLocked {
                            Button(L10n.tr("Unlock Vault"), action: model.unlockForConnections).disabled(model.connecting)
                        }
                    }.padding(24)
                }
            }
            .disabled(model.vaultLocked || model.operationBusy)
            HStack {
                Button(L10n.tr("New Group…")) { model.createGroup() }
                Button(L10n.tr("New Subgroup…")) { model.createGroup(parent: model.managedGroupID) }.disabled(selected == nil)
                Spacer()
            }.disabled(model.vaultLocked || model.operationBusy)
            if let selected {
                Text(model.groupPath(selected.id)).font(.callout.weight(.medium)).lineLimit(2).help(model.groupPath(selected.id))
                HStack {
                    Button(L10n.tr("Edit Group…")) { model.editGroup(id: selected.id) }
                    Button(L10n.tr("Choose Hosts…")) { model.groupAssignmentTarget = selected }
                    Spacer()
                    Button(L10n.tr("Delete…"), role: .destructive) { model.requestGroupDeletion(selected.id) }
                }.disabled(model.vaultLocked || model.operationBusy)
            }
            if let error = model.groupManagementError {
                Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            } else if let feedback = model.groupFeedback {
                SSHGroupFeedbackView(feedback: feedback, navigate: {
                    model.showFeedbackGroup(); model.closeGroupManager()
                }, dismiss: { model.groupFeedback = nil })
            }
            HStack { Spacer(); Button(L10n.tr("Done"), action: model.closeGroupManager).keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .modifier(SSHGroupDialogs(model: model, managing: true))
    }
}

@MainActor
final class SSHGroupManagerController: NSWindowController, NSWindowDelegate {
    private weak var model: SSHHostManagerModel?
    init(model: SSHHostManagerModel) {
        self.model = model
        let window = NSWindow(contentViewController: NSHostingController(rootView: SSHGroupManagerView(model: model)))
        window.title = L10n.tr("Manage SSH Groups")
        WindowAppearanceCoordinator.shared.bind(window)
        AuxiliaryWindowChrome.apply(to: window, contentSize: NSSize(width: 560, height: 540))
        super.init(window: window)
        window.delegate = self
        window.center()
    }
    required init?(coder: NSCoder) { nil }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.groupEditor == nil && model?.groupAssignmentTarget == nil && model?.pendingGroupDeletion == nil
    }
    func windowWillClose(_ notification: Notification) { model?.groupManagerDidClose() }
}

@MainActor
final class SSHImportDraft: ObservableObject, Identifiable {
    let id = UUID()
    @Published var rows: [SSHHostImportRow]
    let notices: [String]
    @Published var errorMessage: String?
    init(_ preview: SSHHostImportPreview) { rows = preview.rows; notices = preview.notices }
}

struct SSHImportPreviewView: View {
    @ObservedObject var draft: SSHImportDraft
    let encrypted: Bool
    let existing: Set<String>
    let busy: Bool
    let confirm: () -> Void
    let cancel: () -> Void
    private var validSelection: Bool {
        let chosen = draft.rows.filter { $0.selected && $0.warning == nil }
        return !chosen.isEmpty && Set(chosen.map { $0.host.alias }).count == chosen.count && chosen.allSatisfy {
            !existing.contains($0.host.alias) && (try? SSHHostStore.validate($0.host)) != nil
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("Import SSH Connections")).font(.title2.bold())
            Text(L10n.tr("Review aliases before importing. Existing aliases are never overwritten. Complex entries stay external; their source file is not changed.")).font(.callout).foregroundStyle(.secondary)
            List {
                ForEach($draft.rows) { $row in
                    HStack(alignment: .top) {
                        Toggle(L10n.tr("Import"), isOn: $row.selected).labelsHidden().disabled(row.warning != nil)
                        VStack(alignment: .leading, spacing: 5) {
                            TextField(L10n.tr("Alias"), text: $row.host.alias).disabled(row.warning != nil)
                            Text("\(row.host.user)@\(row.host.hostname):\(row.host.port)").font(.caption).textSelection(.enabled)
                            if let warning = row.warning { Text(warning).font(.caption).foregroundStyle(.secondary) }
                            if existing.contains(row.host.alias) { Text(L10n.tr("Alias exists. Choose a new alias to import a copy.")).font(.caption).foregroundStyle(.orange) }
                        }
                    }.padding(.vertical, 4)
                }
            }.frame(minHeight: 220)
            if !draft.notices.isEmpty { Text(draft.notices.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary).lineLimit(4) }
            if let error = draft.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            Text(encrypted ? L10n.tr("Connections are imported into the encrypted vault. No password or private-key content is imported.") : L10n.tr("Imported connections are stored in plaintext OpenSSH configuration. No password or private-key content is imported.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L10n.tr("Cancel"), action: cancel).disabled(busy)
                Button(busy ? L10n.tr("Importing…") : L10n.tr("Import Selected"), action: confirm).keyboardShortcut(.defaultAction).disabled(!validSelection || busy)
            }
        }.padding(24).frame(width: 620, height: 520).interactiveDismissDisabled(busy)
    }
}
