#!/usr/bin/env python3
"""Test production WebDAV credential storage across processes using one random service.

Pass a signed Ion.app. Never reads real vaults, saved accounts or cloud data.
The probe runs directly, without LaunchServices registration or replacing Ion.
"""
import ast
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[2]
application = Path(sys.argv[1]).resolve()
info = plistlib.loads((application / 'Contents/Info.plist').read_bytes())
signature = subprocess.run(['codesign', '-dvv', str(application)], capture_output=True, text=True, check=True)
authority = re.search(r'^Authority=(.+)$', signature.stderr, re.M)
assert authority, 'Use a signed Ion app'
policy = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(application)], capture_output=True, check=True).stdout
team_id = os.environ.get('ION_APPLE_TEAM_ID', '')
assert team_id, 'Set ION_APPLE_TEAM_ID to the Apple Developer Team ID'
assert plistlib.loads(policy)['keychain-access-groups'] == [team_id + '.' + info['CFBundleIdentifier']]
names = []
for node in ast.walk(ast.parse((ROOT / 'test/macos/sftp-unit-tests.py').read_text())):
    if isinstance(node, ast.For) and isinstance(node.target, ast.Name) and node.target.id == 'name' and isinstance(node.iter, ast.List):
        for name in ast.literal_eval(node.iter):
            if (ROOT / 'macos/Sources/Features/SSH' / name).is_file() and name not in names:
                names.append(name)
with tempfile.TemporaryDirectory(prefix='ion-sync-keychain-', dir='/tmp') as temporary:
    root = Path(temporary)
    app = root / 'KeychainProbe.app'
    binary = app / 'Contents/MacOS/probe'
    binary.parent.mkdir(parents=True)
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=info['CFBundleIdentifier'], CFBundleExecutable='probe', CFBundlePackageType='APPL')))
    shutil.copyfile(application / 'Contents/embedded.provisionprofile', app / 'Contents/embedded.provisionprofile')
    entitlements = root / 'entitlements.plist'
    entitlements.write_bytes(policy)
    source = root / 'Probe.swift'
    source.write_text(r'''
import Foundation
@MainActor extension SSHHostManagerModel {
 func connectInCurrentTerminal() { }
 func connectInCurrentTerminal(_ host: SSHHost) { }
 func connectInNewWindow() { }
 func connectInNewWindow(_ host: SSHHost) { }
}
@main struct Probe {
 static func main() throws {
  let args = CommandLine.arguments
  guard args.count == 4, let id = UUID(uuidString: args[2]), UUID(uuidString: args[3]) != nil else { fatalError("Invalid fixture ID") }
  let service = (Bundle.main.bundleIdentifier ?? "invalid") + ".sync-test." + args[3]
  let store = SSHSyncExtensionCredentials(service: service)
  func target(namespace: String = "development") -> SSHSyncExtensionConfiguration {
   .init(profileID: id, provider: "io.mamahuhu.ion.sync.webdav", endpoint: "https://fixture.invalid/",
         username: "fixture", directory: "/", namespace: namespace, authentication: "password")
  }
  switch args[1] {
  case "write":
   guard try store.read(target()) == nil else { fatalError("Unexpected existing fixture") }
   try store.write("synthetic-fixture-secret", target: target())
  case "read":
   guard try store.read(target()) == "synthetic-fixture-secret" else { fatalError("Persistence failed") }
   guard try store.read(target(namespace: "production")) == nil,
         try SSHSyncExtensionCredentials(service: service + ".other-app").read(target()) == nil else { fatalError("Isolation failed") }
   try store.write("rotated-fixture-secret", target: target())
   guard try store.read(target()) == "rotated-fixture-secret" else { fatalError("Rotation failed") }
  case "cleanup":
   try store.remove(target())
   guard try store.read(target()) == nil else { fatalError("Cleanup failed") }
  default: fatalError("Invalid phase")
  }
  print("PASS " + args[1] + " " + (Bundle.main.bundleIdentifier ?? "invalid"))
 }
}
''')
    subprocess.run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', '/tmp/ion-sync-keychain-probe-modules',
                    *[str(ROOT / 'macos/Sources/Features/SSH' / n) for n in names], str(source), '-o', str(binary)], check=True)
    subprocess.run(['codesign', '--force', '--sign', authority[1], '--entitlements', str(entitlements), str(app)], check=True)
    profile_id, service_id = str(uuid.uuid4()), str(uuid.uuid4())
    try:
        for phase in ['write', 'read']:
            subprocess.run([str(binary), phase, profile_id, service_id], check=True, timeout=30)
    finally:
        subprocess.run([str(binary), 'cleanup', profile_id, service_id], check=True, timeout=30)
