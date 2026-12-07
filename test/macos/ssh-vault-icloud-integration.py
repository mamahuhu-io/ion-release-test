#!/usr/bin/env python3
"""Opt-in real CloudKit check using synthetic data in a unique disposable zone.

Usage: script.py SIGNED_ION_APP --run-cloud-test
Uses that app's actual identity/profile/entitlements. Never accesses the normal
Ion sync zone, on-disk vault, credentials or local authentication Keychain.
Two local repositories on one Mac are not a two-device acceptance result.
"""
import argparse
import ast
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('application', type=Path)
parser.add_argument('--expected-environment', choices=['Development', 'Production'], default='Production')
parser.add_argument('--run-cloud-test', action='store_true', required=True)
args = parser.parse_args()
application = args.application.resolve()
info = plistlib.loads((application / 'Contents/Info.plist').read_bytes())
signed = subprocess.run(['codesign', '-dvv', str(application)], capture_output=True, text=True, check=True)
authority = re.search(r'^Authority=(.+)$', signed.stderr, re.M)
assert authority, 'A provisioned, signed Ion application is required'
entitlements = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(application)], stderr=subprocess.DEVNULL)
policy = plistlib.loads(entitlements)
assert policy.get('com.apple.developer.icloud-container-identifiers') == ['iCloud.io.mamahuhu.ion']
assert policy.get('com.apple.developer.icloud-container-environment') == args.expected_environment
assert info['CFBundleIdentifier'] == ('io.mamahuhu.ion.debug' if args.expected_environment == 'Development' else 'io.mamahuhu.ion')
inventory = ast.parse((ROOT / 'test/macos/sftp-unit-tests.py').read_text())
sources = next(ast.literal_eval(node) for node in ast.walk(inventory)
               if isinstance(node, ast.List) and any(isinstance(item, ast.Constant) and item.value == 'SSHHostStore.swift' for item in node.elts))
with tempfile.TemporaryDirectory(prefix='ion-icloud-probe-', dir='/tmp') as folder:
    root = Path(folder)
    app = root / 'IonCloudProbe.app'
    binary = app / 'Contents/MacOS/probe'
    binary.parent.mkdir(parents=True)
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': info['CFBundleIdentifier'], 'CFBundleExecutable': 'probe',
        'CFBundlePackageType': 'APPL', 'CFBundleName': 'Ion Controlled iCloud Test'}))
    (app / 'Contents/embedded.provisionprofile').write_bytes((application / 'Contents/embedded.provisionprofile').read_bytes())
    entitlements_file = root / 'policy.plist'; entitlements_file.write_bytes(entitlements)
    main = root / 'main.swift'
    main.write_text(r'''
import CloudKit
import Foundation
final class ProbeKeys: SSHVaultKeyStore {
    func read(id: UUID) throws -> Data? { nil }
    func write(_ key: Data, id: UUID) throws { }
    func remove(id: UUID) throws { }
}
@main struct Probe {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let zoneName = "IonSyncAcceptance-" + UUID().uuidString
        let backend = SSHVaultCloudKit(zoneName: zoneName)
        let database = CKContainer(identifier: SSHVaultCloudKit.containerID).privateCloudDatabase
        let zone = CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
        func fixture(_ name: String) throws -> SSHHostRepository {
            let path = root.appendingPathComponent(name)
            let catalog = SSHHostCatalog(url: path.appendingPathComponent("catalog.json")); try catalog.load()
            return SSHHostRepository(store: SSHHostStore(homeDirectory: path), catalog: catalog,
                vault: SSHVault(url: path.appendingPathComponent("vault.json"), keys: ProbeKeys()))
        }
        var created = false
        do {
            let account = try await backend.account()
            guard account.hasPrefix(CommandLine.arguments[2] + ":") else { throw SSHSyncError.accountChanged }
            print("CLOUD_ACCOUNT_AVAILABLE_" + CommandLine.arguments[2].uppercased())
            let one = try fixture("one"), two = try fixture("two")
            let password = "controlled cloud test " + UUID().uuidString
            try await one.save(.init(alias: "cloud-fixture", hostname: "192.0.2.10", user: "fixture"), replacing: nil, organization: nil)
            _ = try await one.migrate(password: password)
            let a = SSHVaultSyncController(repository: one, backend: backend)
            created = true // Even a failed write may have created the zone.
            await a.enable()
            guard a.lastSuccess != nil else { throw SSHCatalogError.invalid(a.status) }
            let remote = try await backend.fetch(account: account)
            guard let remote, String(data: remote.bytes, encoding: .utf8)?.contains("192.0.2.10") == false else { throw SSHSyncError.invalid }
            print("CLOUD_ENCRYPTED_WRITE_AND_READ_OK")
            let b = SSHVaultSyncController(repository: two, backend: backend)
            await b.previewJoin(password: password)
            guard b.joinPreview?.hostCount == 1, !two.vault.exists else { throw SSHCatalogError.invalid(b.status) }
            await b.confirmJoin()
            guard two.managedHost(alias: "cloud-fixture") != nil else { throw SSHCatalogError.invalid(b.status) }
            print("CLOUD_SECOND_LOCAL_REPOSITORY_JOIN_OK")
            a.start() // Match an open settings window with vault observers installed.
            try a.beginLocalRemoval()
            let removal = try one.prepareLocalRemoval(backup: root.appendingPathComponent("exports/before-removal.json"))
            try one.removeLocalVault(removal); a.endLocalRemoval()
            let retained = try await backend.fetch(account: account)
            guard !one.vault.exists, one.managedHosts().isEmpty,
                  retained?.bytes == remote.bytes, retained?.revision == remote.revision else { throw SSHSyncError.invalid }
            print("CLOUD_LOCAL_REMOVAL_KEEPS_REMOTE_OK")
            await a.previewJoin(password: password)
            guard a.joinPreview?.hostCount == 1 else { throw SSHCatalogError.invalid(a.status) }
            await a.confirmJoin()
            guard one.vault.unlocked, one.managedHost(alias: "cloud-fixture") != nil else { throw SSHCatalogError.invalid(a.status) }
            print("CLOUD_SAME_MAC_REDOWNLOAD_AFTER_REMOVAL_OK")
            try one.vault.update { $0.hosts[0].connection.hostname = "192.0.2.11" }
            try two.vault.update { $0.hosts[0].connection.hostname = "192.0.2.12" }
            await a.synchronize(); await b.synchronize()
            guard let conflict = b.conflicts.first else { throw SSHCatalogError.invalid(b.status) }
            b.choices[conflict.id] = true; await b.synchronize(); await a.synchronize()
            guard one.managedHost(alias: "cloud-fixture")?.hostname == "192.0.2.12" else { throw SSHCatalogError.invalid(a.status) }
            print("CLOUD_CONCURRENT_EDIT_REVIEW_OK")
            do {
                try await backend.save(remote.bytes, replacing: remote.revision, account: account)
                throw SSHSyncError.invalid
            } catch SSHSyncError.remoteChanged { print("CLOUD_STALE_WRITE_REJECTED") }
            try await one.delete(SSHHost(alias: "cloud-fixture", source: one.store.managedConfigURL, managed: true))
            await a.synchronize(); await b.synchronize()
            guard two.managedHosts().isEmpty, !b.deletedItems.isEmpty else { throw SSHCatalogError.invalid(b.status) }
            print("CLOUD_DELETE_PROPAGATION_OK")
            _ = try await database.deleteRecordZone(withID: zone)
            created = false
            print("CLOUD_TEST_ZONE_REMOVED")
        } catch {
            if created {
                do { _ = try await database.deleteRecordZone(withID: zone); print("CLOUD_TEST_ZONE_REMOVED_AFTER_FAILURE") }
                catch { print("CLOUD_TEST_CLEANUP_FAILED zone=" + zoneName + " error=" + error.localizedDescription) }
            }
            throw error
        }
    }
}
''')
    subprocess.run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(root / 'modules'),
                    *[str(ROOT / 'macos/Sources/Features/SSH' / name) for name in sources],
                    str(main), '-o', str(binary)], check=True)
    subprocess.run(['codesign', '--force', '--options', 'runtime', '--timestamp', '--sign', authority[1],
                    '--entitlements', str(entitlements_file), str(app)], check=True)
    subprocess.run([str(binary), str(root / 'data'), args.expected_environment], check=True, timeout=300)
