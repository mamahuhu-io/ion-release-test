#if os(iOS) || ION_MOBILE_TESTS
  import Foundation

  struct MobileHost: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var hostname = ""
    var username = ""
    var port = 22
    var group = ""
    var favorite = false
    var authentication = "password"
    // Optional fields keep existing version-1 local JSON readable.
    var alias: String?
    var groupID: UUID?
    var tags: [String]?
    var proxyJump: String?
    var syncCredentials: Bool?
    var connectionIssue: String? {
      if !(proxyJump ?? "").isEmpty { return L10n.tr("此连接使用跳板机，当前 iOS 暂不支持。") }
      if ["automatic", "agent"].contains(authentication) {
        return L10n.tr("请在本机选择密码或导入私钥，当前 iOS 不支持此认证方式。")
      }
      if username.isEmpty { return L10n.tr("请填写此设备连接使用的用户名。") }
      if authentication == "privateKey" { return L10n.tr("请先编辑主机并导入本机 Ed25519 或 RSA 私钥。") }
      return nil
    }
    var title: String { name.isEmpty ? hostname : name }
    var endpoint: String { "[\(hostname.lowercased())]:\(port)" }
    // Bind saved secrets to the full destination, not only the editable host ID.
    var credentialAccount: String {
      id.uuidString + "."
        + Data(
          ("\(endpoint)\n\(username)\n\(authentication)"
            + ((proxyJump ?? "").isEmpty ? "" : "\n" + proxyJump!)).utf8
        ).base64EncodedString()
    }

    func validate() throws {
      guard !hostname.isEmpty, (1...65535).contains(port),
        !hostname.contains(where: { $0.isWhitespace || $0.isNewline }),
        !username.contains(where: { $0.isNewline }),
        ["password", "ed25519", "rsa", "privateKey", "automatic", "agent"].contains(authentication)
      else {
        throw MobileError.message(L10n.tr("请输入有效的服务器地址、用户名和 1–65535 的端口。"))
      }
    }
  }

  enum MobilePaths {
    static var root: URL {
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("IonMobile", isDirectory: true)
    }
  }

  enum MobileError: LocalizedError {
    case message(String)
    var errorDescription: String? {
      if case .message(let text) = self { return text }
      return nil
    }
  }

#endif
