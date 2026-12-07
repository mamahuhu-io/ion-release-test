import Foundation
import Testing
@testable import Ghostty

private final class SetupTestKeys: SSHVaultKeyStore {
    private var values: [UUID: Data] = [:]
    func read(id: UUID) throws -> Data? { values[id] }
    func write(_ key: Data, id: UUID) throws { values[id] = key }
    func remove(id: UUID) throws { values.removeValue(forKey: id) }
}

@MainActor struct SSHVaultSetupTests {
    private let password = "workflow fixture password 42"
    private func repository(_ root: URL) throws -> SSHHostRepository {
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("catalog.json")); try catalog.load()
        return SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog,
            vault: SSHVault(url: root.appendingPathComponent("vault.json"), keys: SetupTestKeys()))
    }
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("ion-setup-" + UUID().uuidString) }

    @Test func creationRequiresReviewAndRecoveryAcknowledgementWithoutEarlyWrites() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(root), setup = SSHVaultSetup(repository: repo)
        try await repo.save(.init(alias: "workflow-fixture", hostname: "192.0.2.50", user: "fixture"), replacing: nil, organization: nil)
        #expect(setup.creationStep == .welcome && !repo.vault.exists)
        setup.beginCreation()
        setup.creationPassword = "short"; setup.confirmation = "short"
        setup.reviewCreation()
        #expect(setup.creationStep == .credentials && !setup.canReviewCreation)
        await #expect(throws: Error.self) { try await setup.create() }
        setup.creationPassword = password; setup.confirmation = password
        setup.reviewCreation()
        #expect(setup.creationStep == .review && !repo.vault.exists)
        setup.editCreation()
        #expect(setup.creationPassword == password && setup.confirmation == password)
        setup.reviewCreation()
        try await setup.create()
        #expect(repo.vault.unlocked && repo.managedHosts().map(\.alias) == ["workflow-fixture"])
        #expect(setup.creationStep == .recovery && setup.recoveryKey != nil)
        #expect(setup.creationPassword.isEmpty && setup.confirmation.isEmpty)
        #expect(repo.vault.payload?.sync == nil)
        #expect(throws: Error.self) { try setup.finishCreation() }
        setup.cancelCreation()
        #expect(setup.recoveryKey != nil && setup.creationStep == .recovery)
        setup.savedRecovery = true
        try setup.finishCreation()
        #expect(setup.creationStep == .complete && setup.recoveryKey == nil)
        #expect(!repo.migrationFiles.isEmpty)
        setup.dismissCreationResult()
        #expect(setup.creationStep == .welcome)
    }

    @Test func cancellingCreationClearsDraftWithoutCreatingVault() throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try repository(root), setup = SSHVaultSetup(repository: repo)
        setup.beginCreation(); setup.creationPassword = password; setup.confirmation = password
        setup.useLocalAuthentication = true
        setup.reviewCreation(); setup.cancelCreation()
        #expect(setup.creationStep == .welcome && !repo.vault.exists)
        #expect(setup.creationPassword.isEmpty && setup.confirmation.isEmpty && !setup.useLocalAuthentication)
    }

    @Test func backupValidationAndEditingKeepLocalVaultUntouched() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try repository(root.appendingPathComponent("source"))
        _ = try await source.migrate(password: password)
        let backup = root.appendingPathComponent("backup.json")
        try source.vault.backup(to: backup)
        let destination = try repository(root.appendingPathComponent("destination")), setup = SSHVaultSetup(repository: destination)
        _ = try await destination.migrate(password: "different local password 42")
        let original = try destination.vault.encryptedSnapshot()
        setup.selectBackup(backup); setup.backupPassword = "wrong password"
        await #expect(throws: Error.self) { try await setup.validateBackup() }
        #expect(setup.backupStep == .unlock && setup.backupPreview == nil)
        setup.backupPassword = password
        try await setup.validateBackup()
        #expect(setup.backupStep == .review && !setup.canRestoreBackup)
        await #expect(throws: Error.self) { try await setup.restoreBackup() }
        #expect(try destination.vault.encryptedSnapshot() == original)
        setup.confirmReplacement = true
        setup.editBackup()
        #expect(setup.backupPassword == password && setup.backupPreview == nil && !setup.confirmReplacement)
        try await setup.validateBackup()
        setup.confirmReplacement = true
        setup.backupPassword = "another input"
        #expect(setup.backupStep == .unlock && setup.backupPreview == nil && !setup.confirmReplacement)
        setup.cancelBackup()
        #expect(setup.backupURL == nil && setup.backupPassword.isEmpty && setup.backupStep == .idle)
        #expect(try destination.vault.encryptedSnapshot() == original)
    }

    @Test func restorationChecksReviewedDigestAndReportsSuccessOnlyAfterCommit() async throws {
        let root = root(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try repository(root.appendingPathComponent("source"))
        try await source.save(.init(alias: "restored-fixture", hostname: "192.0.2.51", user: "fixture"), replacing: nil, organization: nil)
        _ = try await source.migrate(password: password)
        let backup = root.appendingPathComponent("backup.json")
        try source.vault.backup(to: backup)
        let bytes = try Data(contentsOf: backup)
        let destination = try repository(root.appendingPathComponent("destination")), setup = SSHVaultSetup(repository: destination)
        _ = try await destination.migrate(password: "different local password 42")
        let original = try destination.vault.encryptedSnapshot()
        setup.selectBackup(backup); setup.backupPassword = password
        try await setup.validateBackup(); setup.confirmReplacement = true
        try Data("changed after preview".utf8).write(to: backup)
        await #expect(throws: Error.self) { try await setup.restoreBackup() }
        #expect(setup.backupStep == .review && setup.restoredBackup == nil)
        #expect(try destination.vault.encryptedSnapshot() == original)
        try bytes.write(to: backup)
        try await setup.restoreBackup()
        #expect(setup.backupStep == .complete && setup.backupPassword.isEmpty && setup.backupPreview == nil)
        #expect(setup.restoredBackup?.hosts == 1)
        #expect(destination.managedHosts().map(\.alias) == ["restored-fixture"])
        #expect(destination.vault.payload?.sync?.enabled != true)
        let copies = try FileManager.default.contentsOfDirectory(at: destination.vault.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let retained = try #require(copies.first { $0.lastPathComponent.contains("before-restore-") })
        #expect(try Data(contentsOf: retained) == original)
    }
}
