#!/usr/bin/env python3
"""Read-only validation of an installed-profile Ion Debug CloudKit build."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile

# Set by the release owner; never commit a real Team ID to the public tree.
TEAM_ID = os.environ.get('ION_APPLE_TEAM_ID', '')


def run(*command):
    return subprocess.run(command, capture_output=True, check=True)


def validate_policy(info, policy):
    expected = TEAM_ID + '.io.mamahuhu.ion.debug'
    checks = [
        (info.get('CFBundleIdentifier') == 'io.mamahuhu.ion.debug', 'Debug must have its own Bundle ID'),
        (info.get('CFBundleDisplayName') == 'Ion Debug', 'Debug must have a distinct display name'),
        (policy.get('com.apple.application-identifier') == expected, 'Debug application identifier mismatch'),
        (policy.get('keychain-access-groups') == [expected], 'Debug must use only its own Keychain group'),
        (policy.get('com.apple.developer.icloud-container-identifiers') == ['iCloud.io.mamahuhu.ion'], 'Unexpected CloudKit container'),
        (policy.get('com.apple.developer.icloud-services') == ['CloudKit'], 'Unexpected iCloud services'),
        (policy.get('com.apple.developer.icloud-container-environment') == 'Development', 'Debug must never select Production'),
    ]
    for valid, reason in checks:
        if not valid:
            raise ValueError(reason)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('application', type=Path)
    args = parser.parse_args()
    if not TEAM_ID:
        raise SystemExit('Set ION_APPLE_TEAM_ID to the Apple Developer Team ID')
    app = args.application.resolve()
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    policy = plistlib.loads(run('codesign', '-d', '--entitlements', ':-', str(app)).stdout)
    validate_policy(info, policy)
    run('codesign', '--verify', '--deep', '--strict', str(app))
    display = run('codesign', '-dvv', str(app)).stderr.decode()
    if 'Authority=Apple Development:' not in display or 'TeamIdentifier=' + TEAM_ID not in display:
        raise ValueError('Debug must use the expected team Apple Development identity')
    profile = plistlib.loads(run('security', 'cms', '-D', '-i', str(app / 'Contents/embedded.provisionprofile')).stdout)
    expiry = profile['ExpirationDate'].replace(tzinfo=datetime.timezone.utc)
    if expiry <= datetime.datetime.now(datetime.timezone.utc):
        raise ValueError('Development profile expired')
    authorized = profile['Entitlements']
    if authorized.get('com.apple.application-identifier') != policy['com.apple.application-identifier']:
        raise ValueError('Profile does not authorize this Debug app')
    environments = authorized.get('com.apple.developer.icloud-container-environment', [])
    if 'Development' not in ([environments] if isinstance(environments, str) else environments):
        raise ValueError('Profile does not authorize Development CloudKit')
    if 'iCloud.io.mamahuhu.ion' not in authorized.get('com.apple.developer.icloud-container-identifiers', []):
        raise ValueError('Profile does not authorize the Ion container')
    # macOS development profiles may omit get-task-allow; validate the actual
    # Apple Development signer, registered device and certificate instead.
    hardware = json.loads(run('/usr/sbin/system_profiler', 'SPHardwareDataType', '-json').stdout)['SPHardwareDataType'][0]
    if not profile.get('ProvisionsAllDevices') and hardware['provisioning_UDID'] not in profile.get('ProvisionedDevices', []):
        raise ValueError('Development profile does not authorize this Mac')
    with tempfile.TemporaryDirectory(prefix='ion-debug-verification-', dir='/tmp') as directory:
        prefix = str(Path(directory) / 'signer')
        run('codesign', '-d', '--extract-certificates=' + prefix, str(app))
        if Path(prefix + '0').read_bytes() not in profile.get('DeveloperCertificates', []):
            raise ValueError('Profile and actual signing certificate differ')
        environment = dict(os.environ, LLVM_PROFILE_FILE=str(Path(directory) / 'version-%p.profraw'))
        version = subprocess.check_output([str(app / 'Contents/MacOS/ion'), '--version'], env=environment, text=True)
        if not re.search(r'build mode\s*:\s*\.Debug\b', version):
            raise ValueError('zig build run should use a Debug Zig core')
    print('DEBUG_IDENTITY_KEYCHAIN_DEVELOPMENT_PROFILE_AND_CORE_OK')
    print('executable_sha256=' + hashlib.sha256((app / 'Contents/MacOS/ion').read_bytes()).hexdigest())


if __name__ == '__main__':
    main()
