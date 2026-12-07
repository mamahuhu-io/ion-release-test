#if os(iOS)
  import Foundation
  import Citadel
  import Crypto

  enum MobileSSHAuthentication {
    static func privateKey(_ key: MobilePrivateKey, username: String, passphrase: String) throws
      -> SSHAuthenticationMethod
    {
      let decryption = key.encrypted ? Data(passphrase.utf8) : nil
      do {
        switch key.authentication {
        case "rsa":
          return .rsa(
            username: username,
            privateKey: try Insecure.RSA.PrivateKey(sshRsa: key.text, decryptionKey: decryption))
        default:
          return .ed25519(
            username: username,
            privateKey: try Curve25519.Signing.PrivateKey(
              sshEd25519: key.text, decryptionKey: decryption))
        }
      } catch {
        throw MobileError.message(L10n.tr("私钥无法解锁，请检查密钥是否损坏或口令是否正确。"))
      }
    }
    static func importedFile(_ url: URL, authentication: String) throws -> MobilePrivateKey {
      let key = try MobilePrivateKey.read(from: url, authentication: authentication)
      if !key.encrypted { _ = try privateKey(key, username: "validate", passphrase: "") }
      return key
    }
  }
#endif
