#!/usr/bin/env python3
"""Regression checks for the App Store artifact rejection gates."""
import copy
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('verify_app', ROOT / 'dist/ios/verify_app.py')
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)


class ReleaseMetadataTests(unittest.TestCase):
    def setUp(self):
        self.info = dict(CFBundleIdentifier=verify.APP_ID, IonCloudKitEnvironment='Production',
                         CFBundleSupportedPlatforms=['iPhoneOS'], UIDeviceFamily=[1, 2],
                         CFBundleShortVersionString='1.0', CFBundleVersion='2')
        self.manifest = plistlib.loads(
            (ROOT / 'macos/Sources/App/iOS/PrivacyInfo.xcprivacy').read_bytes())

    def test_audited_metadata_is_accepted(self):
        self.assertEqual(verify.metadata_errors(self.info, self.manifest), [])

    def test_rejects_wrong_product_and_development_environment(self):
        for key, value in [('CFBundleIdentifier', 'com.example.other'),
                           ('IonCloudKitEnvironment', 'Development'),
                           ('CFBundleSupportedPlatforms', ['iPhoneSimulator']),
                           ('CFBundleVersion', 'preview'), ('UIDeviceFamily', [1]),
                           ('UIBackgroundModes', ['audio'])]:
            with self.subTest(key=key):
                info = dict(self.info, **{key: value})
                self.assertTrue(verify.metadata_errors(info, self.manifest))

    def test_rejects_tracking_or_changed_collection(self):
        for key, value in [('NSPrivacyTracking', True),
                           ('NSPrivacyTrackingDomains', ['example.com']),
                           ('NSPrivacyCollectedDataTypes', [{}])]:
            with self.subTest(key=key):
                manifest = dict(self.manifest, **{key: value})
                self.assertTrue(verify.metadata_errors(self.info, manifest))

    def test_rejects_missing_or_expanded_required_reasons(self):
        for entries in [[], self.manifest['NSPrivacyAccessedAPITypes'][1:]]:
            manifest = dict(self.manifest, NSPrivacyAccessedAPITypes=entries)
            self.assertTrue(verify.metadata_errors(self.info, manifest))
        manifest = copy.deepcopy(self.manifest)
        manifest['NSPrivacyAccessedAPITypes'][0]['NSPrivacyAccessedAPITypeReasons'].append('invalid')
        self.assertTrue(verify.metadata_errors(self.info, manifest))

    def test_rejects_generic_archive_before_app_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            archive = Path(directory) / 'Generic.xcarchive'
            archive.mkdir()
            (archive / 'Info.plist').write_bytes(plistlib.dumps({'ArchiveVersion': 2}))
            with self.assertRaisesRegex(ValueError, 'generic archive'):
                verify.inspect_app(archive)


if __name__ == '__main__':
    unittest.main()
