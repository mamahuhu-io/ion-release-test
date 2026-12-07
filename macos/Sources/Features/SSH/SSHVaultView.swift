import AppKit
import SwiftUI

struct SSHVaultView: View {
    let repository: SSHHostRepository
    let done: () -> Void
    @State private var selectedPage: SSHVaultPage = .overview
    @State private var errorPage: SSHVaultPage = .overview
    @State private var operationPage: SSHVaultPage = .overview
    @State private var password = ""
    @State private var confirmation = ""
    @State private var passwordSettingsExpanded: Bool
    @State private var recoveryInput = ""
    @State private var removeLegacy = false
    @State private var busy = false
    @State private var error: String?
    @State private var localRemoval: SSHHostRepository.LocalRemoval?
    @State private var confirmLocalRemoval = false
    @State private var removalResult: SSHHostRepository.LocalRemoval?
    @State private var joiningSyncVault = false
    @State private var returningToCloudJoin = false
    @State private var showingSyncExtensions = false
    @State private var showingSyncTarget = false
    @StateObject private var setup: SSHVaultSetup
    @ObservedObject private var vault: SSHVault
    @ObservedObject private var vaultSync: SSHVaultSyncController

    init(repository: SSHHostRepository, setup: SSHVaultSetup? = nil, passwordSettingsExpanded: Bool = false,
         initialPage: SSHVaultPage = .overview, done: @escaping () -> Void) {
        self.repository = repository
        self.done = done
        _selectedPage = State(initialValue: initialPage)
        _setup = StateObject(wrappedValue: setup ?? SSHVaultSetup(repository: repository))
        _passwordSettingsExpanded = State(initialValue: passwordSettingsExpanded)
        _vault = ObservedObject(wrappedValue: repository.vault)
        _vaultSync = ObservedObject(wrappedValue: repository.vaultSync)
    }

    private var showingRemovalCompletion: Bool {
        removalResult != nil && !vault.exists && setup.creationStep == .welcome
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("Personal SSH Vault")).font(.title2.bold())
                Spacer()
                Label(vault.exists ? (vault.unlocked ? L10n.tr("Unlocked") : L10n.tr("Locked")) : L10n.tr("Not created"),
                      systemImage: vault.unlocked ? "lock.open" : "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker(L10n.tr("Vault section"), selection: $selectedPage) {
                ForEach(SSHVaultPage.allCases) { page in Text(page.title).tag(page) }
            }.pickerStyle(.segmented).labelsHidden().disabled(setup.recoveryKey != nil)
            if let error {
                VStack(alignment: .leading, spacing: 6) {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
                    if selectedPage != errorPage && setup.recoveryKey == nil {
                        Button(L10n.tr("Show in \(errorPage.title)")) { selectedPage = errorPage }.buttonStyle(.link)
                    }
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            if let recoveryKey = setup.recoveryKey {
                ScrollView { recoveryConfirmation(recoveryKey).frame(maxWidth: .infinity, alignment: .leading) }
            } else {
                SSHVaultPageDeck(selection: selectedPage) { page in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) { pageContent(page) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                if busy { ProgressView(L10n.tr("Updating \(operationPage.title.lowercased())…")).controlSize(.small) } else if vaultSync.busy { ProgressView(L10n.tr("Syncing…")).controlSize(.small) } else if setup.recoveryKey != nil && !setup.savedRecovery {
                    Text(L10n.tr("Save your recovery key to finish.")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L10n.tr("Done"), action: done).disabled(busy || vaultSync.busy || setup.recoveryKey != nil)
                if setup.recoveryKey != nil {
                    Button(L10n.tr("Finish")) {
                        perform {
                            try setup.finishCreation()
                            selectedPage = .overview
                        }
                    }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(!setup.savedRecovery || busy)
                }
            }
        }.padding(24).frame(width: 620, height: 580).interactiveDismissDisabled(busy || vaultSync.busy || setup.recoveryKey != nil)
        .sheet(isPresented: $showingSyncExtensions) {
            SSHSyncExtensionSettingsView(registry: repository.syncExtensions) { showingSyncExtensions = false }
        }
        .sheet(isPresented: $showingSyncTarget) {
            SSHSyncTargetSetupView(controller: vaultSync, registry: repository.syncExtensions, hasVault: vault.exists) { next in
                showingSyncTarget = false
                switch next {
                case .done: break
                case .enable: selectedPage = .sync; Task { await vaultSync.enable() }
                case .join: selectedPage = .sync; error = nil; vaultSync.beginJoin(); joiningSyncVault = true
                }
            }
        }
        .alert(L10n.tr("Remove this Mac's SSH vault?"), isPresented: $confirmLocalRemoval) {
            Button(L10n.tr("Cancel"), role: .cancel) { cancelLocalRemoval() }
            Button(L10n.tr("Remove from This Mac"), role: .destructive) {
                guard let removal = localRemoval else { return }
                perform {
                    defer { cancelLocalRemoval() }
                    try repository.removeLocalVault(removal)
                    password = ""; confirmation = ""; recoveryInput = ""
                    removalResult = removal; selectedPage = .overview
                    setup.cancelCreation(); joiningSyncVault = false; returningToCloudJoin = false; removeLegacy = false
                }
            }
        } message: {
            Text(L10n.tr("Encrypted backup saved to: ") + (localRemoval?.backup.path ?? "") + L10n.tr("\n\nKeep the backup's vault password or recovery key. Local sync will stop and this Mac's unlock key will be removed. \(vaultSync.serviceName) data and other Macs are unchanged. Local-only credentials and key bindings require this backup; they cannot all be recovered from \(vaultSync.serviceName). You can use Join \(vaultSync.serviceName) Vault afterward."))
        }
        .onDisappear {
            cancelLocalRemoval()
            if vaultSync.hasJoinInProgress { vaultSync.cancelJoin() }
        }
        .onChange(of: vault.exists) { exists in
            if exists { removalResult = nil; joiningSyncVault = false }
        }
    }
    @ViewBuilder private func pageContent(_ page: SSHVaultPage) -> some View {
        if setup.backupURL != nil && setup.backupStep != .complete && page != .backup {
            Text(L10n.tr("A backup restoration is in progress. Your input and validated preview are kept while you switch sections."))
                .foregroundStyle(.secondary)
            Button(L10n.tr("Continue Backup Restoration")) { selectedPage = .backup }
        } else {
            switch page {
            case .overview: overviewPage
            case .security: securityPage
            case .sync: syncPage
            case .backup: backupPage
            }
        }
    }

    @ViewBuilder private var overviewPage: some View {
        if showingRemovalCompletion { removalCompletion } else if vault.exists && setup.creationStep == .complete { creationCompletion } else if !vault.exists {
            if setup.creationStep == .welcome { welcomeChoices } else { creationForm }
        } else if !vault.unlocked { unlockForm } else {
            Text(L10n.tr("Your managed SSH connections and saved credentials are encrypted on this Mac."))
                .foregroundStyle(.secondary)
            settingRow(L10n.tr("Local authentication"), value: vault.localUnlockEnabled ? L10n.tr("Touch ID or Mac password enabled") : L10n.tr("Vault password")) {
                Button(L10n.tr("Manage…")) { selectedPage = .security }
            }
            Divider()
            settingRow(L10n.tr("Sync destination"), value: vaultSync.serviceName) {
                Button(L10n.tr("View Sync")) { selectedPage = .sync }
            }
            Text(vaultSync.status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if let date = vaultSync.lastSuccess {
                Text(L10n.tr("Last synced: \(date.formatted())")).font(.caption).foregroundStyle(.secondary)
            }
            if !vaultSync.conflicts.isEmpty || vaultSync.passwordConflict {
                Button(L10n.tr("Review Sync Conflicts…")) { selectedPage = .sync }.buttonStyle(.borderedProminent)
            }
            Divider()
            HStack {
                Button(L10n.tr("Lock Vault")) { vault.lock(); password = ""; confirmation = "" }.disabled(busy)
                Spacer()
                Button(L10n.tr("Backups & Recovery…")) { selectedPage = .backup }
            }
            Text(L10n.tr("Locking the vault does not disconnect established SSH or SFTP sessions."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var securityPage: some View {
        if vault.exists && vault.unlocked {
            settingRow(L10n.tr("Local authentication"), value: vault.localUnlockEnabled ? L10n.tr("Enabled · Touch ID or Mac password") : L10n.tr("Off")) {
                if vault.localUnlockEnabled {
                    Menu(L10n.tr("Manage…")) {
                        Button(L10n.tr("Re-enable Local Authentication")) { run { try await vault.enableLocalUnlock() } }
                        Button(L10n.tr("Disable Local Authentication")) { perform { try vault.disableLocalUnlock() } }
                    }.disabled(busy)
                } else {
                    Button(L10n.tr("Enable…")) { run { try await vault.enableLocalUnlock() } }.disabled(busy)
                }
            }.help(L10n.tr("System authentication protects a device-only unlock key. Your vault password or recovery key is still needed on another Mac. Older Keychain unlock must be enabled again to upgrade protection."))
            Divider()
            passwordSettings
            Divider()
            Text(L10n.tr("Automatic locking")).font(.headline)
            Text(L10n.tr("After five minutes without a vault operation, or when this Mac sleeps."))
                .font(.callout).foregroundStyle(.secondary)
            Text(L10n.tr("Existing SSH sessions stay connected.")).font(.caption).foregroundStyle(.secondary)
        } else { unlockNotice }
    }

    private var destinationUnavailable: Bool {
        busy || vaultSync.busy || joiningSyncVault || vaultSync.hasJoinInProgress || (vault.exists && !vault.unlocked)
    }

    private var syncPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            settingRow(L10n.tr("Sync destination"), value: vaultSync.serviceName) {
                Button(L10n.tr("Configure…")) { showingSyncTarget = true }.disabled(destinationUnavailable)
            }
            Divider()
            if (!vault.exists || vault.unlocked) && (!showingRemovalCompletion || joiningSyncVault) {
                SSHVaultSyncView(controller: vaultSync, hasVault: vault.exists, joining: $joiningSyncVault,
                    restoringAfterRemoval: showingRemovalCompletion, localAuthenticationEnabled: vault.localUnlockEnabled,
                    needsMigration: !vault.exists && !repository.managedHosts().isEmpty,
                    manageSecurity: { selectedPage = .security },
                    migrateLocal: { vaultSync.cancelJoin(); joiningSyncVault = false; returningToCloudJoin = true; setup.beginCreation(); selectedPage = .overview },
                    didJoin: { setup.cancelCreation(); returningToCloudJoin = false })
            } else if showingRemovalCompletion {
                Text(L10n.tr("This Mac's vault has been removed. Cloud data is kept.")).foregroundStyle(.secondary)
                Button(L10n.tr("View Recovery Options")) { selectedPage = .overview }
            } else { unlockNotice }
            if !joiningSyncVault {
                Divider()
                Button(L10n.tr("Manage Sync Extensions…")) { showingSyncExtensions = true }.disabled(destinationUnavailable)
                    .buttonStyle(.link)
            }
        }
    }

    @ViewBuilder private var backupPage: some View {
        if let restoreFile = setup.backupURL { backupRestoration(restoreFile) } else {
            Text(L10n.tr("Encrypted backups")).font(.headline)
            Text(L10n.tr("Keep an offline copy before changing devices or restoring data.")).font(.callout).foregroundStyle(.secondary)
            HStack {
                if vault.exists && vault.unlocked { Button(L10n.tr("Export Encrypted Backup…")) { exportBackup() }.disabled(busy) }
                Button(L10n.tr("Restore Encrypted Backup…")) { chooseBackup() }.disabled(busy)
            }
            if vault.exists && vault.unlocked {
                legacyCopies
                Divider()
                localRemovalSettings
            } else if vault.exists {
                Text(L10n.tr("Unlock the vault to export a backup or remove it from this Mac.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var unlockNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(vault.exists ? L10n.tr("Unlock the vault to manage these settings.") : L10n.tr("Create or restore a vault to manage these settings."))
                .foregroundStyle(.secondary)
            Button(vault.exists ? L10n.tr("Go to Unlock") : L10n.tr("Go to Overview")) { selectedPage = .overview }
        }
    }

    private func settingRow<Action: View>(_ title: String, value: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(value).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
    }

    private func recoveryConfirmation(_ recoveryKey: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SSHVaultWorkflowProgress(steps: [L10n.tr("Password"), L10n.tr("Review"), L10n.tr("Recovery key"), L10n.tr("Ready")], current: 2)
            Text(L10n.tr("Save your recovery key")).font(.headline)
            Text(L10n.tr("Store it offline. It can unlock your vault and reset its password. Ion cannot recover data if both your password and recovery key are lost."))
            Text(recoveryKey).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Toggle(L10n.tr("I have saved the recovery key"), isOn: $setup.savedRecovery)
            Toggle(L10n.tr("Remove migrated Ion plaintext files"), isOn: $setup.removeLegacy)
            Text(L10n.tr("An encrypted creation backup is retained. External SSH config and external private-key files are never removed. Other external backups may still contain connection information.")).font(.caption).foregroundStyle(.secondary)
            if !repository.migrationFiles.isEmpty {
                DisclosureGroup(L10n.tr("Migrated Ion files")) {
                    ForEach(repository.migrationFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
            }
        }
    }

    private func backupRestoration(_ restoreFile: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SSHVaultWorkflowProgress(steps: [L10n.tr("Backup"), L10n.tr("Unlock"), L10n.tr("Review"), L10n.tr("Ready")],
                current: setup.backupStep == .complete ? 3 : setup.backupPreview == nil ? 1 : 2)
            if setup.backupStep == .complete {
                Label(L10n.tr("Backup restored"), systemImage: "checkmark.circle").font(.headline)
                Text(L10n.tr("Your local vault has been restored. The restore did not write cloud data."))
                Text(vaultSync.enabled ? L10n.tr("Sync is enabled for \(vaultSync.serviceName).") : L10n.tr("Sync is off. Review its settings before enabling it."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(L10n.tr("Use this backup's vault password and recovery key. Review local authentication and private-key locations on this Mac."))
                    .font(.callout).foregroundStyle(.secondary)
                if let preview = setup.restoredBackup {
                    Text(L10n.tr("\(preview.hosts) managed connections · \(preview.groups) groups")).font(.callout)
                }
                HStack {
                    Button(L10n.tr("View Vault")) { setup.cancelBackup(); selectedPage = .overview }.buttonStyle(.borderedProminent)
                    Button(L10n.tr("Review Security")) { setup.cancelBackup(); selectedPage = .security }
                }
            } else {
                Text(L10n.tr("Restore encrypted backup")).font(.headline)
                HStack {
                    Text(restoreFile.lastPathComponent).lineLimit(2).textSelection(.enabled).help(restoreFile.path)
                    Spacer()
                    Button(L10n.tr("Choose Another…")) { chooseBackup() }.disabled(busy)
                }
                if let preview = setup.backupPreview {
                    Text(L10n.tr("Validated backup")).font(.headline)
                    Text(L10n.tr("\(preview.hosts) managed connections · \(preview.groups) groups"))
                    Text(L10n.tr("Restoring uses this backup's original vault password and recovery key. Sync will be turned off for review."))
                        .font(.callout).foregroundStyle(.secondary)
                    if vault.exists {
                        Toggle(L10n.tr("Replace this Mac's vault and retain an encrypted copy of the current vault"), isOn: $setup.confirmReplacement)
                    }
                    HStack {
                        Button(L10n.tr("Back")) { setup.editBackup(); error = nil }.disabled(busy)
                        Spacer()
                        Button(L10n.tr("Restore This Backup")) { run { try await setup.restoreBackup() } }
                            .disabled(busy || !setup.canRestoreBackup).buttonStyle(.borderedProminent)
                    }
                } else {
                    Text(L10n.tr("Enter the vault password used when this backup was made. This is not your Mac login or WebDAV password."))
                        .font(.callout).foregroundStyle(.secondary)
                    SecureField(L10n.tr("Backup vault password"), text: $setup.backupPassword).disabled(busy)
                    Text(L10n.tr("Validation checks the backup without replacing local data.")).font(.caption).foregroundStyle(.secondary)
                    Button(L10n.tr("Validate and Continue")) { run { try await setup.validateBackup() } }
                        .disabled(busy || setup.backupPassword.isEmpty).buttonStyle(.borderedProminent)
                }
                Button(L10n.tr("Cancel Restore")) { setup.cancelBackup(); error = nil }.disabled(busy).buttonStyle(.link)
            }
        }
    }

    private var welcomeChoices: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("Set up your personal SSH vault")).font(.headline)
            Text(L10n.tr("Choose how to get started. Cloud sync is optional.")).foregroundStyle(.secondary)
            setupChoice(L10n.tr("Create a New Vault"), detail: L10n.tr("Encrypt Ion-managed connections and saved credentials on this Mac.")) {
                returningToCloudJoin = false; setup.beginCreation(); error = nil
            }
            Divider()
            setupChoice(L10n.tr("Join a Cloud Vault…"), detail: L10n.tr("Choose iCloud or a sync extension, then unlock and preview the existing vault.")) {
                selectedPage = .sync; showingSyncTarget = true; error = nil
            }
            Divider()
            setupChoice(L10n.tr("Restore an Encrypted Backup…"), detail: L10n.tr("Validate a local backup and review it before restoring.")) { chooseBackup() }
        }
    }

    private func setupChoice(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(title, action: action).disabled(busy || vaultSync.busy)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var creationForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            SSHVaultWorkflowProgress(steps: [L10n.tr("Password"), L10n.tr("Review"), L10n.tr("Recovery key"), L10n.tr("Ready")], current: setup.creationStep == .review ? 1 : 0)
            Text(setup.creationStep == .review ? L10n.tr("Review local vault creation") : L10n.tr("Protect your vault")).font(.headline)
            if returningToCloudJoin {
                Text(L10n.tr("Migrate this Mac's connections first, then continue joining \(vaultSync.serviceName). Keep local authentication off until the join is complete; you can enable it afterward."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if setup.creationStep == .review {
                Text(L10n.tr("\(repository.managedHosts().count) Ion-managed connections · \(repository.catalog.document.groups.count) groups"))
                Text(L10n.tr("Ion will encrypt these connections, groups, tags and saved credentials. Existing Ion plaintext copies are kept until you explicitly remove them. External SSH configuration and private-key files are kept."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(setup.useLocalAuthentication ? L10n.tr("This Mac: enable Touch ID or Mac password after creation.") : L10n.tr("This Mac: unlock with the vault password."))
                Text(L10n.tr("Sync stays off. Next, save the recovery key before finishing.")).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button(L10n.tr("Back")) { setup.editCreation(); error = nil }.disabled(busy)
                    Spacer()
                    Button(L10n.tr("Create Vault and Migrate")) { run { try await setup.create() } }
                        .disabled(busy || !setup.canReviewCreation).buttonStyle(.borderedProminent)
                }
            } else {
                Text(L10n.tr("Create a vault password of at least 12 characters. You will need it or the recovery key when restoring on another Mac."))
                    .font(.callout).foregroundStyle(.secondary)
                SecureField(L10n.tr("Vault password"), text: $setup.creationPassword)
                SecureField(L10n.tr("Confirm vault password"), text: $setup.confirmation)
                Toggle(L10n.tr("Use Touch ID or Mac password on this Mac"), isOn: $setup.useLocalAuthentication)
                    .help(L10n.tr("Protects a device-only unlock key. It does not replace the vault password or recovery key on another Mac."))
                if !setup.confirmation.isEmpty && setup.creationPassword != setup.confirmation {
                    Text(L10n.tr("Passwords do not match.")).font(.caption).foregroundStyle(.secondary)
                }
                Button(L10n.tr("Continue to Review")) { setup.reviewCreation(); error = nil }
                    .disabled(busy || !setup.canReviewCreation).buttonStyle(.borderedProminent)
            }
            Button(L10n.tr("Cancel Creation")) { setup.cancelCreation(); returningToCloudJoin = false; error = nil }.disabled(busy).buttonStyle(.link)
        }
    }

    private var creationCompletion: some View {
        VStack(alignment: .leading, spacing: 14) {
            SSHVaultWorkflowProgress(steps: [L10n.tr("Password"), L10n.tr("Review"), L10n.tr("Recovery key"), L10n.tr("Ready")], current: 3)
            Label(L10n.tr("Your vault is ready"), systemImage: "checkmark.circle").font(.headline)
            Text(L10n.tr("Managed connections are encrypted locally. Your recovery key has been acknowledged."))
                .foregroundStyle(.secondary)
            Text(vaultSync.enabled ? L10n.tr("Sync is enabled for \(vaultSync.serviceName).") : L10n.tr("Cloud sync is off. You can set it up whenever you are ready."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if returningToCloudJoin {
                    Button(L10n.tr("Continue to Cloud Join")) {
                        setup.dismissCreationResult(); returningToCloudJoin = false
                        selectedPage = .sync; vaultSync.beginJoin(); joiningSyncVault = true
                    }.buttonStyle(.borderedProminent).disabled(busy || vaultSync.busy || !vault.unlocked)
                    Button(L10n.tr("View Vault")) { setup.dismissCreationResult(); returningToCloudJoin = false }
                } else {
                    Button(L10n.tr("View Vault")) { setup.dismissCreationResult() }.buttonStyle(.borderedProminent)
                    Button(L10n.tr("Set Up Sync…")) { setup.dismissCreationResult(); selectedPage = .sync; showingSyncTarget = true }
                        .disabled(busy || vaultSync.busy || !vault.unlocked)
                }
            }
        }
    }

    private var unlockForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: vault.localUnlockEnabled ? "touchid" : "lock.shield")
                    .font(.system(size: 28, weight: .light)).foregroundStyle(Color.accentColor)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Unlock SSH Vault")).font(.headline)
                    Text(L10n.tr("The vault is locked. Established SSH/SFTP sessions continue; managed credentials remain unavailable."))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.padding(.bottom, 8)
            if vault.localUnlockEnabled {
                Button {
                    run { try await vault.unlockUsingLocalAuthentication() }
                } label: {
                    Label(L10n.tr("Unlock with Touch ID / Mac Password"), systemImage: "touchid")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AuxiliaryActionButtonStyle(primary: true, height: 32)).disabled(busy)
                Divider().padding(.vertical, 6)
            }
            Text(L10n.tr("Unlock with Vault Password")).font(.system(size: 12, weight: .medium))
            SecureField(L10n.tr("Vault password"), text: $password)
                .textFieldStyle(.roundedBorder).controlSize(.large)
                .onSubmit(unlockWithPassword)
            Button(L10n.tr("Unlock with Vault Password"), action: unlockWithPassword)
                .disabled(busy || password.isEmpty)
            DisclosureGroup(L10n.tr("Recover with recovery key")) {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField(L10n.tr("Recovery key"), text: $recoveryInput)
                    SecureField(L10n.tr("New password · at least 12 characters"), text: $password)
                    SecureField(L10n.tr("Confirm new password"), text: $confirmation)
                    Button(L10n.tr("Recover and Set Password")) {
                        run {
                            guard password == confirmation else { throw SSHCatalogError.invalid(L10n.tr("Passwords do not match.")) }
                            try await vault.recover(recovery: recoveryInput, newPassword: password)
                            recoveryInput = ""; password = ""; confirmation = ""
                        }
                    }.disabled(busy || password.count < 12 || password != confirmation)
                }.padding(.top, 8)
            }
        }
    }

    private func unlockWithPassword() {
        guard !busy, !password.isEmpty else { return }
        run { try await vault.unlock(password: password); password = "" }
    }

    private var passwordSettings: some View {
        DisclosureGroup(L10n.tr("Change vault password"), isExpanded: $passwordSettingsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                SecureField(L10n.tr("New password · at least 12 characters"), text: $password)
                    .accessibilityIdentifier("vault.password.new")
                SecureField(L10n.tr("Confirm new password"), text: $confirmation)
                    .accessibilityIdentifier("vault.password.confirm")
                Button(L10n.tr("Change Password")) {
                    run {
                        guard password == confirmation else { throw SSHCatalogError.invalid(L10n.tr("Passwords do not match.")) }
                        try await vault.changePassword(password); password = ""; confirmation = ""
                    }
                }.disabled(busy || password.count < 12 || password != confirmation)
                Text(L10n.tr("Older backups keep their original password. This does not revoke already saved unlock keys.")).font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
    }

    @ViewBuilder private var legacyCopies: some View {
        if !repository.migrationFiles.isEmpty {
            DisclosureGroup(L10n.tr("Legacy plaintext copies")) {
                Toggle(L10n.tr("Remove unchanged migrated Ion files"), isOn: $removeLegacy)
                ForEach(repository.migrationFiles, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                Button(L10n.tr("Remove Selected Copies")) { perform { try repository.removeMigratedPlaintext(); removeLegacy = false } }.disabled(!removeLegacy || busy)
            }
        }
    }

    private var localRemovalSettings: some View {
        DisclosureGroup(L10n.tr("Remove from This Mac")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("Export an encrypted backup, then confirm removal of this Mac's vault and its local unlock key. \(vaultSync.serviceName) data, external SSH configuration and private-key files are kept. Ion-owned legacy files are archived locally so they do not reappear as active connections."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("Back Up and Remove Local Vault…"), role: .destructive) { prepareLocalRemoval() }
                    .disabled(busy || vaultSync.busy)
            }.padding(.top, 8)
        }
    }

    private var removalCompletion: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L10n.tr("Vault removed from this Mac"), systemImage: "checkmark.circle.fill")
                .font(.title3.bold()).foregroundStyle(.green)
            Text(L10n.tr("Your \(vaultSync.serviceName) vault is still available. Restore it here without creating a new vault first."))
            if let removalResult {
                Text(L10n.tr("Encrypted backup: ") + removalResult.backup.path).font(.caption).textSelection(.enabled)
                DisclosureGroup(L10n.tr("Local recovery copies")) {
                    Text(removalResult.archive.path).font(.caption).textSelection(.enabled)
                }
            }
            if !joiningSyncVault {
                HStack {
                    Button(L10n.tr("Restore from \(vaultSync.serviceName)…")) { error = nil; vaultSync.beginJoin(); joiningSyncVault = true; selectedPage = .sync }
                        .buttonStyle(.borderedProminent)
                    Button(L10n.tr("Restore from Encrypted Backup…")) { chooseBackup() }
                }
                Text(L10n.tr("Local-only credentials and private-key bindings are in the encrypted backup. Set up Touch ID or Mac password again after restoring."))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.tr("Choose Another Sync Destination…")) { showingSyncTarget = true }
                    .buttonStyle(.link)
                Button(L10n.tr("Create a New Vault Instead…")) { error = nil; setup.beginCreation(); selectedPage = .overview }
                    .buttonStyle(.link)
            }
        }
    }
    private func perform(_ work: () throws -> Void) {
        error = nil
        let origin = selectedPage
        do { try work() } catch { errorPage = origin; self.error = error.localizedDescription }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil; operationPage = selectedPage
        let origin = selectedPage
        Task { @MainActor in
            defer { busy = false }
            do { try await work() } catch { if !SSHVaultLocalAuthentication.isCancellation(error) { self.errorPage = origin; self.error = error.localizedDescription } }
        }
    }
    private func prepareLocalRemoval() {
        error = nil
        do {
            try vaultSync.beginLocalRemoval()
            let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.nameFieldStringValue = "ion-ssh-vault-before-removal.json"
            guard panel.runModal() == .OK, let url = panel.url else { cancelLocalRemoval(); return }
            localRemoval = try repository.prepareLocalRemoval(backup: url)
            confirmLocalRemoval = true
        } catch {
            cancelLocalRemoval(); errorPage = selectedPage; self.error = error.localizedDescription
        }
    }
    private func cancelLocalRemoval() {
        localRemoval = nil
        vaultSync.endLocalRemoval()
    }
    private func chooseBackup() {
        let panel = NSOpenPanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            selectedPage = .backup; setup.selectBackup(url); password = ""; returningToCloudJoin = false; error = nil
        }
    }
    private func exportBackup() {
        let panel = NSSavePanel(); WindowAppearanceCoordinator.prepareModal(panel); panel.nameFieldStringValue = "ion-ssh-vault-backup.json"
        if panel.runModal() == .OK, let url = panel.url { perform { try vault.backup(to: url) } }
    }
}

/// Page identity is stable: switching sections must not cancel a join or discard child @State.
enum SSHVaultPage: String, CaseIterable, Identifiable {
    case overview, security, sync, backup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: L10n.tr("Overview")
        case .security: L10n.tr("Security")
        case .sync: L10n.tr("Sync")
        case .backup: L10n.tr("Backup & Restore")
        }
    }
}

struct SSHVaultPageDeck<Content: View>: View {
    let selection: SSHVaultPage
    @ViewBuilder var content: (SSHVaultPage) -> Content
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(SSHVaultPage.allCases) { page in
                content(page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .opacity(page == selection ? 1 : 0)
                    .allowsHitTesting(page == selection)
                    .disabled(page != selection)
                    .accessibilityHidden(page != selection)
            }
        }
    }
}
