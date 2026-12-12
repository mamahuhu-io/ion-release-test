import CryptoKit
import Foundation
import LocalAuthentication
import Testing
@testable import Ghostty

private final class VaultTestKeys: SSHVaultKeyStore {
    var data: [UUID: Data] = [:]
    var legacy = false
    var refuseRead = false
    var refuseRemoval = false
    func contains(id: UUID) throws -> Bool { data[id] != nil }
    func read(id: UUID) throws -> Data? {
        if refuseRead { throw SSHVaultError.invalidPassword }
        return data[id]
    }
    func removeLegacy(id: UUID) throws { legacy = false }
    func write(_ key: Data, id: UUID) throws { data[id] = key }
    func remove(id: UUID) throws {
        if refuseRemoval { throw SSHVaultError.changed }
        data.removeValue(forKey: id); legacy = false
    }
    func removeProtected(id: UUID) throws { data.removeValue(forKey: id) }
}

@MainActor
struct SSHVaultTests {
    private let password = "test-only vault password 42"
    private func fixture(autoLock: Double = 300) throws -> (URL, SSHHostRepository, VaultTestKeys) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ion-vault-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let catalog = SSHHostCatalog(url: root.appendingPathComponent("state/catalog-v1.json"))
        try catalog.load()
        let keys = VaultTestKeys(), vault = SSHVault(url: root.appendingPathComponent("state/vault.json"), keys: keys, autoLockSeconds: autoLock)
        return (root, SSHHostRepository(store: SSHHostStore(homeDirectory: root, isolatedConfiguration: true), catalog: catalog, vault: vault), keys)
    }
    private func seed(_ repo: SSHHostRepository) async throws {
        try await repo.save(.init(alias: "vault-test-host", hostname: "192.0.2.199", user: "vault-sentinel-user"), replacing: nil, organization: nil)
    }

    @Test func hostManagerExposesSystemUnlockAndSecurityWithoutChangingEnrollment() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock()
        let enrolledKeys = keys.data
        let model = SSHHostManagerModel(repository: repo)
        repo.vault.lock()
        #expect(model.vaultAccess == .lockedWithSystemAuthentication)
        model.reload()
        #expect(model.errorMessage == nil && model.hosts.isEmpty)
        model.openVaultSecurity()
        #expect(model.showingVault && model.vaultPage == .overview)
        #expect(!repo.vault.unlocked && keys.data == enrolledKeys)
        var passwordPrompts = 0
        try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "host manager regression", password: { _ in
            passwordPrompts += 1; return password
        }, system: { try await $0.unlockUsingLocalAuthentication() })
        #expect(model.vaultAccess == .unlocked && passwordPrompts == 0)
        model.openVaultSecurity()
        #expect(model.showingVault && model.vaultPage == .security)
        #expect(keys.data == enrolledKeys)
        repo.vault.lock()
        #expect(model.vaultAccess == .lockedWithSystemAuthentication)
        model.showingVault = false
        model.createHost()
        #expect(model.showingVault && model.vaultPage == .overview && model.editor == nil)
    }

    @Test func hostManagerKeepsPasswordAndCreationRoutesAvailableWithoutLocalAuthentication() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let model = SSHHostManagerModel(repository: repo)
        #expect(model.vaultAccess == .notCreated)
        model.openVaultSecurity()
        #expect(model.showingVault && model.vaultPage == .overview)
        try await seed(repo); _ = try await repo.migrate(password: password); repo.vault.lock()
        #expect(model.vaultAccess == .lockedWithPassword)
        model.openVault()
        #expect(model.showingVault && model.vaultPage == .overview)
        try await repo.vault.unlock(password: password)
        model.openVaultSecurity()
        #expect(model.vaultAccess == .unlocked && model.vaultPage == .security)
        #expect(!repo.vault.localUnlockEnabled)
    }

    @Test func removeLocalVaultKeepsBackupAndExternalFilesAndCanRestore() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock()
        let external = try Data(contentsOf: repo.store.mainConfigURL)
        let managed = try Data(contentsOf: repo.store.managedConfigURL)
        let backup = root.appendingPathComponent("exports/before-removal.json")
        let removal = try repo.prepareLocalRemoval(backup: backup)
        try repo.removeLocalVault(removal)
        #expect(!repo.vault.exists && !repo.vault.unlocked && keys.data.isEmpty)
        #expect(repo.managedHosts().isEmpty && repo.catalog.document.hosts.isEmpty)
        #expect(try Data(contentsOf: repo.store.mainConfigURL) == external)
        #expect(!FileManager.default.fileExists(atPath: repo.store.managedConfigURL.path))
        #expect(try Data(contentsOf: removal.archive.appendingPathComponent("2-ion.conf")) == managed)
        let preview = try await repo.vault.previewBackup(from: backup, password: password)
        #expect(preview.hosts == 1)
        try await repo.restoreBackup(from: backup, password: password, replace: false, expectedDigest: preview.digest)
        #expect(repo.vault.unlocked && repo.managedHost(alias: "vault-test-host") != nil)
        #expect(!repo.vault.localUnlockEnabled)
    }

    @Test func removalRejectsChangedBackupOrLocalStateAndUnsafeBackupDestination() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        #expect(throws: (any Error).self) { try repo.prepareLocalRemoval(backup: repo.catalog.url) }
        let backup = root.appendingPathComponent("exports/before-removal.json")
        var removal = try repo.prepareLocalRemoval(backup: backup)
        try Data("changed backup".utf8).write(to: backup)
        #expect(throws: (any Error).self) { try repo.removeLocalVault(removal) }
        #expect(repo.vault.exists && repo.vault.unlocked)
        removal = try repo.prepareLocalRemoval(backup: backup)
        try repo.vault.update { $0.hosts[0].connection.user = "new-user" }
        #expect(throws: (any Error).self) { try repo.removeLocalVault(removal) }
        removal = try repo.prepareLocalRemoval(backup: backup)
        let oldManaged = try Data(contentsOf: repo.store.managedConfigURL)
        try Data("# changed externally".utf8).write(to: repo.store.managedConfigURL)
        #expect(throws: (any Error).self) { try repo.removeLocalVault(removal) }
        #expect(repo.vault.exists && repo.vault.unlocked)
        #expect(try Data(contentsOf: removal.backup) == repo.vault.encryptedSnapshot())
        try oldManaged.write(to: repo.store.managedConfigURL)
        repo.vault.lock()
        #expect(throws: (any Error).self) { try repo.removeLocalVault(removal) }
    }

    @Test func failedKeyRemovalRestoresActiveLocalFiles() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock()
        let managed = try Data(contentsOf: repo.store.managedConfigURL)
        let catalog = try Data(contentsOf: repo.catalog.url)
        let removal = try repo.prepareLocalRemoval(backup: root.appendingPathComponent("exports/vault.json"))
        keys.refuseRemoval = true
        #expect(throws: (any Error).self) { try repo.removeLocalVault(removal) }
        #expect(repo.vault.exists && repo.vault.unlocked && !keys.data.isEmpty)
        #expect(try Data(contentsOf: repo.store.managedConfigURL) == managed)
        #expect(try Data(contentsOf: repo.catalog.url) == catalog)
    }

    @Test func localAuthenticationCancellationCannotUnlockOrEnable() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        await #expect(throws: CancellationError.self) {
            try await repo.vault.enableLocalUnlock(authenticate: { _ in throw CancellationError() })
        }
        #expect(keys.data.isEmpty && !repo.vault.localUnlockEnabled)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        var askedPassword = false
        await #expect(throws: CancellationError.self) {
            try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "test", password: { _ in askedPassword = true; return password },
                system: { _ in throw CancellationError() })
        }
        #expect(!askedPassword && !repo.vault.unlocked)
    }

    @Test func connectionUnlockUsesPasswordWhenNotEnrolledAndRejectsWrongPassword() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password); repo.vault.lock()
        let coordinator = SSHVaultUnlockCoordinator()
        await #expect(throws: (any Error).self) {
            try await coordinator.unlock(repo.vault, reason: "test", password: { _ in "wrong" })
        }
        #expect(!repo.vault.unlocked)
        try await coordinator.unlock(repo.vault, reason: "test", password: { _ in password })
        #expect(repo.vault.unlocked)
    }

    @Test func failedSystemAuthenticationOffersExplicitVaultPasswordFallback() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        var offered = false
        try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "test", password: { error in
            offered = error != nil; return password
        }, system: { _ in throw SSHVaultError.missing })
        #expect(offered && repo.vault.unlocked)
    }

    @Test func lockingWhileEnablingRejectsLateAuthentication() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        await #expect(throws: CancellationError.self) {
            try await repo.vault.enableLocalUnlock(authenticate: { _ in repo.vault.lock() })
        }
        #expect(keys.data.isEmpty && !repo.vault.unlocked)
    }

    @Test func concurrentConnectionsShareOneAuthenticationAndCancelIndependently() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        let coordinator = SSHVaultUnlockCoordinator()
        var calls = 0
        let authenticate: (SSHVault) async throws -> Void = { vault in
            calls += 1
            try await Task.sleep(for: .milliseconds(100))
            try await vault.unlockUsingLocalAuthentication()
        }
        let first = Task { try await coordinator.unlock(repo.vault, reason: "first", system: authenticate) }
        let second = Task { try await coordinator.unlock(repo.vault, reason: "second", system: authenticate) }
        try await Task.sleep(for: .milliseconds(20)); first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        try await second.value
        #expect(calls == 1 && repo.vault.unlocked)
    }

    @Test func cancellingLastConnectionCancelsAuthenticationWithoutPasswordFallback() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        var passwordRequests = 0
        let task = Task {
            try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "cancel", password: { _ in passwordRequests += 1; return password }, system: { _ in
                try await Task.sleep(for: .seconds(10))
            })
        }
        try await Task.sleep(for: .milliseconds(20)); task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(passwordRequests == 0 && !repo.vault.unlocked)
    }

    @Test func localEnrollmentVerifiesProtectedKeyBeforeRemovingLegacyAndRollsBackFailure() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        keys.legacy = true; keys.refuseRead = true
        await #expect(throws: (any Error).self) { try await repo.vault.enableLocalUnlock() }
        #expect(keys.data.isEmpty && keys.legacy && !repo.vault.localUnlockEnabled)
        keys.refuseRead = false
        try await repo.vault.enableLocalUnlock()
        #expect(!keys.data.isEmpty && !keys.legacy && repo.vault.localUnlockEnabled)
        try repo.vault.disableLocalUnlock()
        #expect(keys.data.isEmpty && !repo.vault.localUnlockEnabled)
    }

    @Test func explicitLockCancelsPendingConnectionAuthentication() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        let task = Task {
            try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "lock race", system: { vault in
                try await Task.sleep(for: .seconds(10))
                try await vault.unlockUsingLocalAuthentication()
            })
        }
        try await Task.sleep(for: .milliseconds(20)); repo.vault.lock()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!repo.vault.unlocked)
    }

    @Test(arguments: [false, true])
    func terminalBridgeUnlocksEncryptedAliasBeforeResolvingConnection(explicit: Bool) async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password); repo.vault.lock()
        let coordinator = SSHVaultUnlockCoordinator(), manager = SSHSessionManager(monitorsAutomatically: false)
        var prompts = 0
        let bridge = SSHCommandLineBridge(manager: manager, monitorsAutomatically: false,
            resolve: { try await repo.resolveAlias($0) }, configure: { manager.attachConfiguration(try repo.configure($0)) }, denyFallback: { repo.vault.exists },
            requiresUnlock: { !repo.vault.unlocked }, unlock: { _ in
                try await coordinator.unlock(repo.vault, reason: "terminal test", password: { _ in prompts += 1; return password })
            }, route: { repo.commandLineHost($0) })
        defer { bridge.shutdown(); manager.shutdown() }
        let surface = UUID(), environment = try bridge.environment(surfaceID: surface)
        let request = URL(fileURLWithPath: environment["ION_SSH_BRIDGE"]!).appendingPathComponent("request-test")
        try FileManager.default.createDirectory(at: request, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data((explicit ? "vault:vault-test-host" : "vault-test-host").utf8).write(to: request.appendingPathComponent("alias"))
        bridge.poll()
        for _ in 0..<1000 {
            if FileManager.default.fileExists(atPath: request.appendingPathComponent("response").path) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(repo.vault.unlocked && prompts == 1)
        let session = try #require(manager.session(for: surface))
        #expect(session.destination?.hostname == "192.0.2.199")
        #expect(session.destination?.vaultConfigurationIdentity != nil && session.configurationFile != nil)
        #expect(FileManager.default.fileExists(atPath: request.appendingPathComponent("response").path))
    }

    @Test func sameAliasKeepsExternalAndVaultDestinationsAndCredentialsSeparate() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try repo.vault.update {
            $0.hosts[0].authentication = .password
            $0.hosts[0].password = "vault-only-fixture-secret"
        }
        let externalConfig = "Host vault-test-host\n  HostName 192.0.2.200\n  User external-user\n"
        try Data(externalConfig.utf8).write(to: repo.store.mainConfigURL)
        let external = SSHHost(alias: "vault-test-host", source: repo.store.mainConfigURL)
        let encrypted = SSHHost(alias: "vault-test-host", source: repo.store.managedConfigURL, managed: true)
        let matching = repo.hosts().filter { $0.alias == "vault-test-host" }
        #expect(matching.count == 2 && Set(matching.map(\.id)).count == 2)
        #expect(matching.contains(external) && matching.contains(encrypted))
        let manager = SSHSessionManager(monitorsAutomatically: false)
        defer { manager.shutdown() }
        for locked in [false, true] {
            if locked { repo.vault.lock() }
            let destination = try await repo.resolveAlias(external)
            #expect(destination.hostname == "192.0.2.200" && destination.user == "external-user")
            #expect(destination.vaultConfigurationIdentity == nil)
            let session = try repo.configure(manager.prepare(host: external, destination: destination))
            #expect(session.authenticationEnvironment.isEmpty && session.authenticationPrelude.isEmpty)
            if locked {
                await #expect(throws: SSHVaultError.locked) { try await repo.resolveAlias(encrypted) }
                #expect(repo.hosts() == [external])
                #expect(!repo.vault.unlocked)
            } else {
                let vaultDestination = try await repo.resolveAlias(encrypted)
                #expect(vaultDestination.hostname == "192.0.2.199" && vaultDestination.user == "vault-sentinel-user")
                #expect(vaultDestination.vaultConfigurationIdentity != nil)
                let vaultSession = try repo.configure(manager.prepare(host: encrypted, destination: vaultDestination))
                #expect(vaultSession.configurationFile != session.configurationFile)
                #expect(!vaultSession.authenticationEnvironment.isEmpty)
            }
        }
        try await repo.vault.unlock(password: password)
        let destination = try await repo.resolve(external)
        let session = try manager.prepare(host: external, destination: destination)
        repo.vault.lock()
        #expect(try repo.configure(session).authenticationEnvironment.isEmpty)
        let model = SSHHostManagerModel(repository: repo)
        model.recordConnection(external)
        #expect(!model.showingVault && !repo.vault.unlocked)
    }

    @Test func explicitVaultAliasCannotResolveExternalWhenVaultOrEntryIsMissing() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo)
        let explicit = SSHHost(alias: "missing", source: repo.store.managedConfigURL, managed: true)
        await #expect(throws: (any Error).self) { try await repo.resolveAlias(explicit) }
        _ = try await repo.migrate(password: password)
        try Data("Host missing\n  HostName 192.0.2.200\n  User external-user\n".utf8).write(to: repo.store.mainConfigURL)
        await #expect(throws: (any Error).self) { try await repo.resolveAlias(explicit) }
        let external = SSHHost(alias: "missing", source: repo.store.mainConfigURL)
        #expect(try await repo.resolveAlias(external).hostname == "192.0.2.200")
    }

    @Test func ordinaryCommandRoutesUniqueVaultAliasesAndExternalCollisionsInBothLockStates() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try Data("Host *\n  ServerAliveInterval 30\nHost external-only\n  HostName 192.0.2.201\nHost same-name\n  HostName 192.0.2.202\n".utf8).write(to: repo.store.mainConfigURL)
        try repo.vault.update { $0.hosts.append(SSHVaultHost(connection: .init(alias: "same-name", hostname: "192.0.2.203", user: "vault-user"))) }
        let manager = SSHSessionManager(monitorsAutomatically: false)
        defer { manager.shutdown() }
        for locked in [false, true] {
            if locked { repo.vault.lock() }
            let request = SSHHost(alias: "vault-test-host", source: repo.store.mainConfigURL)
            let vaultHost = repo.commandLineHost(request)
            #expect(vaultHost.managed && vaultHost.alias == request.alias)
            if !locked {
                #expect(try await repo.resolveAlias(vaultHost).hostname == "192.0.2.199")
            }
            for alias in ["external-only", "same-name"] {
                let external = repo.commandLineHost(SSHHost(alias: alias, source: repo.store.mainConfigURL))
                #expect(!external.managed)
                let destination = try await repo.resolveAlias(external)
                #expect(destination.hostname == (alias == "same-name" ? "192.0.2.202" : "192.0.2.201"))
                let session = try repo.configure(manager.prepare(host: external, destination: destination))
                #expect(destination.vaultConfigurationIdentity == nil && session.authenticationEnvironment.isEmpty)
            }
            let explicit = SSHHost(alias: "same-name", source: repo.store.mainConfigURL, managed: true)
            #expect(repo.commandLineHost(explicit).managed)
            #expect(repo.vault.unlocked == !locked)
        }
    }

    @Test func cancelledPasswordDerivationCannotUnlockVaultLater() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password); repo.vault.lock()
        // Queue the cancellation waiter before derivation suspends the actor.
        // A 1 ms timer can fire after derivation finishes under parallel CPU load.
        var attempt: Task<Void, Error>?
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            attempt = Task { started.resume(); try await repo.vault.unlock(password: password) }
        }
        let task = try #require(attempt); task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!repo.vault.unlocked)
    }

    @Test func reissuingRecoveryKeepsPasswordAndInvalidatesOldRecovery() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo)
        let old = try await repo.migrate(password: password)
        let payload = repo.vault.payload
        let replacement = try repo.vault.renewRecoveryKey()
        let bytes = try repo.vault.encryptedSnapshot()
        #expect(replacement != old && repo.vault.payload == payload)
        #expect(throws: SSHVaultError.self) { try SSHVaultCrypto.recover(bytes, recovery: old) }
        #expect(try SSHVaultCrypto.recover(bytes, recovery: replacement) == SSHVaultCrypto.unlock(bytes, password: password))
    }

    @Test func reopeningVaultPreservesLocalEnrollmentButStartsLocked() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        let reopened = SSHVault(url: repo.vault.url, keys: keys)
        defer { reopened.lock() }
        #expect(!reopened.unlocked && reopened.localUnlockEnabled)
        try await reopened.unlockUsingLocalAuthentication()
        #expect(reopened.unlocked && reopened.payload?.hosts.first?.connection.alias == "vault-test-host")
    }

    @Test func missingLocalKeyFallsBackToVaultPasswordWithoutChangingCiphertext() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock(); keys.data.removeAll()
        let original = try Data(contentsOf: repo.vault.url)
        var passwords = 0
        try await SSHVaultUnlockCoordinator().unlock(repo.vault, reason: "lost device key", password: { _ in
            passwords += 1; return password
        }, system: { _ in Issue.record("System auth requested for missing local key") })
        #expect(passwords == 1 && repo.vault.unlocked && !repo.vault.localUnlockEnabled)
        #expect(try Data(contentsOf: repo.vault.url) == original)
    }

    @Test func restoredDifferentVaultCannotUsePreviousDeviceKeyAndKeepsPasswordRecovery() async throws {
        let (root, repo, keys) = try fixture(), (otherRoot, other, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: otherRoot) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await repo.vault.enableLocalUnlock()
        let enrolledKeys = keys.data
        try await seed(other); _ = try await other.migrate(password: password)
        try other.vault.update { $0.hosts[0].connection.user = "restored-user" }
        let backup = otherRoot.appendingPathComponent("restore-test.json")
        try other.vault.backup(to: backup)
        let preview = try await repo.vault.previewBackup(from: backup, password: password)
        try await repo.restoreBackup(from: backup, password: password, replace: true, expectedDigest: preview.digest)
        #expect(!repo.vault.localUnlockEnabled && keys.data == enrolledKeys)
        repo.vault.lock()
        await #expect(throws: (any Error).self) { try await repo.vault.unlockUsingLocalAuthentication() }
        #expect(!repo.vault.unlocked)
        try await repo.vault.unlock(password: password)
        #expect(repo.vault.payload?.hosts[0].connection.user == "restored-user")
        let files = try FileManager.default.contentsOfDirectory(atPath: repo.vault.url.deletingLastPathComponent().path)
        #expect(files.contains { $0.contains("before-restore-") })
    }

    @Test func restoreDisablesSyncBeforeReplacingAndPreparationFailurePreservesOldVault() async throws {
        let (root, repo, _) = try fixture(), (otherRoot, other, _) = try fixture()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: otherRoot) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        try await seed(other); _ = try await other.migrate(password: password)
        try other.vault.update { $0.sync = SSHVaultSyncState(enabled: true, backend: "icloud-v1", account: "Development:test-account") }
        let backup = otherRoot.appendingPathComponent("sync-backup.json")
        try other.vault.backup(to: backup)
        let before = try repo.vault.encryptedSnapshot()
        await #expect(throws: SSHVaultError.self) {
            try await repo.vault.restore(from: backup, password: password, replaceExisting: true) { _ in
                throw SSHVaultError.changed
            }
        }
        #expect(try repo.vault.encryptedSnapshot() == before)
        try await repo.restoreBackup(from: backup, password: password, replace: true)
        #expect(repo.vault.payload?.sync?.enabled == false)
        repo.vault.lock(); try await repo.vault.unlock(password: password)
        #expect(repo.vault.payload?.sync?.enabled == false)
        #expect(try Data(contentsOf: backup) == other.vault.encryptedSnapshot())
    }

    @Test func pbkdf2MatchesIndependentSHA256Vector() throws {
        let key = try SSHVaultCrypto.derive("password", salt: Data("0123456789abcdef".utf8), iterations: 100000)
        let hex = key.withUnsafeBytes { Data($0).map { String(format: "%02x", $0) }.joined() }
        #expect(hex == "a75190a792cd59d6d9c8c3a63b11c276ad449972b7886e1c2d819c286053366f")
    }

    @Test func independentPythonEnvelopeMatchesSwiftPasswordRecoveryAndPayload() throws {
        let root = try #require(ProcessInfo.processInfo.environment["ION_PROJECT_ROOT"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: root).appendingPathComponent("test/macos/ssh-vault-v1-vector.json"))
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let envelopeData = try JSONSerialization.data(withJSONObject: object["envelope"]!)
        let password = try #require(object["password"] as? String), recovery = try #require(object["recovery_key"] as? String)
        let key = try SSHVaultCrypto.unlock(envelopeData, password: password)
        #expect(key.map { String(format: "%02x", $0) }.joined() == object["data_key"] as? String)
        #expect(try SSHVaultCrypto.recover(envelopeData, recovery: recovery) == key)
        let envelope = try SSHVaultCrypto.decode(envelopeData)
        let clear = try SSHVaultCrypto.open(envelope.ciphertext, key: SymmetricKey(data: key), id: envelope.id, kind: "payload")
        let payload = try JSONDecoder().decode(SSHVaultPayload.self, from: clear)
        #expect(payload.catalog.id.uuidString == "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE" && payload.hosts.isEmpty)
    }

    @Test func migrationEncryptsMetadataAndCredentialsAndOnlyExplicitlyCleansOwnedFiles() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo)
        let id = try #require(repo.catalog.document.hosts.first?.id)
        let recovery = try await repo.migrate(password: password)
        #expect(recovery.count == 64 && repo.vault.unlocked)
        #expect(FileManager.default.fileExists(atPath: repo.store.managedConfigURL.path))
        let profile = SSHVaultHost(connection: repo.managedHosts()[0], authentication: .password, password: "sentinel-login-secret-987")
        try await repo.save(profile.connection, replacing: profile.connection.alias, organization: nil, profile: profile)
        #expect(repo.catalog.document.hosts.first?.id == id)
        try repo.removeMigratedPlaintext()
        #expect(!FileManager.default.fileExists(atPath: repo.store.managedConfigURL.path))
        #expect(!FileManager.default.fileExists(atPath: repo.catalog.url.path))
        #expect(FileManager.default.fileExists(atPath: repo.store.mainConfigURL.path))
        for file in try FileManager.default.contentsOfDirectory(at: repo.vault.url.deletingLastPathComponent(), includingPropertiesForKeys: nil) {
            let data = try Data(contentsOf: file)
            for secret in ["sentinel-login-secret-987", "vault-sentinel-user", "192.0.2.199"] { #expect(data.range(of: Data(secret.utf8)) == nil) }
        }
        repo.vault.lock(); try repo.catalog.loadIfUnlockedForTests()
        #expect(repo.vault.payload == nil && repo.hosts().allSatisfy { !$0.managed })
        await #expect(throws: (any Error).self) { try await repo.vault.unlock(password: "incorrect-password") }
        #expect(!repo.vault.unlocked)
        try await repo.vault.unlock(password: password); try repo.catalog.load()
        #expect(repo.profile(alias: "vault-test-host")?.password == "sentinel-login-secret-987")
        let destination = try await repo.resolve(repo.hosts()[0])
        #expect(destination.hostname == "192.0.2.199" && destination.user == "vault-sentinel-user")
    }

    @Test func recoveryRewrapsPasswordAndBackupsKeepTheirOriginalPassword() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo)
        let recovery = try await repo.migrate(password: password)
        let backup = root.appendingPathComponent("backup.json"); try repo.vault.backup(to: backup)
        repo.vault.lock()
        try await repo.vault.recover(recovery: recovery, newPassword: "replacement password 123")
        repo.vault.lock()
        await #expect(throws: (any Error).self) { try await repo.vault.unlock(password: password) }
        try await repo.vault.unlock(password: "replacement password 123")
        let oldBytes = try Data(contentsOf: backup)
        #expect(try SSHVaultCrypto.unlock(oldBytes, password: password).count == 32)
        #expect(throws: (any Error).self) { try SSHVaultCrypto.unlock(oldBytes, password: "replacement password 123") }
    }

    @Test func keychainIsOptInDeviceLocalAndCanBeForgotten() async throws {
        let (root, repo, keys) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        #expect(keys.data.isEmpty)
        try await repo.vault.enableLocalUnlock(); repo.vault.lock()
        try await repo.vault.unlockUsingLocalAuthentication(); #expect(repo.vault.unlocked)
        try repo.vault.disableLocalUnlock(); repo.vault.lock()
        await #expect(throws: (any Error).self) { try await repo.vault.unlockUsingLocalAuthentication() }
        #expect(keys.data.isEmpty && !repo.vault.unlocked)
    }

    @Test func corruptionTamperedIdentityAndExternalWritesFailClosed() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        let original = try Data(contentsOf: repo.vault.url)
        var damaged = try SSHVaultCrypto.decode(original); damaged.id = UUID()
        try JSONEncoder().encode(damaged).write(to: repo.vault.url)
        #expect(throws: (any Error).self) { try repo.vault.update { $0.hosts = [] } }
        repo.vault.lock()
        await #expect(throws: (any Error).self) { try await repo.vault.unlock(password: password) }
        #expect(!repo.vault.unlocked)
        damaged = try SSHVaultCrypto.decode(original); damaged.iterations = Int.max
        #expect(throws: (any Error).self) { try SSHVaultCrypto.decode(JSONEncoder().encode(damaged)) }
    }

    @Test func validatedRestoreKeepsExistingEncryptedDataOnWrongPassword() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        let backup = root.appendingPathComponent("backup.json"); try repo.vault.backup(to: backup)
        let original = try Data(contentsOf: repo.vault.url)
        await #expect(throws: (any Error).self) { try await repo.vault.restore(from: backup, password: "wrong", replaceExisting: true) }
        #expect(try Data(contentsOf: repo.vault.url) == original)
        let preview = try await repo.vault.previewBackup(from: backup, password: password)
        #expect(preview.hosts == 1)
        await #expect(throws: (any Error).self) {
            try await repo.vault.restore(from: backup, password: password, replaceExisting: true, expectedDigest: Data(repeating: 0, count: 32))
        }
        #expect(try Data(contentsOf: repo.vault.url) == original)
        try repo.vault.update { $0.hosts[0].connection.user = "changed" }
        try await repo.vault.restore(from: backup, password: password, replaceExisting: true, expectedDigest: preview.digest)
        #expect(repo.vault.payload?.hosts[0].connection.user == "vault-sentinel-user")
    }

    @Test func inactivityLocksWithoutAffectingSessionFiles() async throws {
        let (root, repo, _) = try fixture(autoLock: 0.05); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        let session = try SSHSession.create(alias: "vault-test-host"); defer { session.removeDirectory() }
        for _ in 0..<200 {
            if !repo.vault.unlocked { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!repo.vault.unlocked)
        #expect(FileManager.default.fileExists(atPath: session.directory.path))
    }

    @Test func encryptedImportUndoKeepsUUIDsAndCannotOverwriteLaterEdits() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password); try repo.removeMigratedPlaintext()
        let original = repo.catalog.document
        try await repo.importHosts([.init(alias: "new", hostname: "192.0.2.10", user: "")], groupID: nil)
        #expect(repo.canUndoImport && repo.managedHosts().count == 2)
        try repo.revertImport()
        #expect(repo.catalog.document == original && repo.managedHosts().count == 1)
        #expect(!FileManager.default.fileExists(atPath: repo.store.managedConfigURL.path))
        try await repo.importHosts([.init(alias: "new", hostname: "192.0.2.10", user: "")], groupID: nil)
        try repo.catalog.saveGroup(.init(name: "Later edit"))
        #expect(throws: (any Error).self) { try repo.revertImport() }
        #expect(repo.catalog.document.groups.count == 1)
    }

    @Test func lockDuringCreationPreventsCommitAndShortPasswordsAreRejected() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let payload = SSHVaultPayload(catalog: repo.catalog.document, hosts: [])
        await #expect(throws: (any Error).self) { try await repo.vault.create(payload, password: "short") }
        await #expect(throws: CancellationError.self) { try await repo.vault.create(payload, password: password, beforeCommit: { repo.vault.lock() }) }
        #expect(!repo.vault.exists && !repo.vault.unlocked)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ION_VAULT_TEST_KEYCHAIN"] == "1"))
    func realProtectedKeychainRefusesNoninteractiveSecretRead() throws {
        let keys = SSHVaultKeychain(service: "io.mamahuhu.ion.vault-test." + UUID().uuidString), id = UUID()
        defer { try? keys.remove(id: id) }
        let key = try SSHVaultCrypto.random(32)
        try keys.write(key, id: id)
        let context = LAContext(); context.interactionNotAllowed = true
        #expect(throws: (any Error).self) { try keys.read(id: id, context: context) }
        try keys.remove(id: id)
        #expect(try keys.read(id: id) == nil)
    }

    @Test func plaintextPreferenceCleanupIsExplicitAndRejectsLaterEdits() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ion-vault-prefs-test-" + UUID().uuidString
        // Use one explicit suite for both the repository and cleanup.
        let scoped = UserDefaults(suiteName: suite)!
        defer { scoped.removePersistentDomain(forName: suite) }
        scoped.set(["vault-test-host"], forKey: "ion.ssh.favoriteAliases")
        let repository = SSHHostRepository(store: repo.store, catalog: repo.catalog, vault: repo.vault, legacyDefaults: scoped)
        try await seed(repository); _ = try await repository.migrate(password: password)
        #expect(scoped.stringArray(forKey: "ion.ssh.favoriteAliases") == ["vault-test-host"])
        scoped.set(["later-edit"], forKey: "ion.ssh.favoriteAliases")
        #expect(throws: (any Error).self) { try repository.removeMigratedPlaintext() }
        #expect(FileManager.default.fileExists(atPath: repository.store.managedConfigURL.path))
        scoped.set(["vault-test-host"], forKey: "ion.ssh.favoriteAliases")
        try repository.removeMigratedPlaintext()
        #expect(scoped.object(forKey: "ion.ssh.favoriteAliases") == nil)
        #expect(repository.migrationFiles.isEmpty)
    }

    @Test func backupRestoreIntoNewLocalDirectoryPreservesOrganizationIdentity() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        let id = try #require(repo.catalog.document.hosts.first?.id)
        let backup = root.appendingPathComponent("portable-backup.json"); try repo.vault.backup(to: backup)
        let (otherRoot, other, _) = try fixture(); defer { try? FileManager.default.removeItem(at: otherRoot) }
        try await other.restoreBackup(from: backup, password: password, replace: false)
        let host = try #require(other.hosts().first)
        #expect(other.catalog.record(for: host)?.id == id)
        #expect(other.catalog.record(for: host)?.source == other.store.managedConfigURL.standardizedFileURL.path)
        #expect(other.migrationFiles.isEmpty)
    }

    @Test func connectionConfigurationChangeCannotReuseAnEarlierResolvedIdentity() async throws {
        let (root, repo, _) = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        try await seed(repo); _ = try await repo.migrate(password: password)
        let host = try #require(repo.hosts().first), destination = try await repo.resolve(host)
        var session = try SSHSession.create(alias: host.alias); defer { session.removeDirectory() }
        session.destination = destination
        var changed = repo.managedHosts()[0]; changed.hostname = "192.0.2.200"
        try await repo.save(changed, replacing: host.alias, organization: nil)
        #expect(throws: (any Error).self) { try repo.configure(session) }
    }

    @Test func savedSecretsAreBoundToExactTargetAndChallengeType() {
        let host = SSHManagedHost(alias: "target", hostname: "192.0.2.99", user: "deploy")
        let profile = SSHVaultHost(connection: host, authentication: .password, password: "fixture-password")
        let destination = SSHResolvedHost(hostname: host.hostname, user: host.user, port: 22, proxyJump: nil, identityFiles: [])
        #expect(SSHAskpassBroker.savedAnswer(challenge: "deploy@192.0.2.99's password: ", destination: destination, profile: profile) == "fixture-password")
        var keyHost = host; keyHost.identityFile = "/tmp/fixture-private-key"
        let keyProfile = SSHVaultHost(connection: keyHost, authentication: .privateKey, keyPassphrase: "fixture-passphrase")
        #expect(SSHAskpassBroker.savedAnswer(challenge: "Enter passphrase for key '/tmp/fixture-private-key':", destination: destination, profile: keyProfile) == nil)
        #expect(SSHAskpassBroker.savedAnswer(challenge: "Enter passphrase for /tmp/fixture-private-key:", destination: destination, profile: keyProfile, localKeyLoader: true) == "fixture-passphrase")
        for challenge in ["root@192.0.2.99's password:", "deploy@bastion's password:", "Verification code:", "Password:", "Enter passphrase for key '/tmp/key':"] {
            #expect(SSHAskpassBroker.savedAnswer(challenge: challenge, destination: destination, profile: profile) == nil)
        }
    }
}

@MainActor private extension SSHHostCatalog {
    func loadIfUnlockedForTests() throws {
        do { try load() } catch SSHVaultError.locked { }
    }
}
