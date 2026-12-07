#if os(iOS) || ION_MOBILE_TESTS
  import Foundation
  import Combine
  /// Injectable storage keeps credential transaction tests out of the user's Keychain.
  struct MobileCredentialStorage {
    var read: (String) throws -> String?
    var write: (String?, String) throws -> Void
    var remove: (String) throws -> Void
    static let keychain = Self(read: MobileSecrets.read, write: { try MobileSecrets.write($0, account: $1) }, remove: MobileSecrets.remove)
  }
  @MainActor final class MobileHostStore: ObservableObject {
    @Published private(set) var hosts: [MobileHost] = []
    @Published var error: String?
    let vault: SSHVault
    lazy var cloud = MobileCloudSync(store: self)
    var migrating = false
    private var observers: [AnyCancellable] = []
    private var readable = true
    private let url: URL
    private let secrets: MobileCredentialStorage
    struct Document: Codable {
      var version = 1
      var hosts: [MobileHost]
    }
    init(url: URL = MobilePaths.root.appendingPathComponent("hosts-v1.json"), secrets: MobileCredentialStorage = .keychain) {
      self.secrets = secrets
      self.url = url
      self.vault = SSHVault(
        url: url.deletingLastPathComponent().appendingPathComponent("vault-v1.json"))
      for name in [SSHVault.changed, SSHVault.contentChanged] {
        observers.append(
          NotificationCenter.default.publisher(for: name).sink { [weak self] note in
            guard let self, let value = note.object as? SSHVault, value === self.vault else {
              return
            }
            self.reloadVault()
          })
      }
      if vault.exists {
        reloadVault()
        return
      }
      do {
        if FileManager.default.fileExists(atPath: url.path) {
          let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
          guard document.version == 1, Set(document.hosts.map(\.id)).count == document.hosts.count
          else {
            throw MobileError.message(L10n.tr("主机文件版本不支持或数据损坏。"))
          }
          for host in document.hosts { try host.validate() }
          hosts = document.hosts
        }
      } catch {
        readable = false
        self.error = L10n.tr("读取主机失败，原文件已保留：\(error.localizedDescription)")
      }
    }
    func save(_ host: MobileHost) throws {
      guard !migrating else { throw MobileError.message(L10n.tr("正在迁移，请稍候。")) }
      try host.validate()
      if vault.exists {
        try vault.update {
          try MobileVaultBridge.save(host, password: password(for: host), into: &$0)
        }
        reloadVault()
        cloud.schedule()
        return
      }
      var next = hosts
      if let index = next.firstIndex(where: { $0.id == host.id }) {
        next[index] = host
      } else {
        next.append(host)
      }
      try persist(next)
    }
    /// Commit local secrets and metadata as one operation; restore secrets if
    /// the atomic metadata write fails. The editor clears inherited credentials on
    /// endpoint changes; a freshly supplied password may be saved for the new endpoint.
    func saveConnection(
      _ host: MobileHost, password: String?, key: String?, importedKey: Bool,
      passphrase: String? = nil, passwordIsExplicit: Bool = false
    )
      throws {
      guard !migrating, !vault.exists || vault.unlocked else { throw SSHVaultError.locked }
      try host.validate()
      let previous = hosts.first { $0.id == host.id }
      let changed = previous.map { $0.credentialAccount != host.credentialAccount } ?? false
      let account = host.credentialAccount
      let originalPassword = try secrets.read(account + ".password")
      let originalKey = try secrets.read(account + ".key")
      do {
        try secrets.write(
          host.authentication == "password" && (!changed || passwordIsExplicit) ? password : nil,
          account + ".password")
        if host.authentication == "password" || changed || importedKey {
          try secrets.write(
            host.authentication != "password" && (!changed || importedKey) ? key : nil,
            account + ".key")
        }
        if vault.exists {
          try vault.update {
            try MobileVaultBridge.save(
              host, password: host.authentication == "password" && (!changed || passwordIsExplicit) ? password : nil,
              passphrase: passphrase, passwordIsExplicit: passwordIsExplicit, into: &$0)
          }
          reloadVault()
          cloud.schedule()
        } else {
          try save(host)
        }
      } catch {
        do {
          try secrets.write(originalPassword, account + ".password")
          try secrets.write(originalKey, account + ".key")
        } catch {
          throw MobileError.message(L10n.tr("主机保存失败，安全存储回滚也失败。请重新检查本机凭据。"))
        }
        throw error
      }
      if changed, let previous {
        try secrets.remove(previous.credentialAccount + ".password")
        try secrets.remove(previous.credentialAccount + ".key")
      }
    }
    func delete(_ host: MobileHost) throws {
      guard !migrating else { throw MobileError.message(L10n.tr("正在迁移，请稍候。")) }
      if vault.exists {
        try vault.update { payload in
          let alias = payload.catalog.hosts.first(where: { $0.id == host.id })?.alias
          payload.catalog.hosts.removeAll { $0.id == host.id }
          payload.hosts.removeAll { $0.connection.alias == alias }
        }
        reloadVault()
        cloud.schedule()
      } else {
        try persist(hosts.filter { $0.id != host.id })
      }
      try secrets.remove(host.credentialAccount + ".password")
      try secrets.remove(host.credentialAccount + ".key")
    }
    func reloadVault() {
      if vault.exists {
        hosts = vault.payload.map(MobileVaultBridge.hosts) ?? []
        objectWillChange.send()
      }
    }
    func password(for host: MobileHost) throws -> String? {
      if vault.exists {
        guard let payload = vault.payload else { throw SSHVaultError.locked }
        let record = payload.catalog.hosts.first { $0.id == host.id }
        return payload.hosts.first { $0.connection.alias == record?.alias }?.password
      }
      return try secrets.read(host.credentialAccount + ".password")
    }
    func passphrase(for host: MobileHost) throws -> String? {
      guard vault.exists else { return nil }
      guard let payload = vault.payload else { throw SSHVaultError.locked }
      let record = payload.catalog.hosts.first { $0.id == host.id }
      return payload.hosts.first { $0.connection.alias == record?.alias }?.keyPassphrase
    }
    func migrationPayload() throws -> SSHVaultPayload {
      guard readable else { throw MobileError.message(L10n.tr("请先处理原主机文件读取错误。")) }
      if vault.exists {
        guard let payload = vault.payload else { throw SSHVaultError.locked }
        return payload
      }
      var result = SSHVaultPayload(catalog: .init(), hosts: [])
      for host in hosts {
        try MobileVaultBridge.save(host, password: password(for: host), into: &result)
      }
      return result
    }
    private func persist(_ next: [MobileHost]) throws {
      guard readable else { throw MobileError.message(L10n.tr("请先处理主机文件读取错误，避免覆盖原数据。")) }
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      var writingOptions: Data.WritingOptions = [.atomic]
      #if os(iOS)
        writingOptions.insert(.completeFileProtection)
      #endif
      // The non-iOS branch is only compiled by the macOS model-test host;
      // it cannot apply iOS Data Protection to its temporary files.
      try JSONEncoder().encode(Document(hosts: next)).write(to: url, options: writingOptions)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      hosts = next
    }
  }
#endif
