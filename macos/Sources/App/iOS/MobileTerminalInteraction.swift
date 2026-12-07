#if os(iOS) || ION_MOBILE_TESTS
  import Foundation

  /// Core scrollback coordinates, independent of UIKit points and display scale.
  struct MobileTerminalScrollState {
    var total: UInt64 = 0
    var offset: UInt64 = 0
    var visible: UInt64 = 0
    var hasHistory: Bool { visible > 0 && total > visible }
    var atLatest: Bool { !hasHistory || offset >= total - visible }
    func thumb(track: Double, minimum: Double = 24) -> (origin: Double, length: Double) {
      guard hasHistory, track > 0 else { return (0, max(0, track)) }
      let length = min(track, max(minimum, track * Double(visible) / Double(total)))
      let fraction = min(1, Double(offset) / Double(total - visible))
      return ((track - length) * fraction, length)
    }
  }

  struct MobileConnectionPlan {
    enum Prompt { case password, passphrase }
    let password: String
    let passphrase: String
    let prompt: Prompt?

    static func resolve(
      authentication: String, password: String? = nil, privateKeyEncrypted: Bool? = nil,
      passphrase: String? = nil
    ) throws -> Self {
      switch authentication {
      case "password":
        return Self(
          password: password ?? "", passphrase: "",
          prompt: (password ?? "").isEmpty ? .password : nil)
      case "ed25519", "rsa":
        guard let encrypted = privateKeyEncrypted else {
          throw MobileError.message(L10n.tr("请先编辑主机并导入本机私钥。"))
        }
        return Self(
          password: "", passphrase: encrypted ? passphrase ?? "" : "",
          prompt: encrypted && (passphrase ?? "").isEmpty ? .passphrase : nil)
      default:
        throw MobileError.message(L10n.tr("请先在本机配置支持的 SSH 认证方式。"))
      }
    }
  }
#endif
