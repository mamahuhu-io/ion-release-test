import SwiftUI

struct SSHSyncTargetSetupView: View {
    enum NextStep { case done, enable, join }
    @StateObject private var model: SSHSyncTargetSetup
    @ObservedObject private var registry: SSHSyncExtensionRegistry
    let hasVault: Bool
    let done: (NextStep) -> Void
    @State private var showingExtensions = false

    init(controller: SSHVaultSyncController, registry: SSHSyncExtensionRegistry, hasVault: Bool,
         model: SSHSyncTargetSetup? = nil, done: @escaping (NextStep) -> Void) {
        _model = StateObject(wrappedValue: model ?? SSHSyncTargetSetup(controller: controller, registry: registry))
        _registry = ObservedObject(wrappedValue: registry)
        self.hasVault = hasVault; self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.finished ? L10n.tr("Sync Destination Ready") : L10n.tr("Sync Destination")).font(.title2.bold())
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if model.finished { completion } else { configuration }
                        if let error = model.error { Text(error).foregroundStyle(.red).textSelection(.enabled).id("destination-error") }
                        Color.clear.frame(height: 1).id("destination-result")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
                }
                .onChange(of: model.review?.profile.id) { value in
                    if value != nil { withAnimation { proxy.scrollTo("destination-result", anchor: .bottom) } }
                }
                .onChange(of: model.error) { value in
                    if value != nil { withAnimation { proxy.scrollTo("destination-error", anchor: .bottom) } }
                }
            }
            Divider()
            HStack {
                if model.busy {
                    ProgressView(L10n.tr("Checking destination…")).controlSize(.small)
                }
                Spacer()
                Button(model.finished ? L10n.tr("Done") : L10n.tr("Cancel")) { model.cancel(); done(.done) }
                if !model.finished {
                    Button(L10n.tr("Test Connection")) { Task { await model.test() } }.disabled(!model.canTest)
                    if let review = model.review {
                        Button(review.relinks ? L10n.tr("Use Destination") : L10n.tr("Save Connection")) { Task { await model.confirm() } }
                            .keyboardShortcut(.defaultAction)
                            .disabled(model.busy || (review.relinks && review.hasPendingChanges && !model.preservePending))
                    }
                }
            }
        }.padding(20).frame(width: 580, height: 540).fixedSFTPSheetChrome()
        .onAppear { model.open() }
        .onDisappear { model.cancel() }
        .sheet(isPresented: $showingExtensions) {
            SSHSyncExtensionSettingsView(registry: registry) { showingExtensions = false }
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Automatic sync is paused while this window is open. Testing does not change the selected destination or upload your vault."))
                .font(.caption).foregroundStyle(.secondary)
            if let linked = model.controller.linkedTarget, linked.id != model.controller.target.id || linked.provider != model.controller.target.provider {
                Button(L10n.tr("Load Destination Saved in This Vault")) { model.loadLinkedTarget() }
                Text(L10n.tr("Use this after restoring a before-sync-target backup to recover its previous link and pending sync history."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker(L10n.tr("Service"), selection: $model.provider) {
                Text(L10n.tr("iCloud · built in")).tag(SSHSyncTargetProfile.icloud.provider)
                Text(L10n.tr("WebDAV · built in")).tag(SSHWebDAVBackend.provider)
                ForEach(registry.installations) { record in
                    Text(record.name + L10n.tr(" · custom extension")).tag(record.provider)
                }
                if model.provider != SSHSyncTargetProfile.icloud.provider && model.provider != SSHWebDAVBackend.provider &&
                    !registry.installations.contains(where: { $0.provider == model.provider }) {
                    Text(L10n.tr("Missing extension · ") + model.provider).tag(model.provider)
                }
            }
            if model.provider == SSHSyncTargetProfile.icloud.provider {
                Text(L10n.tr("Uses this Mac's iCloud account. The vault stays encrypted; Development and Production data remain isolated."))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                TextField(L10n.tr("Destination name"), text: $model.name)
                TextField(L10n.tr("HTTPS endpoint · https://host/dav/user/"), text: $model.endpoint)
                TextField(L10n.tr("Existing directory · /Backups/"), text: $model.directory)
                Text(L10n.tr("The endpoint path and directory are joined. Ion uses IonVault/\(registry.namespace)/ inside that directory."))
                    .font(.caption).foregroundStyle(.secondary)
                if model.authenticationOptions.count > 1 {
                    Picker(L10n.tr("Authentication"), selection: $model.authentication) {
                        ForEach(model.authenticationOptions, id: \.self) { option in
                            Text(option == "password" ? L10n.tr("Username and password") : L10n.tr("No authentication")).tag(option)
                        }
                    }
                }
                if model.authentication == "password" {
                    TextField(L10n.tr("Username"), text: $model.username)
                    SecureField(L10n.tr("Service password · blank uses this Mac's saved password"), text: $model.password)
                    Text(L10n.tr("Use the WebDAV service's password or app password, not your vault password. Saved only in this Mac's Keychain after confirmation."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(L10n.tr("Test Connection checks real conditional writes using temporary probe objects. It never writes or deletes the vault. Failed cleanup may leave a small probe object."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button(L10n.tr("Manage Sync Extensions…")) { showingExtensions = true }
                .disabled(model.busy || model.controller.busy)
            if let review = model.review {
                Divider()
                Label(review.remoteExists ? L10n.tr("Existing encrypted vault found") : L10n.tr("Destination is empty"), systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                Text(!review.relinks ? L10n.tr("Existing sync history will be retained. If sync was enabled, it resumes after confirmation.") : review.remoteExists ? L10n.tr("After selecting, use Join to validate the vault password or recovery key and preview the merge. Nothing will be overwritten by selecting this destination.") : L10n.tr("Selecting keeps sync off. Enable sync to upload your local vault with a conditional create."))
                    .font(.callout).foregroundStyle(.secondary)
                if review.relinks && hasVault {
                    Text(L10n.tr("An encrypted local backup, including the previous sync link, will be retained. Local connections stay; the previous cloud copy is kept. Sync stays off until you enable or join."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if review.relinks && review.hasPendingChanges {
                    Toggle(L10n.tr("Keep pending sync history in the encrypted backup"), isOn: $model.preservePending)
                }
            }
        }.disabled(model.busy)
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L10n.tr("\(model.controller.serviceName) selected"), systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            if let backup = model.backup {
                Text(L10n.tr("Encrypted backup: ") + backup.path).font(.caption).textSelection(.enabled)
            }
            if let review = model.review, review.relinks {
                Text(L10n.tr("Sync is off. The previous destination and local records were kept."))
            } else {
                Text(model.controller.enabled ? L10n.tr("Connection settings updated. Existing sync history was retained.") : L10n.tr("Connection verified. Sync is off."))
            }
            if let review = model.review, !model.controller.enabled {
                if review.remoteExists {
                    Button(L10n.tr("Continue to Join…")) { done(.join) }.buttonStyle(.borderedProminent)
                } else if hasVault {
                    Button(L10n.tr("Enable Sync and Upload")) { done(.enable) }.buttonStyle(.borderedProminent)
                } else {
                    Text(L10n.tr("Create a local vault first, then enable sync to upload it. To recover an existing vault, check the destination and environment."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}
