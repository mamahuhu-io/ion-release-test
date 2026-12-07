import Foundation

@main struct MobilePrivateKeyFormatTests {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    var count = 0
    func reject(_ operation: () throws -> Void) throws {
      do { try operation() } catch {
        count += 1
        return
      }
      throw MobileError.message("Invalid private key accepted")
    }
    for (file, type, encrypted) in [
      ("client", "ed25519", false), ("client-encrypted", "ed25519", true),
      ("rsa", "rsa", false), ("rsa-encrypted", "rsa", true),
    ] {
      let key = try MobilePrivateKey.read(
        from: root.appendingPathComponent(file), authentication: type)
      precondition(key.authentication == type && key.encrypted == encrypted)
      count += 1
      let crlf = key.text.replacingOccurrences(of: "\n", with: "\r\n")
      let normalized = try MobilePrivateKey.inspect(Data(crlf.utf8), authentication: type)
      precondition(normalized.authentication == type)
      count += 1
    }
    try reject { _ = try MobilePrivateKey.inspect(Data(), authentication: "ed25519") }
    try reject {
      _ = try MobilePrivateKey.inspect(
        Data(repeating: 65, count: MobilePrivateKey.maximumBytes + 1), authentication: "ed25519")
    }
    try reject {
      _ = try MobilePrivateKey.inspect(
        Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----".utf8),
        authentication: "ed25519")
    }
    try reject {
      _ = try MobilePrivateKey.read(
        from: root.appendingPathComponent("client"), authentication: "rsa")
    }
    try reject {
      _ = try MobilePrivateKey.read(
        from: root.appendingPathComponent("nonexistent-key"), authentication: "ed25519")
    }
    let corrupted = Data("openssh-key-v1\0".utf8) + Data([255, 255, 255, 255])
    let text =
      "-----BEGIN OPENSSH PRIVATE KEY-----\n" + corrupted.base64EncodedString()
      + "\n-----END OPENSSH PRIVATE KEY-----\n"
    try reject { _ = try MobilePrivateKey.inspect(Data(text.utf8), authentication: "ed25519") }
    print("PASS: \(count) OpenSSH file format, bounds and algorithm scenarios")
  }
}
