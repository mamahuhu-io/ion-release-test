import Foundation

@main struct MobileHostModelTests {
  static func main() throws {
    var host = MobileHost()
    host.hostname = "example.test"
    host.username = "alice"
    try host.validate()
    let binding = host.credentialAccount
    var renamed = host
    renamed.name = "Production"
    renamed.group = "Work"
    renamed.favorite = true
    precondition(
      renamed.credentialAccount == binding, "Organization edits must retain credential binding")
    var changed = host
    changed.port = 2222
    precondition(changed.credentialAccount != binding, "Port change must isolate credentials")
    changed = host
    changed.username = "bob"
    precondition(changed.credentialAccount != binding, "User change must isolate credentials")
    changed = host
    changed.hostname = "other.test"
    precondition(
      changed.credentialAccount != binding, "Destination change must isolate credentials")
    changed = host
    changed.authentication = "ed25519"
    precondition(
      changed.credentialAccount != binding, "Authentication change must isolate credentials")
    changed = host
    changed.id = UUID()
    precondition(
      changed.credentialAccount != binding, "Different host records must not share secrets")
    changed = host
    changed.hostname = "EXAMPLE.TEST"
    precondition(changed.credentialAccount == binding, "DNS case must not change endpoint identity")
    let restored = try JSONDecoder().decode(MobileHost.self, from: JSONEncoder().encode(host))
    precondition(
      restored == host && restored.credentialAccount == binding,
      "Restart must preserve stable identity")
    for invalidPort in [0, -1, 65536] {
      changed = host
      changed.port = invalidPort
      do {
        try changed.validate()
        fatalError("Invalid port accepted")
      } catch {}
    }
    for invalidHost in ["", "host name", "host\nname"] {
      changed = host
      changed.hostname = invalidHost
      do {
        try changed.validate()
        fatalError("Invalid host accepted")
      } catch {}
    }
    changed = host
    changed.authentication = "unsupported"
    do {
      try changed.validate()
      fatalError("Unknown authentication accepted")
    } catch {}
    print("PASS: 15 mobile host validation, persistence and credential isolation scenarios")
  }
}
