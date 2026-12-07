#!/usr/bin/env python3
import base64
import importlib.util
import json
import os
import struct
import sys
import plistlib
import zipfile
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding
from pathlib import Path
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'dist/updates'))
def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module

package = load('windows_package', 'dist/updates/package_windows.py')
sparkle = load('sparkle_verify', 'dist/updates/verify_sparkle.py')
release = load('release_validate', 'dist/updates/validate_release.py')
identity = load('release_identity', 'dist/updates/release_identity.py')

def make_windows_app(app, architecture):
    required = ['Ion.App.exe', 'Ion.App.dll', 'coreclr.dll', 'hostpolicy.dll', 'Microsoft.UI.Xaml.dll',
                'ion-windows-core.dll', 'ion-windows-renderer.dll', 'ion-windows-ssh.dll', 'ion-product-core.dll',
                'ion-session-launcher.exe', 'ion-ssh.exe', 'ion-ssh.runtimeconfig.json', 'ion-webdav.dll', 'Ion.pri',
                'updater/Ion.Updater.exe', 'updater/Ion.Updater.dll', 'updater/Ion.Updater.runtimeconfig.json',
                'updater/coreclr.dll', 'updater/hostpolicy.dll']
    header = bytearray(256); header[:2] = b'MZ'; struct.pack_into('<I', header, 0x3c, 0x80)
    header[0x80:0x84] = b'PE\0\0'; struct.pack_into('<H', header, 0x84, (0x8664 if architecture == 'x64' else 0xaa64))
    for name in required:
        file = app / name; file.parent.mkdir(exist_ok=True); file.write_bytes(header)

class ReleaseTests(unittest.TestCase):
    def test_windows_package_and_signature(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); app = root / 'app'; app.mkdir()
            make_windows_app(app, 'x64')
            key = root / 'sign.key'
            subprocess.run(['openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:3072', '-out', str(key)], check=True, capture_output=True)
            out = root / 'out'
            public = package.package(app, out, 'owner/Ion', 'v1.2.3', '1.2.3.4', 'x64', key)
            public_file = root / 'public.der'; public_file.write_bytes(base64.b64decode(public))
            def verify():
                return subprocess.run(['openssl', 'dgst', '-sha256', '-keyform', 'DER', '-verify', str(public_file), '-sigopt', 'rsa_padding_mode:pss', '-sigopt', 'rsa_pss_saltlen:digest', '-signature', str(out/'windows-x64.sig'), str(out/'windows-x64.json')], capture_output=True).returncode
            self.assertEqual(verify(), 0)
            manifest = json.loads((out/'windows-x64.json').read_text())
            self.assertEqual(manifest['architecture'], 'x64')
            self.assertEqual(manifest['url'], 'https://github.com/owner/Ion/releases/download/v1.2.3/Ion-v1.2.3-windows-x64.zip')
            if os.environ.get('ION_DOTNET'):
                subprocess.run([os.environ['ION_DOTNET'], 'run', '--project', str(ROOT/'test/updates/Ion.UpdateTests.csproj'),
                                '--', '--verify-assets', str(out), public, 'x64'], check=True)
            with self.assertRaises(ValueError): package.package(app, out, 'owner/Ion', 'v1.2.3', '1.2.3.4', 'x64', key)
            with self.assertRaises(ValueError): package.package(app, app/'nested', 'owner/Ion', 'v1.2.3', '1.2.3.4', 'x64', key)
            with self.assertRaises(ValueError): package.package(app, root/'wrong-key', 'owner/Ion', 'v1.2.3', '1.2.3.4', 'x64', key, 'wrong')
            self.assertFalse((root/'wrong-key').exists())
            with self.assertRaises(ValueError): package.package(app, out, 'owner/Ion', 'v1.2.4', '1.2.3.4', 'x64', key)
            with self.assertRaises(ValueError): package.package(app, out, 'owner/Ion', 'v1.2.3', '1.2.3.4', 'arm64', key)
            with (out/'windows-x64.json').open('ab') as file: file.write(b' ')
            self.assertNotEqual(verify(), 0)
            with self.assertRaises(ValueError): package.package(app, out, 'bad/repo/extra', 'v1.2.3', '1.2.3.4', 'x64', key)
            (app/'Ion.App.exe').unlink()
            with self.assertRaises(ValueError): package.package(app, out, 'owner/Ion', 'v1.2.3', '1.2.3.4', 'x64', key)

    def test_sparkle_key_archive_and_length(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); archive = root/'Ion.zip'; archive.write_bytes(b'signed archive')
            key = Ed25519PrivateKey.generate()
            public = base64.b64encode(key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
            signature = base64.b64encode(key.sign(archive.read_bytes())).decode()
            feed = root/'appcast.xml'
            feed.write_text(f'<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><enclosure url="https://github.com/owner/Ion/releases/download/v1/Ion.zip" length="14" sparkle:edSignature="{signature}"/></item></channel></rss>')
            sparkle.verify(feed, root, public)
            archive.write_bytes(b'changed archive')
            with self.assertRaises(Exception): sparkle.verify(feed, root, public)

    def test_github_feed_validation(self):
        with tempfile.TemporaryDirectory() as temporary:
            import os
            env = dict(os.environ, ION_UPDATE_REPOSITORY='owner/Ion')
            subprocess.run(['python3', str(ROOT/'dist/macos/appcast.py'), 'init', temporary], env=env, check=True)
            feed = Path(temporary)/'stable/appcast.xml'
            tree = ET.parse(feed); channel = tree.getroot().find('channel')
            self.assertEqual(channel.findtext('link'), 'https://github.com/owner/Ion/releases/latest/download/appcast.xml')
            item = ET.SubElement(channel, 'item')
            enclosure = ET.SubElement(item, 'enclosure', {'url':'https://github.com/owner/Ion/releases/download/v1.2.3/Ion.zip', 'length':'123', '{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature':base64.b64encode(bytes(64)).decode()})
            ET.SubElement(item, '{http://www.andymatuschak.org/xml-namespaces/sparkle}version').text = '4'
            ET.SubElement(item, '{http://www.andymatuschak.org/xml-namespaces/sparkle}shortVersionString').text = '1.2.3'
            tree.write(feed)
            command = ['python3', str(ROOT/'dist/macos/appcast.py'), 'validate', temporary]
            subprocess.run(command, env=env, check=True)
            enclosure.set('url', 'https://github.com/attacker/Ion/releases/download/v1/Ion.zip'); tree.write(feed)
            self.assertNotEqual(subprocess.run(command, env=env, capture_output=True).returncode, 0)

    def test_complete_release_contract(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary); out = root/'assets'; out.mkdir()
            key = root/'windows.key'
            subprocess.run(['openssl', 'genpkey', '-algorithm', 'RSA', '-pkeyopt', 'rsa_keygen_bits:3072', '-out', str(key)], check=True, capture_output=True)
            windows_key = None
            for arch in ('x64', 'arm64'):
                app = root/arch; app.mkdir(); make_windows_app(app, arch)
                windows_key = package.package(app, out, 'owner/Ion', 'v1.2.3', '1.2.3.4', arch, key)
                self.assertFalse((app/'ion-installation.json').exists())
            ed = Ed25519PrivateKey.generate()
            sparkle_key = base64.b64encode(ed.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)).decode()
            zip_name = 'Ion-1.2.3-4-stable.zip'
            def mac_bundle(repository='owner/Ion'):
                info = dict(IONUpdateRepository=repository, SUPublicEDKey=sparkle_key,
                            CFBundleShortVersionString='1.2.3', CFBundleVersion='4')
                with zipfile.ZipFile(out/zip_name, 'w') as archive:
                    archive.writestr('Ion.app/Contents/Info.plist', plistlib.dumps(info))
                data = (out/zip_name).read_bytes()
                signature = base64.b64encode(ed.sign(data)).decode()
                (out/'appcast.xml').write_text(f'<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><link>https://github.com/owner/Ion/releases/latest/download/appcast.xml</link><item><sparkle:version>4</sparkle:version><sparkle:shortVersionString>1.2.3</sparkle:shortVersionString><enclosure url="https://github.com/owner/Ion/releases/download/v1.2.3/{zip_name}" length="{len(data)}" sparkle:edSignature="{signature}"/></item></channel></rss>')
            mac_bundle()
            dmg = out/'Ion-1.2.3-4-universal.dmg'; dmg.write_bytes(b'synthetic DMG')
            def validate(): return release.validate(out, 'owner/Ion', '1.2.3', 4, sparkle_key, windows_key)
            self.assertEqual(validate(), 9)
            self.assertEqual(len((out/'SHA256SUMS').read_text().splitlines()), 9)
            extra = out/'unrelated.zip'; extra.write_bytes(b'extra')
            with self.assertRaises(ValueError): validate()
            extra.unlink(); dmg.unlink()
            with self.assertRaises(ValueError): validate()
            dmg.write_bytes(b'synthetic DMG')
            mac_bundle('attacker/Ion')
            with self.assertRaises(ValueError): validate()
            mac_bundle()
            signature = out/'windows-x64.sig'; original = signature.read_bytes(); signature.write_bytes(bytes(len(original)))
            with self.assertRaises(Exception): validate()
            signature.write_bytes(original)
            self.assertEqual(validate(), 9)

    def test_release_identity_guards(self):
        identity.validate('1.2.3', 100, {'tag_name':'v1.2.2'})
        for version, build in [('1.2', 100), ('01.2.3', 100), ('1.2.3', 0), ('1.2.3', 65535), ('65535.0.0', 100)]:
            with self.assertRaises(ValueError): identity.validate(version, build)
        for tag in ('v1.2.3', 'v1.3.0', 'not-a-version'):
            with self.assertRaises(ValueError): identity.validate('1.2.3', 100, {'tag_name':tag})
        with tempfile.TemporaryDirectory() as temporary:
            feed = Path(temporary)/'previous.xml'
            feed.write_text('<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item><sparkle:version>100</sparkle:version></item></channel></rss>')
            with self.assertRaises(ValueError): identity.validate('1.2.3', 99, previous_appcast=feed)
            identity.validate('1.2.3', 101, previous_appcast=feed)

if __name__ == '__main__': unittest.main()
