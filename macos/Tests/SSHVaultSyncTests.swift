import Foundation
import CloudKit
import Testing
@testable import Ghostty

private final class SyncTestKeys: SSHVaultKeyStore {
    var values: [UUID: Data] = [:]
    func read(id: UUID) throws -> Data? { values[id] }
    func write(_ key: Data, id: UUID) throws { values[id] = key }
    func remove(id: UUID) throws { values.removeValue(forKey: id) }
}

@MainActor
private final class SyncTestCloud: SSHVaultSyncBackend {
    let identifier: String
    init(identifier: String = "icloud-v1") { self.identifier = identifier }
    var notification: Notification.Name?
    var accountChangeNotification: Notification.Name? { notification }
    var identity = "Development:test-account"
    var bytes: Data?
    var revision = 0
    var writes = 0
    var failAfterCommit = false
    var beforeSave: (() -> Void)?
    var beforeFetch: (() -> Void)?
    var accountError: Error?
    var revisionOverride: Data?
    var accountCalls = 0
    func account() async throws -> String {
        accountCalls += 1
        if let accountError { throw accountError }
        return identity
    }
    func fetch(account: String) async throws -> SSHSyncRemote? {
        guard account == identity else { throw SSHSyncError.accountChanged }
        beforeFetch?()
        return bytes.map { SSHSyncRemote(bytes: $0, revision: revisionOverride ?? Data(String(revision).utf8)) }
    }
    func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
        guard account == identity else { throw SSHSyncError.accountChanged }
        let expected = self.bytes == nil ? nil : Data(String(self.revision).utf8)
        guard revision == expected else { throw SSHSyncError.remoteChanged }
        beforeSave?()
        self.bytes = bytes; self.revision += 1; writes += 1
        if failAfterCommit { failAfterCommit = false; throw URLError(.networkConnectionLost) }
    }
}

@MainActor
struct SSHVaultSyncTests {
    private let password = "controlled sync password 42"

    private func fixture(_ root: URL) throws -> SSHHostRepository {
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("catalog.json")); try catalog.load()
        return SSHHostRepository(store: SSHHostStore(homeDirectory: root), catalog: catalog,
            vault: SSHVault(url: root.appendingPathComponent("vault.json"), keys: SyncTestKeys()))
    }
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-sync-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func seed(_ repo: SSHHostRepository, alias: String = "sync-host", hostname: String = "192.0.2.10") async throws {
        try await repo.save(.init(alias: alias, hostname: hostname, user: "fixture-user"), replacing: nil, organization: nil)
    }
    private func pair(_ root: URL, cloud: SyncTestCloud) async throws -> ((SSHHostRepository, SSHVaultSyncController), (SSHHostRepository, SSHVaultSyncController)) {
        let first = try fixture(root.appendingPathComponent("one"))
        try await seed(first); _ = try await first.migrate(password: password)
        let a = SSHVaultSyncController(repository: first, backend: cloud); await a.enable()
        let second = try fixture(root.appendingPathComponent("two"))
        let b = SSHVaultSyncController(repository: second, backend: cloud)
        await b.previewJoin(password: password)
        #expect(b.joinPreview != nil)
        await b.confirmJoin()
        #expect(second.vault.unlocked && b.enabled)
        return ((first, a), (second, b))
    }

    @Test func mobileAutomaticSyncWaitsForManualRecoveryAfterAuthenticationFailure() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let store = MobileHostStore(url: root.appendingPathComponent("hosts.json"))
        let backend = SyncTestCloud()
        let payload = SSHVaultPayload(catalog: .init(), hosts: [],
            sync: SSHVaultSyncState(enabled: true, backend: "icloud-v1", account: backend.identity))
        _ = try await store.vault.create(payload, password: password)
        let sync = MobileCloudSync(store: store, backend: backend)
        backend.accountError = SSHSyncFailure(kind: .authentication)
        await sync.synchronize(automatic: true)
        let calls = backend.accountCalls
        backend.accountError = nil
        await sync.synchronize(automatic: true)
        #expect(backend.accountCalls == calls && backend.writes == 0)
        await sync.synchronize()
        #expect(backend.accountCalls > calls && backend.writes == 1)
        let recoveredCalls = backend.accountCalls
        await sync.synchronize(automatic: true)
        #expect(backend.accountCalls > recoveredCalls)
        sync.suspend()
    }

    @Test func tenConvergedChecksDoNotRewriteVaultOrBackup() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, sync), _) = try await pair(root, cloud: cloud)
        await sync.synchronize()
        let files = [repo.vault.url, repo.vault.url.appendingPathExtension("bak")]
        let bytes = try files.map { try Data(contentsOf: $0) }
        let dates = try files.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let writes = cloud.writes, persistedDate = repo.vault.payload?.sync?.lastSuccess
        let checkDate = try #require(sync.lastSuccess)
        for _ in 0..<10 { await sync.synchronize() }
        #expect(sync.lastFailure == nil && sync.status.hasPrefix(L10n.tr("Up to date · \(sync.serviceName)")))
        #expect(try files.map { try Data(contentsOf: $0) } == bytes)
        #expect(try files.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } == dates)
        #expect(cloud.writes == writes && repo.vault.payload?.sync?.lastSuccess == persistedDate)
        #expect(try #require(sync.lastSuccess) > checkDate)
    }

    @Test func acceptedButLostResponseClearsPendingDurablyThenStopsWriting() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, sync), _) = try await pair(root, cloud: cloud)
        try await seed(repo, alias: "pending-host")
        cloud.failAfterCommit = true
        await sync.synchronize()
        #expect(repo.vault.payload?.sync?.pending != nil)
        let staged = try repo.vault.encryptedSnapshot(), writes = cloud.writes
        await sync.synchronize()
        #expect(sync.lastFailure == nil && repo.vault.payload?.sync?.pending == nil)
        #expect(try repo.vault.encryptedSnapshot() != staged)
        #expect(cloud.writes == writes)
        repo.vault.lock(); try await repo.vault.unlock(password: password)
        #expect(repo.vault.payload?.sync?.pending == nil)
        #expect(repo.vault.payload?.hosts.contains { $0.connection.alias == "pending-host" } == true)
        let settled = try repo.vault.encryptedSnapshot()
        await sync.synchronize()
        #expect(try repo.vault.encryptedSnapshot() == settled)
    }

    @Test func localRemovalDoesNotWriteCloudAndSameMacCanDownloadAgain() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud()
        let ((repo, sync), _) = try await pair(root, cloud: cloud)
        let remote = cloud.bytes, writes = cloud.writes
        try sync.beginLocalRemoval()
        let removal = try repo.prepareLocalRemoval(backup: root.appendingPathComponent("exports/vault.json"))
        await sync.synchronize()
        #expect(cloud.writes == writes)
        try repo.removeLocalVault(removal); sync.endLocalRemoval()
        #expect(cloud.bytes == remote && cloud.writes == writes)
        #expect(!sync.enabled && !repo.vault.exists && repo.managedHosts().isEmpty)
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview?.hostCount == 1)
        await sync.confirmJoin()
        #expect(repo.vault.unlocked && repo.managedHost(alias: "sync-host") != nil)
        #expect(cloud.bytes == remote && cloud.writes == writes)
    }

    @Test func activeSettingsObserversDoNotCancelJoinImmediatelyAfterRemoval() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud()
        let ((repo, sync), _) = try await pair(root, cloud: cloud)
        sync.start()
        try sync.beginLocalRemoval()
        let removal = try repo.prepareLocalRemoval(backup: root.appendingPathComponent("exports/observer-backup.json"))
        try repo.removeLocalVault(removal); sync.endLocalRemoval()
        // A real settings window has observers installed. Its removal event must
        // not invalidate a new join when that older event is processed later.
        sync.beginJoin()
        #expect(sync.status.hasPrefix(L10n.tr("Enter the existing \("iCloud") vault's password or recovery key to preview recovery.")))
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview?.hostCount == 1, "Join failed with active settings observers: \(sync.status)")
        await sync.confirmJoin()
        #expect(repo.vault.exists && repo.vault.unlocked)
    }

    @Test func removalCancellationKeepsSyncAndInFlightSyncBlocksRemoval() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud()
        let ((repo, sync), _) = try await pair(root, cloud: cloud)
        try sync.beginLocalRemoval(); sync.endLocalRemoval()
        #expect(sync.enabled && repo.vault.unlocked)
        var blocked = false
        cloud.beforeSave = {
            do { try sync.beginLocalRemoval() } catch { blocked = true }
        }
        defer { cloud.beforeSave = nil }
        try repo.vault.update { $0.hosts[0].connection.user = "changed" }
        await sync.synchronize()
        #expect(blocked && sync.enabled && repo.vault.exists)
    }

    @Test func debugAndReleaseRejectTheWrongCloudEnvironment() throws {
        var policy: [String: Any] = [
            "com.apple.developer.icloud-container-identifiers": [SSHVaultCloudKit.containerID],
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-environment": "Development"]
        #expect(try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "io.mamahuhu.ion.debug") == "Development")
        #expect(throws: SSHSyncError.self) { try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "io.mamahuhu.ion") }
        policy["com.apple.developer.icloud-container-environment"] = "Production"
        #expect(try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "io.mamahuhu.ion") == "Production")
        #expect(throws: SSHSyncError.self) { try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "io.mamahuhu.ion.debug") }
        #expect(throws: SSHSyncError.self) { try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "other.app") }
        policy["com.apple.developer.icloud-container-identifiers"] = ["iCloud.other"]
        #expect(throws: SSHSyncError.self) { try SSHVaultCloudKit.validateConfiguration(policy, bundleID: "io.mamahuhu.ion") }
    }

    @Test func defaultOffAndSecretsPathsAndArchiveAreNotUploaded() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), cloud = SyncTestCloud()
        try await seed(repo); _ = try await repo.migrate(password: password)
        let sync = SSHVaultSyncController(repository: repo, backend: cloud)
        await sync.synchronize(); #expect(cloud.bytes == nil)
        try repo.vault.update { value in
            value.hosts[0].connection.identityFile = "/private/local-only-key-sentinel"
            value.hosts[0].password = "password-sentinel"
            value.hosts[0].keyPassphrase = "passphrase-sentinel"
            value.migrationArchive["archive-sentinel"] = Data("old-plaintext-sentinel".utf8)
        }
        await sync.enable()
        let bytes = try #require(cloud.bytes)
        #expect(String(data: bytes, encoding: .utf8)?.contains("fixture-user") == false)
        let (_, document) = try repo.vault.openSync(bytes)
        let plaintext = try #require(String(data: SSHSyncCodec.encode(document), encoding: .utf8))
        #expect(!plaintext.contains("sentinel"))
        let body = try #require(document.entries.values.first { $0.body != nil }?.body)
        let host = try JSONDecoder().decode(SSHSyncHost.self, from: body)
        #expect(host.password == nil && host.keyPassphrase == nil && host.connection.identityFile.isEmpty)
        #expect(repo.profile(alias: "sync-host")?.password == "password-sentinel")
    }

    @Test func optInCredentialSyncAndPerDevicePrivateKeyBinding() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let first = try fixture(root.appendingPathComponent("one")), cloud = SyncTestCloud()
        try await seed(first); _ = try await first.migrate(password: password)
        try first.vault.update { value in
            value.hosts[0].authentication = .privateKey
            value.hosts[0].connection.identityFile = "/tmp/device-one-private-key"
            value.hosts[0].keyPassphrase = "explicit-share-secret"; value.hosts[0].syncCredentials = true
        }
        let a = SSHVaultSyncController(repository: first, backend: cloud); await a.enable()
        let second = try fixture(root.appendingPathComponent("two")), b = SSHVaultSyncController(repository: second, backend: cloud)
        await b.previewJoin(password: password); #expect(b.joinPreview?.missingKeys == 1)
        #expect(!second.vault.exists) // Preview must not create or replace the local vault.
        await b.confirmJoin()
        let profile = try #require(second.profile(alias: "sync-host"))
        #expect(profile.keyPassphrase == "explicit-share-secret" && profile.connection.identityFile.isEmpty && profile.requiresKeyBinding == true)
        await #expect(throws: (any Error).self) { _ = try await second.resolve(SSHHost(alias: "sync-host", source: second.store.managedConfigURL, managed: true)) }
        #expect(first.profile(alias: "sync-host")?.connection.identityFile == "/tmp/device-one-private-key")
    }

    @Test func independentOfflineChangesMergeAndDeletionDoesNotResurrect() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try await seed(one, alias: "only-one"); try await seed(two, alias: "only-two")
        await a.synchronize(); await b.synchronize(); await a.synchronize()
        #expect(Set(one.managedHosts().map(\.alias)) == ["sync-host", "only-one", "only-two"])
        let host = SSHHost(alias: "sync-host", source: one.store.managedConfigURL, managed: true)
        try await one.delete(host); await a.synchronize(); await b.synchronize()
        #expect(two.managedHost(alias: "sync-host") == nil)
        await b.synchronize(); await a.synchronize()
        #expect(one.managedHost(alias: "sync-host") == nil)
        let (_, document) = try one.vault.openSync(try #require(cloud.bytes))
        #expect(document.entries.values.contains { $0.body == nil })
    }

    @Test func sameRecordConflictRequiresExplicitChoice() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try one.vault.update { $0.hosts[0].connection.hostname = "192.0.2.11" }
        try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.12" }
        await a.synchronize(); let writes = cloud.writes
        await b.synchronize()
        #expect(b.conflicts.count == 1 && cloud.writes == writes)
        let id = try #require(b.conflicts.first?.id); b.choices[id] = true
        await b.synchronize(); await a.synchronize()
        #expect(one.managedHost(alias: "sync-host")?.hostname == "192.0.2.12")
        #expect(b.conflicts.isEmpty)
    }

    @Test func deleteEditConflictAndChangedReviewCannotUseStaleChoice() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try await one.delete(SSHHost(alias: "sync-host", source: one.store.managedConfigURL, managed: true))
        try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.12" }
        await a.synchronize(); await b.synchronize()
        let id = try #require(b.conflicts.first?.id); b.choices[id] = false
        try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.13" }
        await b.synchronize()
        #expect(b.conflicts.count == 1 && b.choices.isEmpty)
        b.choices[id] = false; await b.synchronize()
        #expect(two.managedHosts().isEmpty)
    }

    @Test func uncertainCommitKeepsNewLocalEditAndRemoteOnlyAddition() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try await seed(one, alias: "remote-only"); await a.synchronize()
        try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.20" }
        cloud.failAfterCommit = true; await b.synchronize()
        #expect(two.vault.payload?.sync?.pending != nil)
        try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.21" }
        await b.synchronize(); await a.synchronize()
        #expect(b.conflicts.isEmpty)
        #expect(two.managedHost(alias: "remote-only") != nil && one.managedHost(alias: "sync-host")?.hostname == "192.0.2.21")
    }

    @Test func accountSwitchDisableAndRemoteRemovalPreserveLocalData() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), _) = try await pair(root, cloud: cloud)
        let writes = cloud.writes
        cloud.identity = "Production:another-account"; await a.synchronize()
        #expect(cloud.writes == writes && one.managedHost(alias: "sync-host") != nil)
        cloud.identity = "Development:test-account"; cloud.bytes = nil
        await a.synchronize(); #expect(cloud.writes == writes)
        a.disable(); await a.synchronize()
        #expect(!a.enabled && one.managedHost(alias: "sync-host") != nil)
    }

    @Test func lateLockPreventsLocalCommitAndRetriesFromEncryptedPending() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), _) = try await pair(root, cloud: cloud)
        try one.vault.update { $0.hosts[0].connection.hostname = "192.0.2.31" }
        cloud.beforeSave = { one.vault.lock() }; await a.synchronize()
        #expect(!one.vault.unlocked)
        cloud.beforeSave = nil; try await one.vault.unlock(password: password)
        await a.synchronize()
        #expect(one.managedHost(alias: "sync-host")?.hostname == "192.0.2.31" && a.conflicts.isEmpty)
    }

    @Test func passwordChangePropagatesWithoutCloudPlaintextOrNewDeviceKeychain() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        let updated = "updated controlled vault password"
        try await one.vault.changePassword(updated); await a.synchronize(); await b.synchronize()
        #expect(!two.vault.localUnlockEnabled)
        two.vault.lock(); try await two.vault.unlock(password: updated)
        #expect(two.managedHost(alias: "sync-host") != nil)
        #expect(String(data: try #require(cloud.bytes), encoding: .utf8)?.contains(updated) == false)
    }

    @Test func previewWrongPasswordAndAliasCollisionDoNotReplaceLocalVault() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, _), _) = try await pair(root, cloud: cloud)
        let other = try fixture(root.appendingPathComponent("other"))
        try await seed(other, hostname: "192.0.2.99"); _ = try await other.migrate(password: password)
        let original = try other.vault.encryptedSnapshot(), sync = SSHVaultSyncController(repository: other, backend: cloud)
        await sync.previewJoin(password: "wrong")
        #expect(sync.joinPreview == nil)
        #expect(try other.vault.encryptedSnapshot() == original)
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview == nil)
        #expect(try other.vault.encryptedSnapshot() == original)
        #expect(one.managedHost(alias: "sync-host")?.hostname == "192.0.2.10")
    }

    @Test func joiningNonemptyVaultRequiresConfirmationAndRetainsBackup() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), _ = try await pair(root, cloud: cloud)
        let other = try fixture(root.appendingPathComponent("other"))
        try await seed(other, alias: "local-existing"); _ = try await other.migrate(password: password)
        let original = try other.vault.encryptedSnapshot()
        let directory = other.vault.url.deletingLastPathComponent()
        let legacy = other.vault.url.appendingPathExtension("before-icloud-join-fixture")
        try original.write(to: legacy)
        let sync = SSHVaultSyncController(repository: other, backend: cloud)
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview?.hostCount == 2 && other.managedHosts().count == 1)
        await sync.confirmJoin()
        #expect(Set(other.managedHosts().map(\.alias)) == ["sync-host", "local-existing"])
        let files = try FileManager.default.contentsOfDirectory(atPath: other.vault.url.deletingLastPathComponent().path)
        let backup = directory.appendingPathComponent(try #require(files.first { $0.contains("before-sync-join-") }))
        #expect(try Data(contentsOf: backup) == original)
        #expect(try Data(contentsOf: legacy) == original)
        let recovered = try fixture(root.appendingPathComponent("recovered"))
        for source in [legacy, backup] {
            let preview = try await recovered.vault.previewBackup(from: source, password: password)
            #expect(preview.hosts == 1)
            try await recovered.vault.restore(from: source, password: password, replaceExisting: recovered.vault.exists)
            #expect(recovered.managedHosts().map(\.alias) == ["local-existing"])
        }
    }

    @Test func corruptCiphertextAndEditingCannotOverwriteLocalOrCloud() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), _) = try await pair(root, cloud: cloud)
        let original = try one.vault.encryptedSnapshot(), writes = cloud.writes
        cloud.bytes = Data("corrupt".utf8); await a.synchronize()
        #expect((try one.vault.encryptedSnapshot()) == original && cloud.writes == writes)
        one.vault.syncEditing = true; await a.synchronize()
        #expect(cloud.writes == writes)
    }
    @Test func destinationChangeDoesNotReuseDeviceOnlyPassword() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try two.vault.update { $0.hosts[0].password = "local-only-password" }
        try one.vault.update { $0.hosts[0].connection.hostname = "192.0.2.70" }
        await a.synchronize(); await b.synchronize()
        #expect(two.managedHost(alias: "sync-host")?.hostname == "192.0.2.70")
        #expect(two.profile(alias: "sync-host")?.password == nil)
    }

    @Test func deletedHostCanBeRestoredAndSyncedWithoutReplacingOtherEdits() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((one, a), (two, b)) = try await pair(root, cloud: cloud)
        try await one.delete(SSHHost(alias: "sync-host", source: one.store.managedConfigURL, managed: true))
        await a.synchronize(); await b.synchronize()
        try await seed(two, alias: "new-local")
        let deleted = try #require(b.deletedItems.first)
        b.restoreDeleted(deleted.id)
        #expect(two.managedHost(alias: "new-local") != nil && two.managedHost(alias: "sync-host") != nil)
        await b.synchronize(); await a.synchronize()
        #expect(Set(one.managedHosts().map(\.alias)) == ["new-local", "sync-host"])
    }

    @Test func recoveryKeyJoinsAndCancelledPreviewLeavesNoVault() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), one = try fixture(root.appendingPathComponent("one"))
        try await seed(one); let recovery = try await one.migrate(password: password)
        let a = SSHVaultSyncController(repository: one, backend: cloud); await a.enable()
        let two = try fixture(root.appendingPathComponent("two")), b = SSHVaultSyncController(repository: two, backend: cloud)
        await b.previewJoin(password: recovery, recovery: true)
        #expect(b.joinPreview?.hostCount == 1 && !two.vault.exists)
        b.cancelJoin(); #expect(!two.vault.exists && b.joinPreview == nil)
        await b.previewJoin(password: recovery, recovery: true); await b.confirmJoin()
        #expect(two.managedHost(alias: "sync-host") != nil)
    }

    @Test func legacyICloudAssociationNeedsNoResetOrCloudUpload() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, original), _) = try await pair(root, cloud: cloud)
        original.stop()
        try repo.vault.update { value in
            let base = value.sync?.base
            value.sync?.targetID = nil // Old v1 payloads omit this field.
            value.sync?.pending = base
        }
        let before = try repo.vault.encryptedSnapshot()
        let old = try #require(repo.vault.payload?.sync)
        let encoded = try SSHSyncCodec.encode(old)
        #expect(try #require(String(data: encoded, encoding: .utf8)).contains("targetID") == false)
        let decoded = try JSONDecoder().decode(SSHVaultSyncState.self, from: encoded)
        #expect(decoded.targetID == nil && decoded.base == old.base && decoded.pending == old.pending)
        let sync = SSHVaultSyncController(repository: repo, backend: cloud)
        sync.start(); sync.stop()
        #expect(try repo.vault.encryptedSnapshot() == before)
        #expect(sync.target == .icloud && sync.enabled)
        let writes = cloud.writes
        await sync.synchronize()
        let after = try #require(repo.vault.payload?.sync)
        #expect(cloud.writes == writes && after.targetID == nil)
        #expect(after.base == old.base && after.header == old.header && after.account == old.account)
        #expect(repo.managedHost(alias: "sync-host") != nil)
    }

    @Test func backendSelectionRetainsCloudAndRequiresExplicitUnlink() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, original), _) = try await pair(root, cloud: cloud)
        original.stop()
        cloud.notification = SSHVaultCloudKit().accountChangeNotification
        let extensionCloud = SyncTestCloud(identifier: "fixture-provider-v1")
        let profile = SSHSyncTargetProfile(id: UUID(), provider: extensionCloud.identifier, displayName: "Fixture Cloud")
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selection.json"))
        let factory = SSHSyncBackendFactory(makeExtension: { _ in extensionCloud })
        let sync = SSHVaultSyncController(repository: repo, backend: cloud, targets: targets, factory: factory)
        sync.start()
        defer { sync.stop() }
        let remote = cloud.bytes, writes = cloud.writes
        #expect(throws: (any Error).self) { try sync.selectTarget(profile) }
        sync.disable()
        #expect(throws: (any Error).self) { try sync.selectTarget(profile) }
        sync.forgetLink()
        try sync.selectTarget(profile)
        #expect(try targets.load() == profile)
        let status = sync.status
        NotificationCenter.default.post(name: try #require(cloud.notification), object: nil)
        #expect(sync.status == status && sync.lastFailure == nil)
        await sync.enable()
        #expect(sync.enabled && sync.lastSuccess != nil && sync.serviceName == "Fixture Cloud")
        #expect(repo.vault.payload?.sync?.targetID == profile.id)
        #expect(extensionCloud.writes == 1 && cloud.writes == writes && cloud.bytes == remote)
        #expect(repo.managedHost(alias: "sync-host") != nil)
    }

    @Test func anotherProfileCannotReuseAnExistingBackendBaseline() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), cloud = SyncTestCloud(identifier: "fixture-provider-v1")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selection.json"))
        let profile = SSHSyncTargetProfile(id: UUID(), provider: cloud.identifier, displayName: "Fixture")
        try targets.save(profile)
        let sync = SSHVaultSyncController(repository: repo, backend: cloud, targets: targets)
        await sync.enable()
        let before = try repo.vault.encryptedSnapshot(), calls = cloud.accountCalls, writes = cloud.writes
        try targets.save(.init(id: UUID(), provider: cloud.identifier, displayName: "Other directory"))
        let other = SSHVaultSyncController(repository: repo, backend: cloud, targets: targets)
        await other.synchronize()
        #expect(cloud.accountCalls == calls && cloud.writes == writes)
        #expect(other.lastFailure?.kind == .targetChanged)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func unsupportedOrDamagedSelectionNeverFallsBackToICloud() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root)
        try await seed(repo); _ = try await repo.migrate(password: password)
        let before = try repo.vault.encryptedSnapshot()
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selection.json"))
        try targets.save(.init(id: UUID(), provider: "missing-provider", displayName: "Missing"))
        let missing = SSHVaultSyncController(repository: repo, targets: targets)
        await missing.enable()
        #expect(missing.lastFailure?.kind == .unsupported && !missing.enabled)
        try Data("{invalid".utf8).write(to: targets.url)
        let cloud = SyncTestCloud(), damaged = SSHVaultSyncController(repository: repo, backend: cloud, targets: targets)
        await damaged.enable()
        #expect(cloud.accountCalls == 0 && !damaged.enabled)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func profileStoreRejectsSymlinksAndFactoryRejectsWrongProvider() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selection.json"))
        #expect(try targets.load() == .icloud)
        #expect(!FileManager.default.fileExists(atPath: targets.url.path))
        try FileManager.default.createSymbolicLink(at: targets.url, withDestinationURL: root.appendingPathComponent("missing.json"))
        #expect(throws: (any Error).self) { _ = try targets.load() }
        #expect(throws: (any Error).self) { try targets.save(.icloud) }
        let factory = SSHSyncBackendFactory(makeExtension: { _ in SyncTestCloud() })
        #expect(throws: (any Error).self) {
            _ = try factory.make(.init(id: UUID(), provider: "other", displayName: "Other"))
        }
    }

    @Test func backendAccountEventDuringEnableStopsTheOldOperation() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), cloud = SyncTestCloud()
        try await seed(repo); _ = try await repo.migrate(password: password)
        cloud.notification = Notification.Name("IonSyncControlledAccount-" + UUID().uuidString)
        let sync = SSHVaultSyncController(repository: repo, backend: cloud)
        sync.start(); defer { sync.stop(); cloud.beforeFetch = nil }
        cloud.beforeFetch = { NotificationCenter.default.post(name: cloud.notification!, object: nil) }
        await sync.enable()
        #expect(!sync.enabled && cloud.writes == 0 && repo.vault.payload?.sync == nil)
        #expect(sync.lastFailure?.kind == .targetChanged)
    }

    @Test func cancellingAnInFlightJoinCannotCreateTheLocalVault() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), _ = try await pair(root, cloud: cloud)
        let repo = try fixture(root.appendingPathComponent("joining"))
        let sync = SSHVaultSyncController(repository: repo, backend: cloud)
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview != nil)
        cloud.beforeFetch = { sync.cancelJoin() }
        defer { cloud.beforeFetch = nil }
        await sync.confirmJoin()
        #expect(!repo.vault.exists && sync.joinPreview == nil)
    }

    @Test func missingRevisionIsRejectedBeforeMutatingTheBaseline() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, sync), _) = try await pair(root, cloud: cloud)
        let before = try repo.vault.encryptedSnapshot(), writes = cloud.writes
        cloud.revisionOverride = Data()
        await sync.synchronize()
        #expect(sync.lastFailure?.kind == .invalid && cloud.writes == writes)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func targetChangeDuringFetchCannotUploadOrCommitTheOldTarget() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, original), _) = try await pair(root, cloud: cloud)
        original.stop()
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selection.json"))
        let sync = SSHVaultSyncController(repository: repo, backend: cloud, targets: targets)
        try repo.vault.update { $0.hosts[0].connection.hostname = "192.0.2.55" }
        let before = try repo.vault.encryptedSnapshot(), writes = cloud.writes
        cloud.beforeFetch = {
            try? targets.save(.init(id: UUID(), provider: "other-target", displayName: "Other"))
        }
        defer { cloud.beforeFetch = nil }
        await sync.synchronize()
        #expect(sync.lastFailure?.kind == .targetChanged && cloud.writes == writes)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func lockedAndBusyControllersCannotSelectAnotherTarget() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let cloud = SyncTestCloud(), ((repo, sync), _) = try await pair(root, cloud: cloud)
        let profile = SSHSyncTargetProfile(id: UUID(), provider: "fixture-provider", displayName: "Fixture")
        sync.disable(); repo.vault.lock()
        #expect(throws: (any Error).self) { try sync.selectTarget(profile) }
        try await repo.vault.unlock(password: password)
        await sync.enable()
        var rejected = false
        cloud.beforeSave = {
            do { try sync.selectTarget(profile) } catch { rejected = true }
        }
        defer { cloud.beforeSave = nil }
        try repo.vault.update { $0.hosts[0].connection.user = "changed" }
        await sync.synchronize()
        #expect(rejected && sync.target == .icloud)
    }

    @Test func backendErrorsAreNormalizedWithoutCloudKitInTheController() {
        let cloud = SSHVaultCloudKit()
        #expect(cloud.failure(CKError(.notAuthenticated)).kind == .authentication)
        #expect(cloud.failure(CKError(.quotaExceeded)).kind == .quota)
        #expect(cloud.failure(CKError(.serverRecordChanged)).kind == .remoteChanged)
        let limited = cloud.failure(CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 30.0]))
        #expect(limited.retryAfter == 30 && !limited.requiresUserAction)
        #expect(SSHSyncFailure.classify(URLError(.timedOut)).kind == .timeout)
        #expect(SSHSyncFailure.classify(URLError(.notConnectedToInternet)).kind == .offline)
        #expect(!SSHSyncFailure.classify(SSHSyncError.localChanged).requiresUserAction)
        #expect(!SSHSyncFailure.classify(SSHVaultError.locked).requiresUserAction)
        #expect(SSHSyncFailure.classify(SSHSyncError.conflicts).kind == .conflicts)
        let sensitive = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "password-sentinel"])
        #expect(!cloud.failure(sensitive).message(service: "Fixture").contains("password-sentinel"))
    }

}

extension SSHVaultSyncTests {
    @Test func reviewedSwitchRetainsPendingBackupAndNeverUploadsBeforeEnable() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), old = SyncTestCloud(), next = SyncTestCloud(identifier: "example.webdav")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let targets = SSHSyncTargetStore(url: root.appendingPathComponent("selected.json"))
        let sync = SSHVaultSyncController(repository: repo, backend: old, targets: targets,
            factory: SSHSyncBackendFactory(makeExtension: { _ in next }))
        await sync.enable()
        let oldRemote = old.bytes, writes = old.writes
        try repo.vault.update { value in value.hosts[0].connection.user = "local-edit"; let base = value.sync?.base; value.sync?.pending = base }
        let before = try repo.vault.encryptedSnapshot()
        try sync.beginTargetSetup()
        let profile = SSHSyncTargetProfile(id: UUID(), provider: next.identifier, displayName: "WebDAV")
        let review = try await sync.reviewTarget(profile, candidate: next)
        #expect(review.relinks && review.hasPendingChanges && !review.remoteExists)
        await sync.synchronize()
        #expect(old.writes == writes && next.writes == 0)
        await #expect(throws: (any Error).self) { _ = try await sync.applyTarget(review, preservePending: false) { } }
        #expect(try targets.load() == .icloud && repo.vault.payload?.sync?.pending != nil)
        let backup = try #require(try await sync.applyTarget(review, preservePending: true) { })
        #expect(try Data(contentsOf: backup) == before)
        #expect(sync.target == profile && !sync.enabled && !sync.configuringTarget)
        #expect(repo.managedHost(alias: "sync-host")?.user == "local-edit")
        #expect(old.bytes == oldRemote && old.writes == writes && next.writes == 0)
        await sync.enable()
        #expect(sync.enabled && next.writes == 1)
    }

    @Test func failedAndCancelledTargetReviewKeepsOriginalLinkAndData() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), old = SyncTestCloud(), next = SyncTestCloud(identifier: "example.webdav")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let sync = SSHVaultSyncController(repository: repo, backend: old)
        await sync.enable()
        let before = try repo.vault.encryptedSnapshot(), remote = old.bytes, writes = old.writes
        try sync.beginTargetSetup()
        next.accountError = SSHSyncFailure(kind: .authentication)
        let profile = SSHSyncTargetProfile(id: UUID(), provider: next.identifier, displayName: "WebDAV")
        await #expect(throws: (any Error).self) { _ = try await sync.reviewTarget(profile, candidate: next) }
        next.accountError = nil
        let review = try await sync.reviewTarget(profile, candidate: next)
        sync.endTargetSetup()
        await #expect(throws: (any Error).self) { _ = try await sync.applyTarget(review, preservePending: true) { } }
        #expect(sync.target == .icloud && sync.enabled && old.bytes == remote && old.writes == writes)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func targetReviewRejectsRemoteOrLocalChangesAndCredentialSaveFailure() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), old = SyncTestCloud(), next = SyncTestCloud(identifier: "example.webdav")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let sync = SSHVaultSyncController(repository: repo, backend: old,
            factory: SSHSyncBackendFactory(makeExtension: { _ in next }))
        await sync.enable()
        let before = try repo.vault.encryptedSnapshot()
        try sync.beginTargetSetup()
        let profile = SSHSyncTargetProfile(id: UUID(), provider: next.identifier, displayName: "WebDAV")
        let review = try await sync.reviewTarget(profile, candidate: next)
        next.bytes = old.bytes
        await #expect(throws: (any Error).self) { _ = try await sync.applyTarget(review, preservePending: true) { } }
        next.bytes = nil
        await #expect(throws: (any Error).self) {
            _ = try await sync.applyTarget(review, preservePending: true) { throw SSHSyncFailure(kind: .authentication) }
        }
        #expect(sync.target == .icloud && sync.enabled && next.writes == 0)
        #expect(try repo.vault.encryptedSnapshot() == before)
        try repo.vault.update { $0.hosts[0].connection.user = "changed" }
        await #expect(throws: (any Error).self) { _ = try await sync.applyTarget(review, preservePending: true) { } }
        #expect(sync.target == .icloud && repo.managedHost(alias: "sync-host")?.user == "changed")
        sync.endTargetSetup()
    }

    @Test func refreshSameDestinationKeepsEnabledHistoryAndNoBackupIsNeeded() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), cloud = SyncTestCloud()
        try await seed(repo); _ = try await repo.migrate(password: password)
        // Supply the same fake provider through the factory; no real iCloud requests.
        let sync = SSHVaultSyncController(repository: repo, backend: cloud)
        await sync.enable()
        let before = try repo.vault.encryptedSnapshot(), writes = cloud.writes
        try sync.beginTargetSetup()
        let review = try await sync.reviewTarget(.icloud, candidate: cloud)
        #expect(!review.relinks && review.remoteExists)
        var saved = false
        #expect(try await sync.applyTarget(review, preservePending: false) { saved = true } == nil)
        #expect(saved && sync.enabled && cloud.writes == writes)
        #expect(try repo.vault.encryptedSnapshot() == before)
    }

    @Test func targetSetupBlocksJoinRemovalEditingAndLockInvalidatesReview() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let repo = try fixture(root), old = SyncTestCloud(), next = SyncTestCloud(identifier: "example.webdav")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let sync = SSHVaultSyncController(repository: repo, backend: old,
            factory: SSHSyncBackendFactory(makeExtension: { _ in next }))
        sync.start()
        repo.vault.syncEditing = true
        #expect(throws: (any Error).self) { try sync.beginTargetSetup() }
        repo.vault.syncEditing = false
        try sync.beginTargetSetup()
        #expect(throws: (any Error).self) { try sync.beginLocalRemoval() }
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview == nil)
        let profile = SSHSyncTargetProfile(id: UUID(), provider: next.identifier, displayName: "WebDAV")
        let review = try await sync.reviewTarget(profile, candidate: next)
        repo.vault.lock()
        await #expect(throws: (any Error).self) { _ = try await sync.applyTarget(review, preservePending: true) { } }
        #expect(sync.target == .icloud && !repo.vault.unlocked && next.writes == 0)
        sync.endTargetSetup(); sync.stop()
    }

    @Test func switchAfterRemovalCanRecoverFromAnotherProviderWithoutCreatingVaultFirst() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let remote = SyncTestCloud(identifier: "example.webdav"), source = try fixture(root.appendingPathComponent("source"))
        try await seed(source); _ = try await source.migrate(password: password)
        let profile = SSHSyncTargetProfile(id: UUID(), provider: remote.identifier, displayName: "WebDAV")
        let sourceTargets = SSHSyncTargetStore(url: root.appendingPathComponent("source/selected.json")); try sourceTargets.save(profile)
        let upload = SSHVaultSyncController(repository: source, backend: remote, targets: sourceTargets)
        await upload.enable()
        let bytes = remote.bytes, writes = remote.writes
        let target = try fixture(root.appendingPathComponent("recovery"))
        let sync = SSHVaultSyncController(repository: target, backend: SyncTestCloud(),
            factory: SSHSyncBackendFactory(makeExtension: { _ in remote }))
        try sync.beginTargetSetup()
        let review = try await sync.reviewTarget(profile, candidate: remote)
        #expect(review.remoteExists && review.relinks)
        _ = try await sync.applyTarget(review, preservePending: false) { }
        #expect(!target.vault.exists && !sync.enabled)
        await sync.previewJoin(password: password)
        #expect(sync.joinPreview?.hostCount == 1)
        await sync.confirmJoin()
        #expect(target.vault.unlocked && sync.enabled && target.managedHost(alias: "sync-host") != nil)
        #expect(remote.bytes == bytes && remote.writes == writes)
    }
}

extension SSHVaultSyncTests {
    @Test func selectionPersistenceFailureRestoresEncryptedHistoryAndOriginalLink() async throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        let selectionFolder = root.appendingPathComponent("selection")
        let targets = SSHSyncTargetStore(url: selectionFolder.appendingPathComponent("selected.json"))
        try targets.save(.icloud)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: selectionFolder.path) }
        let repo = try fixture(root), old = SyncTestCloud(), next = SyncTestCloud(identifier: "example.webdav")
        try await seed(repo); _ = try await repo.migrate(password: password)
        let sync = SSHVaultSyncController(repository: repo, backend: old, targets: targets,
            factory: SSHSyncBackendFactory(makeExtension: { _ in next }))
        await sync.enable()
        let before = try repo.vault.encryptedSnapshot(), oldRemote = old.bytes, writes = old.writes
        try sync.beginTargetSetup()
        let profile = SSHSyncTargetProfile(id: UUID(), provider: next.identifier, displayName: "WebDAV")
        let review = try await sync.reviewTarget(profile, candidate: next)
        await #expect(throws: (any Error).self) {
            _ = try await sync.applyTarget(review, preservePending: true) {
                // Reads still work. Atomic selection persistence fails after the encrypted
                // vault has been staged, exercising rollback rather than only preflight.
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: selectionFolder.path)
            }
        }
        #expect(try repo.vault.encryptedSnapshot() == before)
        #expect(try targets.load() == .icloud && sync.target == .icloud && sync.enabled)
        #expect(old.bytes == oldRemote && old.writes == writes && next.writes == 0)
        sync.endTargetSetup()
    }
}
