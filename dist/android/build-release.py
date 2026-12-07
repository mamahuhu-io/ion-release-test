#!/usr/bin/env python3
"""Build a production release with a persistent private local signing identity."""
import argparse
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--create-signing', action='store_true', help='Create a new identity only if no signing configuration exists')
parser.add_argument('--validate-debug', action='store_true', help='Also run isolated storage and Compose navigation regression tests on the selected emulator')
args = parser.parse_args()
folder = Path.home() / ('Library/Application Support/Ion/AndroidSigning' if sys.platform == 'darwin' else '.local/share/ion/android-signing')
config = folder / 'signing.json'
java = Path(os.environ['JAVA_HOME']) / 'bin' if os.environ.get('JAVA_HOME') else None
supplied = {name: os.environ.get(name) for name in ['ION_ANDROID_KEYSTORE', 'ION_ANDROID_KEY_ALIAS', 'ION_ANDROID_STORE_PASSWORD', 'ION_ANDROID_KEY_PASSWORD']}
if all(supplied.values()):
    values = supplied
elif any(supplied.values()):
    sys.exit('Provide all four ION_ANDROID_* signing variables together.')
elif not config.exists():
    if not args.create_signing:
        sys.exit('No local production signing configuration. Supply the ION_ANDROID_* environment variables or explicitly create a new identity.')
    folder.mkdir(parents=True, mode=0o700, exist_ok=True)
    folder.chmod(0o700)
    store = folder / 'ion-release.p12'
    if store.exists():
        sys.exit('Existing keystore without configuration; refusing to overwrite or replace it.')
    password = secrets.token_urlsafe(36)
    keytool = str(java / 'keytool') if java else 'keytool'
    with tempfile.NamedTemporaryFile(mode='w', prefix='ion-signing-', delete=True) as handle:
        os.chmod(handle.name, 0o600)
        handle.write(password)
        handle.flush()
        subprocess.run([keytool, '-genkeypair', '-keystore', str(store), '-storetype', 'PKCS12', '-alias', 'ion-release',
                        '-keyalg', 'RSA', '-keysize', '3072', '-validity', '10000', '-dname', 'CN=Ion Android Release',
                        '-storepass:file', handle.name, '-keypass:file', handle.name], check=True)
    store.chmod(0o600)
    values = {'ION_ANDROID_KEYSTORE': str(store), 'ION_ANDROID_KEY_ALIAS': 'ion-release',
              'ION_ANDROID_STORE_PASSWORD': password, 'ION_ANDROID_KEY_PASSWORD': password}
    fd = os.open(config, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, 'w') as handle:
        json.dump(values, handle)
else:
    values = json.loads(config.read_text())
    if not Path(values['ION_ANDROID_KEYSTORE']).is_file():
        sys.exit('Configured release keystore is missing; recover it rather than creating a different identity.')
    if config.stat().st_mode & 0o077:
        sys.exit('Signing configuration permissions must be 0600.')
env = dict(os.environ, **values)
command = [str(ROOT / 'android/gradlew'), '-p', str(ROOT / 'android'), 'formatKotlin', ':app:assembleRelease', ':app:bundleRelease', ':app:lintRelease']
if args.validate_debug:
    command += [':data:testDebugUnitTest', ':app:connectedDebugAndroidTest', '-Pandroid.testInstrumentationRunnerArguments.class=io.mamahuhu.ion.android.AndroidCoreTest,io.mamahuhu.ion.android.UiNavigationTest']
subprocess.run(command, cwd=ROOT, env=env, check=True)
print('Signed production APK/AAB built. Signing identity remains outside the repository at: ' + str(folder))
