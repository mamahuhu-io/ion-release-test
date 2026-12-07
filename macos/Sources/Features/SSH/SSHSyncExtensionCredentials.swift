import CryptoKit
import Foundation
import Security

protocol SSHSyncCredentialStore {
    func read(_ target: SSHSyncExtensionConfiguration) throws -> String?
    func write(_ password: String, target: SSHSyncExtensionConfiguration) throws
    func remove(_ target: SSHSyncExtensionConfiguration) throws
}

/// Independent of the encrypted SSH vault: joining a remote vault needs these credentials first.
/// Bound to the entire destination configuration, so edited endpoints cannot receive an old password.
struct SSHSyncExtensionCredentials: SSHSyncCredentialStore {
    let service: String
    private let copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let add: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let update: (CFDictionary, CFDictionary) -> OSStatus
    private let delete: (CFDictionary) -> OSStatus

    init(service: String = (Bundle.main.bundleIdentifier ?? "local") + ".sync-extensions.credentials-v1",
         copy: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching,
         add: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemAdd,
         update: @escaping (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
         delete: @escaping (CFDictionary) -> OSStatus = SecItemDelete) {
        self.service = service
        self.copy = copy
        self.add = add
        self.update = update
        self.delete = delete
    }

    private func query(_ target: SSHSyncExtensionConfiguration) throws -> [String: Any] {
        try target.validate()
        guard target.authentication == "password" else { throw SSHSyncExtensionError.invalid }
        let bytes = try SSHSyncCodec.encode(target)
        let account = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
                kSecUseDataProtectionKeychain as String: true]
    }

    func read(_ target: SSHSyncExtensionConfiguration) throws -> String? {
        var query = try query(target)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Do not put up a surprise Keychain prompt during automatic synchronization.
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        var result: CFTypeRef?
        let status = copy(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8), valid(value) else { throw failure() }
        return value
    }

    func write(_ password: String, target: SSHSyncExtensionConfiguration) throws {
        guard valid(password) else { throw failure() }
        let query = try query(target)
        var value = query
        value[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        value[kSecValueData as String] = Data(password.utf8)
        let status = add(value as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard update(query as CFDictionary, [kSecValueData as String: Data(password.utf8)] as CFDictionary) == errSecSuccess else { throw failure() }
        } else if status != errSecSuccess { throw failure() }
    }

    func remove(_ target: SSHSyncExtensionConfiguration) throws {
        let status = delete(try query(target) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure() }
    }

    private func valid(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 4096 && !value.contains("\0") }
    private func failure() -> SSHSyncFailure {
        .init(kind: .authentication, detail: L10n.tr("WebDAV credentials are unavailable on this Mac. Review the sync credentials and unlock the Mac before retrying."))
    }
}
