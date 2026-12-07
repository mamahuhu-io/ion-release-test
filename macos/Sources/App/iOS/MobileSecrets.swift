#if os(iOS) || ION_MOBILE_TESTS
  import Foundation
  import Security
  /// Device-only secrets. No synchronizable Keychain items or cloud transport.
  enum MobileSecrets {
    static let service = "io.mamahuhu.ion.ios.ssh.local.v1"
    static func query(_ account: String) -> [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false,
      ]
    }
    static func read(_ account: String) throws -> String? {
      var value = query(account)
      value[kSecReturnData as String] = true
      value[kSecMatchLimit as String] = kSecMatchLimitOne
      var item: CFTypeRef?
      let result = SecItemCopyMatching(value as CFDictionary, &item)
      if result == errSecItemNotFound { return nil }
      guard result == errSecSuccess, let data = item as? Data,
        let text = String(data: data, encoding: .utf8)
      else {
        throw MobileError.message(L10n.tr("无法读取本机安全存储（\(result)）。"))
      }
      return text
    }
    static func write(_ text: String?, account: String) throws {
      guard let text, !text.isEmpty else {
        try remove(account)
        return
      }
      let attributes: [String: Any] = [
        kSecValueData as String: Data(text.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      let result = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
      if result == errSecItemNotFound {
        let inserted = SecItemAdd(
          query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw MobileError.message(L10n.tr("安全存储写入失败（\(inserted)）。")) }
      } else if result != errSecSuccess {
        throw MobileError.message(L10n.tr("安全存储写入失败（\(result)）。"))
      }
    }
    static func remove(_ account: String) throws {
      let status = SecItemDelete(query(account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw MobileError.message(L10n.tr("安全存储删除失败（\(status)）。"))
      }
    }
  }

#endif
