import SwiftUI

/// Presentation state only. Encryption, migration and replacement checks stay in the repository.
@MainActor final class SSHVaultSetup: ObservableObject {
    enum CreationStep { case welcome, credentials, review, recovery, complete }
    enum BackupStep { case idle, unlock, review, complete }
    let repository: SSHHostRepository
    @Published private(set) var creationStep: CreationStep = .welcome
    @Published var creationPassword = ""
    @Published var confirmation = ""
    @Published var useLocalAuthentication = false
    @Published private(set) var recoveryKey: String?
    @Published var savedRecovery = false
    @Published var removeLegacy = false
    @Published private(set) var backupStep: BackupStep = .idle
    @Published private(set) var backupURL: URL?
    @Published private(set) var backupPreview: SSHVaultBackupPreview?
    @Published private(set) var restoredBackup: SSHVaultBackupPreview?
    @Published var confirmReplacement = false
    @Published var backupPassword = "" {
        didSet {
            if oldValue != backupPassword {
                backupPreview = nil; confirmReplacement = false
                if backupURL != nil { backupStep = .unlock }
            }
        }
    }

    init(repository: SSHHostRepository) { self.repository = repository }
    var canReviewCreation: Bool { creationPassword.count >= 12 && creationPassword == confirmation }
    var canRestoreBackup: Bool { backupPreview != nil && (!repository.vault.exists || confirmReplacement) }

    func beginCreation() {
        guard recoveryKey == nil, !repository.vault.exists else { return }
        savedRecovery = false; removeLegacy = false
        creationStep = .credentials
    }
    func reviewCreation() {
        guard creationStep == .credentials, canReviewCreation else { return }
        creationStep = .review
    }
    func editCreation() {
        guard creationStep == .review else { return }
        creationStep = .credentials
    }
    func cancelCreation() {
        guard recoveryKey == nil else { return }
        creationPassword = ""; confirmation = ""; useLocalAuthentication = false
        savedRecovery = false; removeLegacy = false; creationStep = .welcome
    }
    func create() async throws {
        guard creationStep == .review, canReviewCreation else { throw SSHCatalogError.invalid(L10n.tr("Review the vault password before creating the vault.")) }
        recoveryKey = try await repository.migrate(password: creationPassword)
        creationPassword = ""; confirmation = ""; creationStep = .recovery
        if useLocalAuthentication { try await repository.vault.enableLocalUnlock() }
    }
    func finishCreation() throws {
        guard recoveryKey != nil, savedRecovery else { throw SSHCatalogError.invalid(L10n.tr("Save the recovery key before finishing.")) }
        if removeLegacy { try repository.removeMigratedPlaintext() }
        recoveryKey = nil; creationStep = .complete
    }
    func dismissCreationResult() { if creationStep == .complete { creationStep = .welcome } }

    func selectBackup(_ url: URL) {
        guard recoveryKey == nil else { return }
        backupURL = url; backupPassword = ""; backupPreview = nil; restoredBackup = nil
        confirmReplacement = false; backupStep = .unlock
    }
    func validateBackup() async throws {
        guard let url = backupURL, backupStep == .unlock else { throw SSHVaultError.invalidFormat }
        let input = backupPassword
        let preview = try await repository.vault.previewBackup(from: url, password: input)
        guard backupURL == url, backupPassword == input, backupStep == .unlock else { throw CancellationError() }
        backupPreview = preview; backupStep = .review
    }
    func editBackup() {
        guard backupStep == .review else { return }
        backupPreview = nil; confirmReplacement = false; backupStep = .unlock
    }
    func restoreBackup() async throws {
        guard recoveryKey == nil, backupStep == .review, let url = backupURL, let preview = backupPreview, canRestoreBackup else {
            throw SSHCatalogError.invalid(L10n.tr("Validate the backup and confirm local replacement before restoring."))
        }
        try await repository.restoreBackup(from: url, password: backupPassword, replace: confirmReplacement, expectedDigest: preview.digest)
        cancelCreation()
        backupPassword = ""; backupPreview = nil; restoredBackup = preview; backupStep = .complete
    }
    func cancelBackup() {
        backupURL = nil; backupPassword = ""; backupPreview = nil; restoredBackup = nil
        confirmReplacement = false; backupStep = .idle
    }
}

struct SSHVaultWorkflowProgress: View {
    let steps: [String]
    let current: Int
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                Text("\(index + 1). \(title)")
                    .font(.caption.weight(index == current ? .semibold : .regular))
                    .foregroundStyle(index == current ? Color.primary : Color.secondary)
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.tr("Step \(current + 1) of \(steps.count): \(steps[current])"))
    }
}
