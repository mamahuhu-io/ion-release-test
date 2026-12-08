#!/usr/bin/env python3
"""Build with the existing CI signing identity, kept in a disposable private directory."""
import argparse
import base64
import os
from pathlib import Path
import subprocess
import tempfile
from android_release import ROOT, identity, package


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('version', 'build', 'repository'):
        parser.add_argument('--'+name, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    certificate = (ROOT / 'android/release-certificate.sha256').read_text().strip()
    identity(args.version, args.build, args.repository, certificate)
    names = ('ION_ANDROID_KEYSTORE_BASE64', 'ION_ANDROID_STORE_PASSWORD', 'ION_ANDROID_KEY_ALIAS', 'ION_ANDROID_KEY_PASSWORD')
    for name in names:
        if not os.environ.get(name):
            raise SystemExit('Missing required CI signing secret: '+name)
    encoded = os.environ['ION_ANDROID_KEYSTORE_BASE64']
    if len(encoded) > 1024 * 1024:
        raise SystemExit('Android signing store is unexpectedly large')
    store = base64.b64decode(''.join(encoded.split()), validate=True)
    if not store:
        raise SystemExit('Empty Android signing store')
    with tempfile.TemporaryDirectory(prefix='ion-android-signing-', dir=os.environ['RUNNER_TEMP']) as temporary:
        root = Path(temporary)
        root.chmod(0o700)
        key = root / 'release.keystore'
        descriptor = os.open(key, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(store)
        env = dict(os.environ, ION_ANDROID_KEYSTORE=str(key))
        env.pop('ION_ANDROID_KEYSTORE_BASE64', None)
        subprocess.run([str(ROOT / 'android/gradlew'), '-p', str(ROOT / 'android'), '--no-daemon', '--console=plain',
                        ':app:assembleRelease', '-PionRequireReleaseSigning=true',
                        '-PionVersionName='+args.version, '-PionVersionCode='+args.build], cwd=ROOT, env=env, check=True)
        package(ROOT / 'android/app/build/outputs/apk/release/app-release.apk', args.output,
                args.version, args.build, args.repository, certificate)
    print('PASS signed universal APK; temporary signing store removed')


if __name__ == '__main__':
    main()
