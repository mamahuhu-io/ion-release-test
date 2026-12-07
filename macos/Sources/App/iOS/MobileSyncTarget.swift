#if os(iOS) || ION_MOBILE_TESTS
  import CryptoKit
  import Foundation
  #if os(iOS)
    import IonDAV
  #endif

  struct MobileWebDAVTarget: Codable, Equatable {
    static let provider = "io.mamahuhu.ion.sync.webdav"
    let id: UUID
    let endpoint: String
    let directory: String
    let username: String
    let namespace: String

    var profile: SSHSyncTargetProfile {
      .init(id: id, provider: Self.provider, displayName: "WebDAV")
    }

    // Keep the release and development paths separate, just as on desktop.
    static var currentNamespace: String {
      #if DEBUG
        "development"
      #else
        "production"
      #endif
    }

    func credentialAccount() throws -> String { "webdav.credential." + (try account()) }

    func wire() throws -> Data {
      try profile.validate()
      guard namespace == Self.currentNamespace, endpoint.utf8.count <= 2048,
        directory.utf8.count <= 4096, username.utf8.count <= 256
      else { throw SSHSyncError.invalid }
      let bytes = try JSONSerialization.data(withJSONObject: [
        "version": 1, "provider": Self.provider, "policy": "canonical-v1",
        "profile_id": id.uuidString, "endpoint": endpoint, "directory": directory,
        "username": username, "namespace": namespace, "authentication": "password",
      ], options: .sortedKeys)
      #if os(iOS)
        var options = ion_dav_options()
        options.struct_size = UInt32(MemoryLayout<ion_dav_options>.size)
        options.abi_version = ION_DAV_ABI_VERSION
        options.kind = SharedDAVClient.Kind.fetch.rawValue
        options.nonce.0 = 1
        var operation: OpaquePointer?
        let status = bytes.withUnsafeBytes {
          options.target_json = ion_dav_bytes(
            data: $0.bindMemory(to: UInt8.self).baseAddress, length: UInt64($0.count))
          return ion_dav_create(&options, &operation)
        }
        guard status == 0, let operation else { throw SSHSyncError.invalid }
        ion_dav_destroy(operation)
      #endif
      return bytes
    }

    func account() throws -> String {
      // The immutable profile binds the exact stored configuration. This is
      // local identity; the wire revision independently binds the remote URL.
      "mobile-webdav-v1:" + SHA256.hash(data: try wire()).map { String(format: "%02x", $0) }.joined()
    }
  }

  @MainActor struct MobileSyncTargetStore {
    enum Provider: String, Codable, CaseIterable {
      case icloud, webdav
      var label: String { self == .icloud ? "iCloud" : "WebDAV" }
    }

    struct Selection: Codable, Equatable {
      var version = 1
      var provider: Provider = .icloud
      var webDAV: MobileWebDAVTarget?
      var profile: SSHSyncTargetProfile? { provider == .icloud ? .icloud : webDAV?.profile }
    }

    let url: URL

    func load() throws -> Selection {
      let values: URLResourceValues
      do {
        values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
        return Selection()
      }
      guard values.isSymbolicLink == false, values.isRegularFile == true,
        let size = values.fileSize, size <= 16 * 1024
      else { throw SSHSyncError.invalid }
      let value = try JSONDecoder().decode(Selection.self, from: Data(contentsOf: url))
      try validate(value)
      return value
    }

    func save(_ next: Selection, expected: Selection) throws {
      guard try load() == expected else { throw SSHSyncError.localChanged }
      try validate(next)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      #if os(iOS)
        try SSHSyncCodec.encode(next).write(to: url, options: [.atomic, .completeFileProtection])
      #else
        try SSHSyncCodec.encode(next).write(to: url, options: .atomic)
      #endif
    }

    private func validate(_ value: Selection) throws {
      guard value.version == 1, value.profile != nil else { throw SSHSyncError.invalid }
      // An inactive WebDAV profile may belong to a different build environment;
      // never authorize networking with it, but keep iCloud available.
      if value.provider == .webdav, let target = value.webDAV { _ = try target.wire() }
    }
  }

  #if os(iOS)
    @MainActor final class MobileWebDAVBackend: SSHVaultSyncBackend {
      let identifier = MobileWebDAVTarget.provider
      let target: MobileWebDAVTarget
      private let credential: () throws -> String?

      init(target: MobileWebDAVTarget, credential: (() throws -> String?)? = nil) {
        self.target = target
        self.credential = credential ?? { try MobileSecrets.read(target.credentialAccount()) }
      }

      func account() async throws -> String {
        _ = try password()
        return try target.account()
      }

      func probe() async throws {
        _ = try await perform(.probe, account: target.account())
      }

      func fetch(account: String) async throws -> SSHSyncRemote? {
        let result = try await perform(.fetch, account: account)
        guard result.flags & UInt32(ION_DAV_FLAG_REMOTE_PRESENT) != 0 else {
          guard result.body.isEmpty, result.revision.isEmpty else { throw SSHSyncError.invalid }
          return nil
        }
        let remote = SSHSyncRemote(bytes: result.body, revision: result.revision)
        try remote.validate()
        return remote
      }

      func save(_ bytes: Data, replacing revision: Data?, account: String) async throws {
        _ = try await perform(.save, account: account, bytes: bytes, revision: revision ?? Data())
      }

      private func password() throws -> String {
        guard let password = try? credential(), !password.isEmpty,
          password.utf8.count <= 4096, !password.utf8.contains(0)
        else { throw SSHSyncFailure(kind: .authentication) }
        return password
      }

      private func perform(
        _ kind: SharedDAVClient.Kind, account: String, bytes: Data = Data(), revision: Data = Data()
      ) async throws -> SharedDAVResult {
        guard try target.account() == account else { throw SSHSyncError.accountChanged }
        try Task.checkCancellation()
        let result: SharedDAVResult
        do {
          result = try await SharedDAVClient.run(
            kind: kind, target: target.wire(), ciphertext: bytes, revision: revision,
            username: target.username, password: password())
        } catch is SharedDAVBridgeError { throw SSHSyncError.invalid }
        try Task.checkCancellation()
        if let code = result.errorCode { throw Self.failure(code, retry: result.retryAfterSeconds) }
        return result
      }

      private static func failure(_ code: String, retry: UInt32) -> Error {
        let kind: SSHSyncFailure.Kind
        switch code {
        case "cancelled": return CancellationError()
        case "authentication": kind = .authentication
        case "tls":
          return SSHSyncFailure(kind: .permission, detail: L10n.tr("WebDAV TLS 证书验证失败，请检查服务器证书和 HTTPS 地址。"))
        case "permission": kind = .permission
        case "target_changed": kind = .targetChanged
        case "remote_changed": kind = .remoteChanged
        case "write_locked":
          return SSHSyncFailure(kind: .remoteChanged, detail: L10n.tr("WebDAV 写入已锁定。请先重试；如果持续锁定，请联系服务管理员。本机修改已保留。"))
        case "quota": kind = .quota
        case "rate_limited": kind = .rateLimited
        case "service_unavailable": kind = .serviceUnavailable
        case "timeout": kind = .timeout
        case "offline": kind = .offline
        case "unsupported", "unsafe_replace", "unsafe_create", "unsafe_conditions":
          return SSHSyncFailure(kind: .unsupported, detail: L10n.tr("WebDAV 服务未通过安全条件写入验证，本机数据已保留。"))
        default: kind = .invalid
        }
        return SSHSyncFailure(kind: kind, retryAfter: retry == 0 ? nil : TimeInterval(retry))
      }
    }
  #endif
#endif
