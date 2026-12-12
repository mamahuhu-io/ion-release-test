import Foundation
import Combine
import CryptoKit
import CommonCrypto
import Security
import LocalAuthentication

struct SSHVaultHost: Codable, Equatable {
    enum Authentication: String, Codable, CaseIterable { case automatic, agent, privateKey, password }
    var connection: SSHManagedHost
    var authentication: Authentication = .automatic
    var password: String?
    var keyPassphrase: String?
    var syncCredentials: Bool?
    var requiresKeyBinding: Bool?
}

struct SSHVaultPayload: Codable, Equatable {
    var catalog: SSHHostCatalogDocument
    var hosts: [SSHVaultHost]
    var migrationArchive: [String: Data] = [:]
    var legacyPreferences: [String: [String]]?
    var sync: SSHVaultSyncState?
}

struct SSHVaultEnvelope: Codable {
    var version = 1
    var id: UUID
    var salt: Data
    var iterations: Int
    var passwordWrap: Data
    var recoveryWrap: Data
    var ciphertext: Data
}

struct SSHVaultBackupPreview {
    let hosts: Int
    let groups: Int
    let digest: Data
}

enum SSHVaultError: LocalizedError {
    case locked, invalidPassword, invalidFormat, changed, invalidRecovery, missing
    var errorDescription: String? {
        switch self {
        case .locked: L10n.tr("Unlock the SSH vault to use managed connections or credentials.")
        case .invalidPassword: L10n.tr("The password is incorrect or the encrypted data is damaged.")
        case .invalidFormat: L10n.tr("Unsupported, damaged or oversized SSH vault. The original file was preserved.")
        case .changed: L10n.tr("The vault changed on disk. Lock and unlock it before editing again.")
        case .invalidRecovery: L10n.tr("The recovery key is invalid or belongs to another vault.")
        case .missing: L10n.tr("No local SSH vault was found.")
        }
    }
}

/// The file format is independent of Keychain, SwiftUI and future cloud storage.
enum SSHVaultCrypto {
    static let iterations = 600_000
    static func random(_ count: Int) throws -> Data {
        var data = Data(count: count)
        guard data.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }) == errSecSuccess else { throw SSHVaultError.invalidFormat }
        return data
    }
    static func derive(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard !password.isEmpty, password.utf8.count <= 4096, salt.count == 16, (100_000...2_000_000).contains(iterations) else { throw SSHVaultError.invalidFormat }
        let input = Data(password.utf8)
        var output = Data(count: 32)
        let result = output.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { secret in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret.baseAddress!.assumingMemoryBound(to: Int8.self), input.count,
                        saltBytes.baseAddress!.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations), destination.baseAddress!.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        guard result == kCCSuccess else { throw SSHVaultError.invalidFormat }
        return SymmetricKey(data: output)
    }
    static func aad(_ id: UUID, _ kind: String) -> Data { Data("Ion SSH vault v1:\(id.uuidString):\(kind)".utf8) }
    static func seal(_ data: Data, key: SymmetricKey, id: UUID, kind: String) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: aad(id, kind)).combined else { throw SSHVaultError.invalidFormat }
        return combined
    }
    static func open(_ data: Data, key: SymmetricKey, id: UUID, kind: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: aad(id, kind))
    }
    static func decode(_ bytes: Data) throws -> SSHVaultEnvelope {
        guard bytes.count <= 32 * 1024 * 1024, let value = try? JSONDecoder().decode(SSHVaultEnvelope.self, from: bytes), value.version == 1,
              value.salt.count == 16, (100_000...2_000_000).contains(value.iterations), value.passwordWrap.count == 60,
              value.recoveryWrap.count == 60, value.ciphertext.count >= 28 else { throw SSHVaultError.invalidFormat }
        return value
    }
    static func create(_ payload: Data, password: String) throws -> (SSHVaultEnvelope, Data, String) {
        guard password.count >= 12 else { throw SSHCatalogError.invalid(L10n.tr("Use at least 12 characters for the vault password.")) }
        let id = UUID(), salt = try random(16), rawKey = try random(32), recovery = try random(32)
        let key = SymmetricKey(data: rawKey), wrapping = try derive(password, salt: salt, iterations: iterations)
        let value = SSHVaultEnvelope(id: id, salt: salt, iterations: iterations,
            passwordWrap: try seal(rawKey, key: wrapping, id: id, kind: "password"),
            recoveryWrap: try seal(rawKey, key: SymmetricKey(data: recovery), id: id, kind: "recovery"),
            ciphertext: try seal(payload, key: key, id: id, kind: "payload"))
        return (value, rawKey, recovery.map { String(format: "%02x", $0) }.joined())
    }
    static func unlock(_ bytes: Data, password: String) throws -> Data {
        let value = try decode(bytes)
        do { return try open(value.passwordWrap, key: derive(password, salt: value.salt, iterations: value.iterations), id: value.id, kind: "password") } catch { throw SSHVaultError.invalidPassword }
    }
    static func recover(_ bytes: Data, recovery: String) throws -> Data {
        let value = try decode(bytes), text = recovery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count == 64, text.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { throw SSHVaultError.invalidRecovery }
        let chars = Array(text), data = Data(stride(from: 0, to: 64, by: 2).map { UInt8(String(chars[$0...$0 + 1]), radix: 16)! })
        do { return try open(value.recoveryWrap, key: SymmetricKey(data: data), id: value.id, kind: "recovery") } catch { throw SSHVaultError.invalidRecovery }
    }
}

protocol SSHVaultKeyStore {
    var requiresUserPresence: Bool { get }
    func contains(id: UUID) throws -> Bool
    func read(id: UUID) throws -> Data?
    func read(id: UUID, context: LAContext) throws -> Data?
    func write(_ key: Data, id: UUID) throws
    func write(_ key: Data, id: UUID, context: LAContext) throws
    func remove(id: UUID) throws
    func removeLegacy(id: UUID) throws
    func removeProtected(id: UUID) throws
}

extension SSHVaultKeyStore {
    var requiresUserPresence: Bool { false }
    func contains(id: UUID) throws -> Bool { try read(id: id) != nil }
    func read(id: UUID, context: LAContext) throws -> Data? { try read(id: id) }
    func write(_ key: Data, id: UUID, context: LAContext) throws { try write(key, id: id) }
    func removeLegacy(id: UUID) throws { }
    func removeProtected(id: UUID) throws { try remove(id: id) }
}

struct SSHVaultKeychain: SSHVaultKeyStore {
    let service: String
    var requiresUserPresence: Bool { true }
    init(service: String = (Bundle.main.bundleIdentifier ?? "local") + ".ssh-vault") { self.service = service }
    private func query(_ id: UUID, protected: Bool = true) -> [String: Any] {
        var value: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString + (protected ? ".user-presence-v1" : ""), kSecAttrSynchronizable as String: false]
        if protected { value[kSecUseDataProtectionKeychain as String] = true }
        return value
    }
    func contains(id: UUID) throws -> Bool {
        var value = query(id)
        value[kSecReturnAttributes as String] = true
        let context = LAContext(); context.interactionNotAllowed = true
        defer { context.invalidate() }
        value[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(value as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        if status == errSecInteractionNotAllowed { return true }
        guard status == errSecSuccess else { throw SSHVaultLocalAuthentication.error(status) }
        return true
    }
    func read(id: UUID) throws -> Data? { try read(id: id, context: LAContext()) }
    func read(id: UUID, context: LAContext) throws -> Data? {
        var value = query(id)
        value[kSecReturnData as String] = true; value[kSecMatchLimit as String] = kSecMatchLimitOne
        value[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(value as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SSHVaultLocalAuthentication.error(status) }
        guard let data = result as? Data, data.count == 32 else { throw SSHVaultError.invalidFormat }
        return data
    }
    func write(_ key: Data, id: UUID) throws { try write(key, id: id, context: LAContext()) }
    func write(_ key: Data, id: UUID, context: LAContext) throws {
        guard key.count == 32 else { throw SSHVaultError.invalidFormat }
        var failure: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &failure) else {
            throw SSHCatalogError.invalid(L10n.tr("Cannot create protected local unlock storage."))
        }
        var value = query(id)
        value[kSecValueData as String] = key; value[kSecAttrAccessControl as String] = access
        value[kSecUseAuthenticationContext as String] = context
        let status = SecItemAdd(value as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // Do not replace protection with a plain item; update only the encrypted key data.
            var updateQuery = query(id); updateQuery[kSecUseAuthenticationContext as String] = context
            guard SecItemUpdate(updateQuery as CFDictionary, [kSecValueData as String: key] as CFDictionary) == errSecSuccess else {
                throw SSHCatalogError.invalid(L10n.tr("Cannot update protected local unlock storage. Disable it and enable it again."))
            }
        } else if status != errSecSuccess { throw SSHVaultLocalAuthentication.error(status) }
    }
    func removeProtected(id: UUID) throws { try delete(query(id)) }
    func remove(id: UUID) throws { try removeProtected(id: id); try removeLegacy(id: id) }
    func removeLegacy(id: UUID) throws { try delete(query(id, protected: false)) }
    private func delete(_ query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SSHVaultLocalAuthentication.error(status) }
    }
}

@MainActor
final class SSHVault: ObservableObject {
    nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    static let changed = Notification.Name("IonSSHVaultChanged")
    static let contentChanged = Notification.Name("IonSSHVaultContentChanged")
    let url: URL
    let keys: any SSHVaultKeyStore
    private var decryptedPayload: SSHVaultPayload?
    private var deadline = ContinuousClock.now
    private let now: () -> ContinuousClock.Instant
    private let sleepUntil: (ContinuousClock.Instant) async throws -> Void
    var payload: SSHVaultPayload? { unlocked ? decryptedPayload : nil }
    private var key: Data?
    private var envelope: SSHVaultEnvelope?
    private var savedBytes: Data?
    private var expiration: Task<Void, Never>?
    private var authenticationContexts: [UUID: LAContext] = [:]
    private var lockHandlers: [UUID: () -> Void] = [:]
    var syncEditing = false
    private(set) var generation = UUID()
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
    var unlocked: Bool { decryptedPayload != nil && now() < deadline }
    let autoLockSeconds: Double
    init(url: URL, keys: any SSHVaultKeyStore = SSHVaultKeychain(), autoLockSeconds: Double = 300,
         now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
         sleepUntil: @escaping (ContinuousClock.Instant) async throws -> Void = {
             try await Task.sleep(until: $0, clock: .continuous)
         }) {
        self.url = url; self.keys = keys; self.autoLockSeconds = autoLockSeconds
        self.now = now; self.sleepUntil = sleepUntil
    }
    func create(_ payload: SSHVaultPayload, password: String, beforeCommit: (() throws -> Void)? = nil) async throws -> String {
        guard !exists else { throw SSHCatalogError.invalid(L10n.tr("A vault already exists. Unlock it instead.")) }
        try Self.validate(payload)
        let bytes = try JSONEncoder().encode(payload), token = generation
        guard bytes.count <= 16 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
        let result = try await Task.detached { try SSHVaultCrypto.create(bytes, password: password) }.value
        guard generation == token, !exists else { throw CancellationError() }
        try beforeCommit?()
        guard generation == token else { throw CancellationError() }
        let data = try JSONEncoder().encode(result.0)
        try Self.write(data, to: url.appendingPathExtension("creation-backup"))
        try Self.write(data, to: url)
        self.envelope = result.0; self.savedBytes = data; self.key = result.1; self.decryptedPayload = payload
        activity(); notify()
        return result.2
    }
    func unlock(password: String) async throws {
        let bytes = try read(), token = generation
        let raw = try await Task.detached { try SSHVaultCrypto.unlock(bytes, password: password) }.value
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        try accept(raw, bytes: bytes)
    }
    func recover(recovery: String, newPassword: String) async throws {
        guard newPassword.count >= 12 else { throw SSHCatalogError.invalid(L10n.tr("Use at least 12 characters for the vault password.")) }
        let bytes = try read(), token = generation
        let raw = try await Task.detached { try SSHVaultCrypto.recover(bytes, recovery: recovery) }.value
        guard generation == token else { throw CancellationError() }
        try accept(raw, bytes: bytes)
        try await changePassword(newPassword)
    }
    var localUnlockEnabled: Bool {
        guard let bytes = try? read(), let value = try? SSHVaultCrypto.decode(bytes) else { return false }
        return (try? keys.contains(id: value.id)) == true
    }
    func unlockUsingLocalAuthentication(reason: String = L10n.tr("Unlock your Ion SSH vault")) async throws {
        #if os(iOS) && DEBUG
        MobileVaultUnlockTrace.record("vault.system.enter")
        #endif
        let bytes = try read(), value = try SSHVaultCrypto.decode(bytes), token = generation
        let context = LAContext(), operation = UUID()
        context.localizedReason = reason
        authenticationContexts[operation] = context
        defer { authenticationContexts.removeValue(forKey: operation); context.invalidate() }
        let keys = self.keys
        let raw = try await withTaskCancellationHandler {
            try await Task.detached {
                #if os(iOS) && DEBUG
                MobileVaultUnlockTrace.record("vault.keychain.begin")
                defer { MobileVaultUnlockTrace.record("vault.keychain.return") }
                #endif
                return try keys.read(id: value.id, context: context)
            }.value
        } onCancel: { context.invalidate() }
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        guard let raw else { throw SSHCatalogError.invalid(L10n.tr("Local authentication is not enabled. Use your vault password.")) }
        try accept(raw, bytes: bytes)
    }
    func enableLocalUnlock(authenticate: ((LAContext) async throws -> Void)? = nil) async throws {
        guard unlocked, let key, let envelope else { throw SSHVaultError.locked }
        let token = generation, bytes = try encryptedSnapshot(), context = LAContext(), operation = UUID()
        context.localizedReason = L10n.tr("Enable Touch ID or Mac password unlock for your Ion SSH vault")
        authenticationContexts[operation] = context
        defer { authenticationContexts.removeValue(forKey: operation); context.invalidate() }
        try await authorizeLocalUnlock(context, authenticate: authenticate)
        try Task.checkCancellation()
        guard unlocked, generation == token, try read() == bytes else { throw CancellationError() }
        let keys = self.keys, wasEnabled = try keys.contains(id: envelope.id)
        do {
            try await Task.detached { try keys.write(key, id: envelope.id, context: context) }.value
            // Authenticate the actual protected item before removing any legacy unlock key.
            let verified = try await withTaskCancellationHandler {
                try await Task.detached { try keys.read(id: envelope.id, context: context) }.value
            } onCancel: { context.invalidate() }
            try Task.checkCancellation()
            guard unlocked, generation == token, verified == key, try read() == bytes else { throw CancellationError() }
            try keys.removeLegacy(id: envelope.id)
        } catch {
            if !wasEnabled {
                do { try keys.removeProtected(id: envelope.id) } catch { throw SSHCatalogError.invalid(L10n.tr("Local unlock setup did not finish and cleanup failed. Unlock with your vault password and disable local authentication before retrying.")) }
            }
            throw error
        }
        notify()
    }
    // Keep the optional async callback out of the key-write/rollback control flow:
    // Xcode 26.6 crashes in ClosureLifetimeFixup when they share a function.
    private func authorizeLocalUnlock(_ context: LAContext, authenticate: ((LAContext) async throws -> Void)?) async throws {
        try await withTaskCancellationHandler {
            if let authenticate { try await authenticate(context) } else if keys.requiresUserPresence { try await SSHVaultLocalAuthentication.authorize(context) }
        } onCancel: { context.invalidate() }
    }
    func disableLocalUnlock() throws {
        guard unlocked, let envelope else { throw SSHVaultError.locked }
        try keys.remove(id: envelope.id); notify()
    }
    private func accept(_ raw: Data, bytes: Data) throws {
        #if os(iOS) && DEBUG
        MobileVaultUnlockTrace.record("vault.accept.begin")
        #endif
        guard try read() == bytes else { throw SSHVaultError.changed }
        let value = try SSHVaultCrypto.decode(bytes)
        guard raw.count == 32 else { throw SSHVaultError.invalidFormat }
        let data: Data
        do { data = try SSHVaultCrypto.open(value.ciphertext, key: SymmetricKey(data: raw), id: value.id, kind: "payload") } catch { throw SSHVaultError.invalidPassword }
        let payload = try JSONDecoder().decode(SSHVaultPayload.self, from: data)
        try Self.validate(payload)
        envelope = value; savedBytes = bytes; key = raw; self.decryptedPayload = payload
        activity(); notify()
        #if os(iOS) && DEBUG
        MobileVaultUnlockTrace.record("vault.accept.end")
        #endif
    }
    func update(recordActivity: Bool = true, _ mutate: (inout SSHVaultPayload) throws -> Void) throws {
        guard var payload, let key, var value = envelope else { throw SSHVaultError.locked }
        try mutate(&payload); try Self.validate(payload)
        guard try read() == savedBytes else { throw SSHVaultError.changed }
        value.ciphertext = try SSHVaultCrypto.seal(JSONEncoder().encode(payload), key: SymmetricKey(data: key), id: value.id, kind: "payload")
        try persist(value)
        self.decryptedPayload = payload
        if recordActivity { activity() }
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.contentChanged, object: self)
    }
    func encryptedSnapshot() throws -> Data {
        guard unlocked, let savedBytes, try read() == savedBytes else { throw SSHVaultError.changed }
        return savedBytes
    }
    func syncHeader() throws -> SSHSyncKeyHeader {
        guard unlocked, let envelope else { throw SSHVaultError.locked }
        return SSHSyncKeyHeader(envelope)
    }
    func sealSync(_ document: SSHSyncDocument, header: SSHSyncKeyHeader) throws -> Data {
        guard unlocked, let key, envelope?.id == header.id else { throw SSHVaultError.locked }
        let bytes = try SSHSyncCodec.encode(document)
        guard bytes.count <= SSHSyncDocument.limit else { throw SSHSyncError.invalid }
        let ciphertext = try SSHVaultCrypto.seal(bytes, key: SymmetricKey(data: key), id: header.id, kind: "cloud-sync")
        return try SSHSyncCodec.encode(header.envelope(ciphertext: ciphertext))
    }
    func openSync(_ bytes: Data) throws -> (SSHSyncKeyHeader, SSHSyncDocument) {
        guard unlocked, let key, let envelope else { throw SSHVaultError.locked }
        let remote = try SSHVaultCrypto.decode(bytes)
        guard remote.id == envelope.id else { throw SSHSyncError.differentVault }
        return (SSHSyncKeyHeader(remote), try Self.decodeSync(remote, key: key))
    }
    static func decodeSync(_ remote: SSHVaultEnvelope, key: Data) throws -> SSHSyncDocument {
        let bytes = try SSHVaultCrypto.open(remote.ciphertext, key: SymmetricKey(data: key), id: remote.id, kind: "cloud-sync")
        guard bytes.count <= SSHSyncDocument.limit else { throw SSHSyncError.invalid }
        let document = try JSONDecoder().decode(SSHSyncDocument.self, from: bytes)
        try document.validate(); return document
    }
    func commitSync(_ payload: SSHVaultPayload, header: SSHSyncKeyHeader, expected: Data) throws {
        guard !syncEditing, unlocked, let key, let envelope, envelope.id == header.id,
              savedBytes == expected, try read() == expected else { throw SSHSyncError.localChanged }
        try Self.validate(payload)
        let visibleChange = decryptedPayload?.catalog != payload.catalog || decryptedPayload?.hosts != payload.hosts
        let ciphertext = try SSHVaultCrypto.seal(JSONEncoder().encode(payload), key: SymmetricKey(data: key), id: header.id, kind: "payload")
        try persist(header.envelope(ciphertext: ciphertext)); decryptedPayload = payload
        if visibleChange { notify() }
    }
    func joinSync(_ payload: SSHVaultPayload, header: SSHSyncKeyHeader, rawKey: Data, expected: Data?) throws {
        guard !syncEditing, (exists ? try read() : nil) == expected else { throw SSHSyncError.localChanged }
        try Self.validate(payload)
        let ciphertext = try SSHVaultCrypto.seal(JSONEncoder().encode(payload), key: SymmetricKey(data: rawKey), id: header.id, kind: "payload")
        let bytes = try JSONEncoder().encode(header.envelope(ciphertext: ciphertext))
        if let expected { try Self.write(expected, to: url.appendingPathExtension("before-sync-join-" + UUID().uuidString)) }
        try Self.write(bytes, to: url); lock(); try accept(rawKey, bytes: bytes)
    }
    func restoreEncryptedSnapshot(_ bytes: Data) throws {
        guard unlocked, let key, let current = envelope, try read() == savedBytes else { throw SSHVaultError.locked }
        let value = try SSHVaultCrypto.decode(bytes)
        guard value.id == current.id else { throw SSHVaultError.invalidFormat }
        let restored = try JSONDecoder().decode(SSHVaultPayload.self, from: SSHVaultCrypto.open(value.ciphertext, key: SymmetricKey(data: key), id: value.id, kind: "payload"))
        try Self.validate(restored)
        // A rollback checkpoint is also an optimistic-concurrency token. Preserve its
        // exact bytes; re-encoding an equivalent envelope can reorder JSON keys and
        // invalidate an otherwise unchanged preview / retry.
        if let savedBytes { try Self.write(savedBytes, to: url.appendingPathExtension("bak")) }
        try Self.write(bytes, to: url); envelope = value; savedBytes = bytes
        decryptedPayload = restored; activity()
    }
    /// Reissue an unconfirmed recovery key after an interrupted mobile setup.
    /// The data key and password stay unchanged; the previous recovery key expires.
    func renewRecoveryKey() throws -> String {
        guard unlocked, let key, var value = envelope else { throw SSHVaultError.locked }
        let recovery = try SSHVaultCrypto.random(32)
        value.recoveryWrap = try SSHVaultCrypto.seal(key, key: SymmetricKey(data: recovery), id: value.id, kind: "recovery")
        try persist(value); activity(); notify()
        return recovery.map { String(format: "%02x", $0) }.joined()
    }
    func changePassword(_ password: String) async throws {
        guard password.count >= 12 else { throw SSHCatalogError.invalid(L10n.tr("Use at least 12 characters for the vault password.")) }
        guard unlocked, let key, var value = envelope else { throw SSHVaultError.locked }
        let token = generation, original = savedBytes, salt = try SSHVaultCrypto.random(16)
        let wrapping = try await Task.detached { try SSHVaultCrypto.derive(password, salt: salt, iterations: SSHVaultCrypto.iterations) }.value
        guard unlocked, generation == token, savedBytes == original, try read() == original else { throw SSHVaultError.changed }
        value.salt = salt; value.iterations = SSHVaultCrypto.iterations
        value.passwordWrap = try SSHVaultCrypto.seal(key, key: wrapping, id: value.id, kind: "password")
        try persist(value); activity()
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.contentChanged, object: self)
    }
    func backup(to destination: URL) throws {
        guard unlocked, let bytes = savedBytes, try read() == bytes else { throw SSHVaultError.locked }
        guard destination.standardizedFileURL != url.standardizedFileURL else { throw SSHCatalogError.invalid(L10n.tr("Choose a separate backup file.")) }
        try Self.write(bytes, to: destination)
    }
    func removeFromThisMac(expected: Data, archive: URL) throws {
        guard unlocked, let envelope, try encryptedSnapshot() == expected else { throw SSHVaultError.changed }
        // Remove only this vault's protected and legacy unlock entries. A failure
        // leaves the active encrypted file in place and does not touch the cloud.
        try keys.remove(id: envelope.id)
        do { try FileManager.default.moveItem(at: url, to: archive) } catch { notify(); throw error }
        lock()
    }
    func previewBackup(from source: URL, password: String) async throws -> SSHVaultBackupPreview {
        guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
        let bytes = try Data(contentsOf: source)
        let raw = try await Task.detached { try SSHVaultCrypto.unlock(bytes, password: password) }.value
        let value = try SSHVaultCrypto.decode(bytes)
        let payload = try JSONDecoder().decode(SSHVaultPayload.self, from: SSHVaultCrypto.open(value.ciphertext, key: SymmetricKey(data: raw), id: value.id, kind: "payload"))
        try Self.validate(payload)
        return SSHVaultBackupPreview(hosts: payload.hosts.count, groups: payload.catalog.groups.count, digest: Data(SHA256.hash(data: bytes)))
    }
    func restore(from source: URL, password: String, replaceExisting: Bool = false, expectedDigest: Data? = nil,
                 prepare: ((inout SSHVaultPayload) throws -> Void)? = nil) async throws {
        guard !exists || replaceExisting else { throw SSHCatalogError.invalid(L10n.tr("Confirm replacement of the local vault. An encrypted copy will be retained.")) }
        guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
        let bytes = try Data(contentsOf: source), original = exists ? try read() : nil, token = generation
        if let expectedDigest, Data(SHA256.hash(data: bytes)) != expectedDigest { throw SSHVaultError.changed }
        let raw = try await Task.detached { try SSHVaultCrypto.unlock(bytes, password: password) }.value
        var value = try SSHVaultCrypto.decode(bytes)
        var restored = try JSONDecoder().decode(SSHVaultPayload.self, from: SSHVaultCrypto.open(value.ciphertext, key: SymmetricKey(data: raw), id: value.id, kind: "payload"))
        try prepare?(&restored)
        restored.sync?.enabled = false
        try Self.validate(restored)
        // Prepare the complete restored state before the only replacement write.
        value.ciphertext = try SSHVaultCrypto.seal(JSONEncoder().encode(restored), key: SymmetricKey(data: raw), id: value.id, kind: "payload")
        let replacement = try JSONEncoder().encode(value)
        guard generation == token, (exists ? try read() : nil) == original else { throw SSHVaultError.changed }
        if let original { try Self.write(original, to: url.appendingPathExtension("before-restore-" + UUID().uuidString)) }
        try Self.write(replacement, to: url); lock(); try accept(raw, bytes: replacement)
    }
    func onLock(_ id: UUID, action: @escaping () -> Void) { lockHandlers[id] = action }
    func removeLockHandler(_ id: UUID) { lockHandlers.removeValue(forKey: id) }
    func lock() {
        for context in authenticationContexts.values { context.invalidate() }
        authenticationContexts.removeAll()
        expiration?.cancel(); expiration = nil
        decryptedPayload = nil; key = nil; envelope = nil; savedBytes = nil; generation = UUID()
        for action in lockHandlers.values { action() }
        notify()
    }
    func activity() {
        deadline = now().advanced(by: .seconds(max(0.01, autoLockSeconds)))
        expiration?.cancel()
        let expirationDeadline = deadline
        let sleepUntil = self.sleepUntil
        expiration = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await sleepUntil(expirationDeadline)
                try Task.checkCancellation()
            } catch { return }
            self?.lock()
        }
    }
    private func notify() {
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
    private func read() throws -> Data {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, let size = values.fileSize, size <= 32 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
        return try Data(contentsOf: url)
    }
    private func persist(_ value: SSHVaultEnvelope) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 32 * 1024 * 1024 else { throw SSHVaultError.invalidFormat }
        if let savedBytes { try Self.write(savedBytes, to: url.appendingPathExtension("bak")) }
        try Self.write(bytes, to: url); envelope = value; savedBytes = bytes
    }
    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
#if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
#else
        try data.write(to: url, options: .atomic)
#endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func validate(_ payload: SSHVaultPayload) throws {
        if let state = payload.sync {
            guard state.backend.range(of: "^[A-Za-z0-9_.-]{1,64}$", options: .regularExpression) != nil,
                  state.account.utf8.count <= 256 else { throw SSHSyncError.invalid }
            try state.base.validate(); try state.pending?.validate()
        }
        try SSHCatalogValidation.validate(payload.catalog)
        guard payload.hosts.count <= 20000, Set(payload.hosts.map { $0.connection.alias }).count == payload.hosts.count else { throw SSHVaultError.invalidFormat }
        for host in payload.hosts {
            try SSHConnectionValidation.validate(host.connection)
            if host.authentication == .privateKey && host.connection.identityFile.isEmpty && host.requiresKeyBinding != true { throw SSHVaultError.invalidFormat }
            for secret in [host.password, host.keyPassphrase].compactMap({ $0 }) {
                guard secret.utf8.count <= 4096, !secret.contains("\n"), !secret.contains("\r"), !secret.contains("\0") else { throw SSHVaultError.invalidFormat }
            }
        }
    }
    deinit { expiration?.cancel() }
}
