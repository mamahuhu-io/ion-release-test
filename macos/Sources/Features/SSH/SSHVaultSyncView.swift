import SwiftUI

struct SSHVaultSyncView: View {
    @ObservedObject var controller: SSHVaultSyncController
    let hasVault: Bool
    @Binding var joining: Bool
    var restoringAfterRemoval = false
    var localAuthenticationEnabled = false
    var needsMigration = false
    var manageSecurity: () -> Void = {}
    var migrateLocal: () -> Void = {}
    var didJoin: () -> Void = {}
    @State private var joinedMissingKeys: Int?
    @State private var password = ""
    @State private var confirmForget = false
    @State private var recovery = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !joining {
                Label(L10n.tr("\(controller.serviceName) Sync"), systemImage: controller.serviceIcon).font(.headline)
                if controller.target == .icloud && Bundle.main.bundleIdentifier == "io.mamahuhu.ion.debug" {
                    Label(L10n.tr("Development · isolated test data"), systemImage: "hammer").font(.caption).foregroundStyle(.secondary)
                }
                Label(L10n.tr("Encrypted before upload"), systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                    .help(L10n.tr("Personal connections and groups are synced. Private-key files, local paths and this Mac's unlock key stay on this Mac."))
                if controller.busy { ProgressView(L10n.tr("Syncing…")).controlSize(.small) }
                Text(controller.status).font(.callout).textSelection(.enabled)
                    .foregroundStyle(controller.lastFailure == nil ? Color.secondary : Color.red)
                if let date = controller.lastSuccess { Text(L10n.tr("Last synced: \(date.formatted())")).font(.caption).foregroundStyle(.secondary) }
            } else {
                if controller.busy { ProgressView(L10n.tr("Checking cloud vault…")).controlSize(.small) }
                if controller.lastFailure != nil {
                    Text(controller.status).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            if joining {
                joinWorkflow
            } else if let joinedMissingKeys {
                SSHVaultWorkflowProgress(steps: [L10n.tr("Unlock"), L10n.tr("Review"), L10n.tr("Ready")], current: 2)
                Label(L10n.tr("Joined \(controller.serviceName) vault"), systemImage: "checkmark.circle").font(.headline)
                Text(L10n.tr("This Mac now uses the cloud vault's password and recovery key. You can enable local authentication again in Security."))
                    .font(.callout).foregroundStyle(.secondary)
                if joinedMissingKeys > 0 {
                    Text(L10n.tr("\(joinedMissingKeys) private-key binding(s) need attention in SSH Host Manager."))
                        .font(.callout)
                }
                Button(L10n.tr("View Sync Status")) { self.joinedMissingKeys = nil }.buttonStyle(.borderedProminent)
            } else if !restoringAfterRemoval {
                HStack {
                    if controller.enabled {
                        Button(L10n.tr("Sync Now")) { Task { await controller.synchronize() } }.buttonStyle(.borderedProminent)
                        Button(L10n.tr("Turn Off Sync")) { controller.disable() }
                    } else {
                        if hasVault { Button(L10n.tr("Enable \(controller.serviceName) Sync")) { Task { await controller.enable() } }.buttonStyle(.borderedProminent) }
                        Button(L10n.tr("Join \(controller.serviceName) Vault…")) {
                            controller.beginJoin(); joining = true; password = ""
                        }
                    }
                }.disabled(controller.busy || controller.joinPreview != nil)
            }
            if !joining && joinedMissingKeys == nil {
                if !controller.conflicts.isEmpty || controller.passwordConflict {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Review concurrent changes")).font(.headline)
                        Text(L10n.tr("Choose which version to keep. Saved credentials are not displayed. A version changed during review will require a new review."))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(controller.conflicts) { conflict in
                            VStack(alignment: .leading, spacing: 4) {
                                conflictRow(conflict.title, id: conflict.id)
                                Text(L10n.tr("This Mac: ") + conflict.localSummary).font(.caption).textSelection(.enabled)
                                Text(controller.serviceName + ": " + conflict.remoteSummary).font(.caption).textSelection(.enabled)
                            }
                        }
                        if controller.passwordConflict { conflictRow(L10n.tr("Vault password / recovery settings"), id: "$password") }
                        Button(L10n.tr("Apply Choices and Sync")) { Task { await controller.synchronize() } }
                            .disabled(controller.busy || controller.choices.count < controller.conflicts.count + (controller.passwordConflict ? 1 : 0))
                    }
                }
                DisclosureGroup(L10n.tr("Sync options")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("One backend per vault. Turning sync off keeps both copies. Cloud deletion is not performed by these controls. A different account or target requires an explicit new link."))
                            .font(.caption).foregroundStyle(.secondary)
                        Button(L10n.tr("Forget Local Sync Link…")) { confirmForget = true }
                            .disabled(controller.busy || controller.enabled || !hasVault)
                    }.padding(.top, 8)
                }
                if !controller.deletedItems.isEmpty {
                    DisclosureGroup(L10n.tr("Recently deleted · \(controller.deletedItems.count)")) {
                        ScrollView {
                            LazyVStack(alignment: .leading) {
                                ForEach(controller.deletedItems) { item in
                                    HStack {
                                        Text(item.title).lineLimit(1)
                                        Spacer()
                                        Button(L10n.tr("Restore")) { controller.restoreDeleted(item.id) }.disabled(controller.busy)
                                    }
                                }
                            }
                        }.frame(maxHeight: 160)
                        Text(L10n.tr("Restore parent groups before their children. Deleted records remain encrypted in sync history; this is not permanent erasure."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { controller.start() }
        .onChange(of: joining) { value in if value { joinedMissingKeys = nil } }
        .onDisappear { if controller.hasJoinInProgress { controller.cancelJoin() } }
        .alert(L10n.tr("Forget this Mac's sync link?"), isPresented: $confirmForget) {
            Button(L10n.tr("Cancel"), role: .cancel) { }
            Button(L10n.tr("Forget Link")) { controller.forgetLink() }
        } message: { Text(L10n.tr("Local connections and \(controller.serviceName) data stay intact. The next link will require a fresh merge review.")) }
    }

    private var joinWorkflow: some View {
        VStack(alignment: .leading, spacing: 12) {
            SSHVaultWorkflowProgress(steps: [L10n.tr("Unlock"), L10n.tr("Review"), L10n.tr("Ready")], current: controller.joinPreview == nil ? 0 : 1)
            Text(L10n.tr("Join \(controller.serviceName) vault")).font(.headline)
            if needsMigration {
                Text(L10n.tr("This Mac has Ion-managed connections outside a vault. Create and migrate a local vault before merging with the cloud vault."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(L10n.tr("Create and Migrate First"), action: migrateLocal).disabled(controller.busy)
            } else if localAuthenticationEnabled {
                Text(L10n.tr("Disable Local Authentication in Security before joining another vault. You can enable it again after joining."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(L10n.tr("Manage Security…"), action: manageSecurity).disabled(controller.busy)
            } else if let preview = controller.joinPreview {
                Text(L10n.tr("After joining: \(preview.hostCount) connections · \(preview.groupCount) groups"))
                if preview.missingKeys > 0 { Text(L10n.tr("\(preview.missingKeys) private keys need binding on this Mac.")).font(.callout) }
                Text(L10n.tr("Confirming merges the previewed connections on this Mac and enables sync. An existing encrypted local vault is backed up. Duplicate aliases must be resolved first."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(L10n.tr("This Mac will use the cloud vault's password and recovery key. Enable local authentication again after joining."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(L10n.tr("Back")) { controller.beginJoin() }
                    Spacer()
                    Button(L10n.tr("Confirm Merge and Join")) {
                        let missingKeys = preview.missingKeys
                        Task {
                            await controller.confirmJoin()
                            joining = controller.joinPreview != nil
                            if controller.enabled && controller.joinPreview == nil { joinedMissingKeys = missingKeys; didJoin() }
                        }
                    }.buttonStyle(.borderedProminent)
                }.disabled(controller.busy)
            } else {
                Text(L10n.tr("Unlock the existing cloud vault to preview it. Nothing is merged or replaced until you confirm."))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(L10n.tr("Use recovery key instead"), isOn: $recovery).onChange(of: recovery) { _ in password = "" }
                    .disabled(controller.busy)
                SecureField(recovery ? L10n.tr("Cloud vault recovery key") : L10n.tr("Cloud vault password"), text: $password).disabled(controller.busy)
                Text(L10n.tr("Use the vault password or recovery key from the other Mac, not a Mac login or WebDAV service password."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("Preview and Continue")) {
                    let input = password; password = ""
                    Task { await controller.previewJoin(password: input, recovery: recovery) }
                }.disabled(controller.busy || password.isEmpty).buttonStyle(.borderedProminent)
            }
            Button(L10n.tr("Cancel Join")) { controller.cancelJoin(); joining = false; password = "" }
                .disabled(controller.busy).buttonStyle(.link)
        }
    }

    private func conflictRow(_ title: String, id: String) -> some View {
        HStack {
            Text(title).lineLimit(2)
            Spacer()
            Picker(L10n.tr("Keep"), selection: Binding<Int>(get: {
                controller.choices[id].map { $0 ? 1 : 2 } ?? 0
            }, set: { value in
                if value == 0 { controller.choices.removeValue(forKey: id) } else { controller.choices[id] = value == 1 }
            })) {
                Text(L10n.tr("Choose…")).tag(0)
                Text(L10n.tr("This Mac")).tag(1)
                Text(controller.serviceName).tag(2)
            }.frame(width: 160)
        }
    }
}
