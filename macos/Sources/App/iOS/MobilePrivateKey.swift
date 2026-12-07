#if os(iOS) || ION_MOBILE_TESTS
  import Foundation

  /// Bounded OpenSSH envelope inspection, shared by file import and authentication.
  struct MobilePrivateKey {
    static let maximumBytes = 128 * 1024
    let text: String
    let authentication: String
    let encrypted: Bool

    static func read(from url: URL, authentication: String) throws -> Self {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      var result: Result<Self, Error>?
      var coordinationError: NSError?
      NSFileCoordinator().coordinate(
        readingItemAt: url, options: .withoutChanges, error: &coordinationError
      ) { coordinated in
        result = Result {
          guard let stream = InputStream(url: coordinated) else {
            throw MobileError.message(L10n.tr("无法打开私钥文件。"))
          }
          stream.open()
          defer { stream.close() }
          var data = Data()
          var bytes = [UInt8](repeating: 0, count: 4096)
          while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count >= 0 else { throw stream.streamError ?? MobileError.message(L10n.tr("私钥文件读取失败。")) }
            if count == 0 { break }
            guard data.count + count <= maximumBytes else {
              throw MobileError.message(L10n.tr("私钥文件不能超过 128 KB。"))
            }
            data.append(contentsOf: bytes.prefix(count))
          }
          return try inspect(data, authentication: authentication)
        }
      }
      if let coordinationError { throw coordinationError }
      guard let result else { throw MobileError.message(L10n.tr("无法读取私钥文件。")) }
      return try result.get()
    }

    static func inspect(_ data: Data, authentication: String) throws -> Self {
      guard !data.isEmpty, data.count <= maximumBytes,
        let text = String(data: data, encoding: .utf8)
      else { throw invalid() }
      let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(
        separatedBy: .newlines)
      guard lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----",
        lines.last == "-----END OPENSSH PRIVATE KEY-----"
      else { throw invalid() }
      let body = lines.dropFirst().dropLast().joined()
      guard let decoded = Data(base64Encoded: body),
        decoded.starts(with: Data("openssh-key-v1\0".utf8))
      else { throw invalid() }
      var reader = Reader(bytes: Array(decoded), offset: 15)
      let cipher = try reader.string()
      let kdf = try reader.string()
      let options = try reader.data()
      guard try reader.integer() == 1 else { throw invalid() }
      var publicKey = Reader(bytes: Array(try reader.data()))
      let algorithm = try publicKey.string()
      let kind: String
      switch algorithm {
      case "ssh-ed25519": kind = "ed25519"
      case "ssh-rsa": kind = "rsa"
      default: throw MobileError.message(L10n.tr("当前仅支持 OpenSSH 格式的 Ed25519 和 RSA 私钥。"))
      }
      guard kind == authentication else {
        throw MobileError.message(L10n.tr("私钥类型为 \(kind.uppercased())，请先选择相应的认证方式。"))
      }
      let privateData = try reader.data()
      guard reader.offset == reader.bytes.count, privateData.count >= 8 else { throw invalid() }
      if cipher == "none" {
        guard kdf == "none", options.isEmpty else { throw invalid() }
      } else {
        guard ["aes128-ctr", "aes256-ctr"].contains(cipher), kdf == "bcrypt" else {
          throw MobileError.message(L10n.tr("暂不支持此私钥的加密方式，请使用 OpenSSH AES-CTR 格式。"))
        }
        var parameters = Reader(bytes: Array(options))
        let salt = try parameters.data()
        let rounds = try parameters.integer()
        guard !salt.isEmpty, salt.count <= 1024, (1...1024).contains(rounds),
          parameters.offset == parameters.bytes.count
        else {
          throw MobileError.message(L10n.tr("私钥加密参数无效或超出支持范围。"))
        }
      }
      return Self(
        text: text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", authentication: kind,
        encrypted: cipher != "none")
    }
    private static func invalid() -> MobileError { .message(L10n.tr("无效或损坏的 OpenSSH 私钥文件。")) }
    private struct Reader {
      let bytes: [UInt8]
      var offset = 0
      mutating func integer() throws -> UInt32 {
        guard offset <= bytes.count, bytes.count - offset >= 4 else {
          throw MobilePrivateKey.invalid()
        }
        defer { offset += 4 }
        return bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) }
      }
      mutating func data() throws -> Data {
        let count = Int(try integer())
        guard offset <= bytes.count, count <= bytes.count - offset else {
          throw MobilePrivateKey.invalid()
        }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
      }
      mutating func string() throws -> String {
        guard let text = String(data: try data(), encoding: .utf8) else {
          throw MobilePrivateKey.invalid()
        }
        return text
      }
    }
  }
#endif
