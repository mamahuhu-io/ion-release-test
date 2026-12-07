#!/usr/bin/env python3
"""Run the current Apple crypto implementation against Windows public fixtures.

Extracts the envelope and crypto declarations verbatim; minimal error stubs only.
Does not claim Apple UI, catalog validation, Keychain or full-app acceptance.
"""
import argparse, pathlib, subprocess
ROOT = pathlib.Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('fixtures', nargs='+', type=pathlib.Path)
args = parser.parse_args()
out = ROOT / 'windows/artifacts/w3-vault'
out.mkdir(parents=True, exist_ok=True)
source = (ROOT / 'macos/Sources/Features/SSH/SSHVault.swift').read_text()
envelope = source[source.index('struct SSHVaultEnvelope:'):source.index('struct SSHVaultBackupPreview')]
crypto = source[source.index('enum SSHVaultCrypto {'):source.index('protocol SSHVaultKeyStore')]
harness = '''import Foundation
import CryptoKit
import CommonCrypto
import Security
enum SSHVaultError: Error { case invalidFormat, invalidPassword, invalidRecovery }
enum SSHCatalogError: Error { case invalid(String) }
enum L10n { static func tr(_ s: String) -> String { s } }
''' + envelope + crypto + r'''
struct Fixture: Codable {
    let notice: String
    let password: String
    let recovery_key: String
    let plaintext: String?
    let envelope: SSHVaultEnvelope
}
for cluster in ["e\u{301}", "👨‍👩‍👧‍👦", "🇨🇳"] {
    let eleven = String(repeating: cluster, count: 11)
    let twelve = String(repeating: cluster, count: 12)
    guard eleven.count == 11, twelve.count == 12 else { fatalError("Grapheme count mismatch") }
    do { _ = try SSHVaultCrypto.create(Data(), password: eleven); fatalError("Accepted 11 characters") }
    catch SSHCatalogError.invalid(_) { }
    _ = try SSHVaultCrypto.create(Data(), password: twelve)
    print("PASS Swift grapheme password boundary")
}
for path in CommandLine.arguments.dropFirst() {
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let bytes = try JSONEncoder().encode(fixture.envelope)
    let passwordKey = try SSHVaultCrypto.unlock(bytes, password: fixture.password)
    let recoveryKey = try SSHVaultCrypto.recover(bytes, recovery: fixture.recovery_key)
    guard passwordKey == recoveryKey else { fatalError("Key mismatch") }
    let payload = try SSHVaultCrypto.open(fixture.envelope.ciphertext, key: SymmetricKey(data: passwordKey), id: fixture.envelope.id, kind: "payload")
    if let text = fixture.plaintext {
        guard Data(base64Encoded: text) == payload else { fatalError("Payload mismatch") }
    }
    print("PASS Swift reads password, recovery and exact payload: \(URL(fileURLWithPath: path).lastPathComponent)")
    // Generate independent randomized fixtures with Swift, preserving original bytes.
    let password = "  Swift-fixture-e\u{301}-🔒-password  "
    let (created, _, recovery) = try SSHVaultCrypto.create(payload, password: password)
    let emitted = Fixture(notice: "PUBLIC TEST FIXTURE; no user secrets", password: password, recovery_key: recovery, plaintext: payload.base64EncodedString(), envelope: created)
    try JSONEncoder().encode(emitted).write(to: URL(fileURLWithPath: path + ".swift.json"))
    print("PASS Swift emits randomized fixture")
}
'''
(out / 'vault-interop.swift').write_text(harness)
subprocess.run(['swiftc', str(out / 'vault-interop.swift'), '-o', str(out / 'vault-interop')], check=True)
subprocess.run([str(out / 'vault-interop'), *[str(p.resolve()) for p in args.fixtures]], check=True)
