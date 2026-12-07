#!/usr/bin/env python3
"""Exercise the installed Sparkle tools with a disposable ad-hoc signed app. No Keychain or network access."""
import base64
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat, PrivateFormat, NoEncryption
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'dist/updates'))
from verify_sparkle import verify

TOOL = os.environ.get('ION_SPARKLE_GENERATE_APPCAST')


@unittest.skipUnless(sys.platform == 'darwin' and TOOL, 'Set ION_SPARKLE_GENERATE_APPCAST on macOS')
class SparkleToolTest(unittest.TestCase):
    def test_generated_feed_matches_disposable_bundle_and_key(self):
        with tempfile.TemporaryDirectory(prefix='ion-sparkle-offline-') as temporary:
            root = Path(temporary); source = root/'source'; source.mkdir(); app = source/'Ion.app'
            contents = app/'Contents'; executable = contents/'MacOS'/'Ion'; executable.parent.mkdir(parents=True)
            shutil.copy('/usr/bin/true', executable)
            key = Ed25519PrivateKey.generate()
            public = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
            info = dict(CFBundleIdentifier='io.mamahuhu.ion.update-fixture', CFBundleName='Ion', CFBundleExecutable='Ion',
                        CFBundlePackageType='APPL', CFBundleShortVersionString='1.2.3', CFBundleVersion='4',
                        LSMinimumSystemVersion='14.0', IONUpdateRepository='owner/Ion', SUPublicEDKey=base64.b64encode(public).decode())
            (contents/'Info.plist').write_bytes(plistlib.dumps(info))
            subprocess.run(['codesign', '--force', '--sign', '-', str(app)], check=True, capture_output=True)
            private = root/'fixture.key'
            private.write_bytes(base64.b64encode(key.private_bytes(Encoding.Raw, PrivateFormat.Raw, NoEncryption())))
            private.chmod(0o600)
            feeds = root/'feeds'
            env = dict(os.environ, ION_UPDATE_REPOSITORY='owner/Ion')
            subprocess.run([sys.executable, str(ROOT/'dist/macos/appcast.py'), 'init', str(feeds)], env=env, check=True)
            directory = feeds/'stable'; archive = directory/'Ion-1.2.3-4-stable.zip'
            subprocess.run(['ditto', '-c', '-k', '--keepParent', str(app), str(archive)], check=True)
            command = [TOOL, '--ed-key-file', str(private), '--download-url-prefix', 'https://github.com/owner/Ion/releases/download/v1.2.3/', str(directory)]
            generated = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(generated.returncode, 0, generated.stdout+generated.stderr)
            script = 'import sys; sys.path.insert(0,sys.argv[1]); from package_release import normalize_appcast; from pathlib import Path; normalize_appcast(Path(sys.argv[2]),"stable",sys.argv[3])'
            subprocess.run([sys.executable, '-c', script, str(ROOT/'dist/macos'), str(directory/'appcast.xml'), 'https://github.com/owner/Ion/releases/download/v1.2.3/'], env=env, check=True)
            subprocess.run([sys.executable, str(ROOT/'dist/macos/appcast.py'), 'validate', str(feeds)], env=env, check=True)
            verify(directory/'appcast.xml', directory, info['SUPublicEDKey'])


if __name__ == '__main__': unittest.main()
