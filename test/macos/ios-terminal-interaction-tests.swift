import Foundation

@main struct MobileTerminalInteractionTests {
  static func main() throws {
    func check(_ value: Bool, _ name: String) throws {
      if !value { throw NSError(domain: name, code: 1) }
    }
    let empty = MobileTerminalScrollState()
    try check(empty.atLatest && !empty.hasHistory && empty.thumb(track: 400).length == 400, "empty")
    let first = MobileTerminalScrollState(total: 1000, offset: 0, visible: 40)
    try check(!first.atLatest && first.thumb(track: 400).origin == 0, "top")
    let middle = MobileTerminalScrollState(total: 1000, offset: 480, visible: 40)
    try check(middle.thumb(track: 400).origin == 188, "middle-minimum-thumb")
    let bottom = MobileTerminalScrollState(total: 1000, offset: 960, visible: 40)
    try check(bottom.atLatest && bottom.thumb(track: 400).origin == 376, "bottom")
    let huge = MobileTerminalScrollState(total: .max, offset: .max, visible: 30)
    try check(huge.atLatest && huge.thumb(track: 10).length == 10, "bounded-overflow-safe")
    let resized = MobileTerminalScrollState(total: 20, offset: 0, visible: 40)
    try check(resized.atLatest && !resized.hasHistory, "short-output")

    let password = try MobileConnectionPlan.resolve(authentication: "password", password: "saved")
    try check(password.prompt == nil && password.password == "saved", "saved-password-direct")
    try check(
      try MobileConnectionPlan.resolve(authentication: "password").prompt == .password,
      "missing-password")
    try check(
      try MobileConnectionPlan.resolve(authentication: "password", password: "").prompt
        == .password, "empty-password")
    for kind in ["ed25519", "rsa"] {
      let plain = try MobileConnectionPlan.resolve(
        authentication: kind, privateKeyEncrypted: false, passphrase: "unused")
      try check(plain.prompt == nil && plain.passphrase.isEmpty, "plain-key-direct")
      let encrypted = try MobileConnectionPlan.resolve(
        authentication: kind, privateKeyEncrypted: true, passphrase: "saved")
      try check(encrypted.prompt == nil && encrypted.passphrase == "saved", "encrypted-key-direct")
      let missing = try MobileConnectionPlan.resolve(
        authentication: kind, privateKeyEncrypted: true)
      try check(missing.prompt == .passphrase, "encrypted-key-needs-passphrase")
      do {
        _ = try MobileConnectionPlan.resolve(authentication: kind)
        throw NSError(domain: "missing-key-not-rejected", code: 1)
      } catch MobileError.message {}
    }
    do {
      _ = try MobileConnectionPlan.resolve(authentication: "agent")
      throw NSError(domain: "unsupported-auth-not-rejected", code: 1)
    } catch MobileError.message {}
    print("PASS: 6 scroll geometry cases and 12 connection credential cases")
  }
}
