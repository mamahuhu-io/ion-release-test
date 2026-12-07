#!/usr/bin/env python3
"""Verify real user-presence Keychain storage without showing authentication UI.

Pass a locally signed Debug Ion.app. Creates/removes only a random test service;
never reads the user's vault, saved credentials, or legacy Keychain entries.
"""
import ast
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DAV_FRAMEWORKS = ROOT / "macos/build/WebDAV/macos"
application = Path(sys.argv[1]).resolve()
info = plistlib.loads((application / 'Contents/Info.plist').read_bytes())
signature = subprocess.run(['codesign', '-dvv', str(application)], capture_output=True, text=True, check=True)
authority = re.search(r'^Authority=(.+)$', signature.stderr, re.M)
assert authority, 'Use a development-signed app, not ad-hoc signing'
entitlements = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(application)], capture_output=True, check=True).stdout
assert b'keychain-access-groups' in entitlements
sources = []
for node in ast.walk(ast.parse((ROOT / 'test/macos/sftp-service-integration.py').read_text())):
    if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'sources' for t in node.targets):
        sources.extend(ast.literal_eval(node.value.generators[0].iter))
with tempfile.TemporaryDirectory(prefix='ion-local-auth-keychain-', dir='/tmp') as temporary:
    root = Path(temporary)
    app = root / 'KeychainProbe.app'
    executable = app / 'Contents/MacOS/probe'
    executable.parent.mkdir(parents=True)
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': info['CFBundleIdentifier'], 'CFBundleExecutable': 'probe',
        'CFBundlePackageType': 'APPL', 'CFBundleName': 'Ion Local Authentication Test'}))
    profile = application / 'Contents/embedded.provisionprofile'
    if profile.exists():
        (app / 'Contents/embedded.provisionprofile').write_bytes(profile.read_bytes())
    policy = root / 'entitlements.plist'
    policy.write_bytes(entitlements)
    main = root / 'probe.swift'
    main.write_text(r'''
import Foundation
import LocalAuthentication
import Security
@main struct Probe {
    static func main() throws {
        let id = UUID(), keys = SSHVaultKeychain(service: "io.mamahuhu.ion.local-auth-test." + UUID().uuidString)
        let context = LAContext(); context.interactionNotAllowed = true
        defer { context.invalidate(); try? keys.remove(id: id) }
        guard try !keys.contains(id: id) else { fatalError("Unexpected test item") }
        try keys.write(SSHVaultCrypto.random(32), id: id, context: context)
        guard try keys.contains(id: id) else { fatalError("Protected item not found") }
        do {
            _ = try keys.read(id: id, context: context)
            fatalError("Protected secret readable without user interaction")
        } catch {
            guard error.localizedDescription.contains(String(errSecInteractionNotAllowed)) else { throw error }
        }
        try keys.remove(id: id)
        guard try !keys.contains(id: id) else { fatalError("Test item cleanup failed") }
        print("PROTECTED_KEYCHAIN_SIGNED_APP_OK; NONINTERACTIVE_READ_DENIED; TEST_ITEM_REMOVED")
    }
}
''')
    subprocess.run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-parse-as-library',
                    '-F', str(DAV_FRAMEWORKS), '-framework', 'IonDAV',
                    '-Xlinker', '-rpath', '-Xlinker', str(DAV_FRAMEWORKS),
                    '-module-cache-path', '/tmp/ion-local-auth-probe-modules',
                    *[str(ROOT / 'macos/Sources/Features/SSH' / n) for n in sources], str(main), '-o', str(executable)], check=True)
    subprocess.run(['codesign', '--force', '--sign', authority[1], '--entitlements', str(policy), str(app)], check=True)
    subprocess.run([str(executable)], check=True, timeout=30)
