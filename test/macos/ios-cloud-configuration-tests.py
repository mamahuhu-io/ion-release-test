#!/usr/bin/env python3
"""Check iOS CloudKit environment isolation and explicit shared-source ownership."""
from pathlib import Path
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


class CloudConfigurationTests(unittest.TestCase):
    def test_cloud_entitlements_have_one_shared_container(self):
        for name, environment in [('IonIOS.entitlements', 'Development'), ('IonIOSRelease.entitlements', 'Production')]:
            with self.subTest(name=name):
                value = plistlib.loads((ROOT / 'macos' / name).read_bytes())
                self.assertEqual(value['com.apple.developer.icloud-container-identifiers'], ['iCloud.io.mamahuhu.ion'])
                self.assertEqual(value['com.apple.developer.icloud-services'], ['CloudKit'])
                self.assertEqual(value['com.apple.developer.icloud-container-environment'], environment)
                self.assertEqual(value['keychain-access-groups'], ['$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)'])

    def test_local_build_has_no_cloud_capabilities(self):
        value = plistlib.loads((ROOT / 'macos/IonIOSLocal.entitlements').read_bytes())
        self.assertFalse(any('icloud' in key for key in value))

    def test_environment_is_in_explicit_info_plist(self):
        value = plistlib.loads((ROOT / 'macos/IonIOSInfo.plist').read_bytes())
        self.assertEqual(value['IonCloudKitEnvironment'], '$(ION_CLOUDKIT_ENVIRONMENT)')
        project = (ROOT / 'macos/Ghostty.xcodeproj/project.pbxproj').read_text()
        for entitlement, environment in [('IonIOS.entitlements', 'Development'), ('IonIOSRelease.entitlements', 'Production'), ('IonIOSLocal.entitlements', 'Disabled')]:
            self.assertRegex(project, r'CODE_SIGN_ENTITLEMENTS = ' + re.escape(entitlement) + r';\s+INFOPLIST_FILE = IonIOSInfo.plist;\s+ION_CLOUDKIT_ENVIRONMENT = ' + environment + ';')

    def test_validation_entry_point_is_opt_in(self):
        source = (ROOT / 'macos/Sources/App/iOS/MobileCloudValidation.swift').read_text()
        self.assertTrue(source.startswith('#if ION_CLOUD_VALIDATION\n'))
        self.assertIn('io.mamahuhu.ion.ios.cloud-validation', source)
        self.assertIn('IonMobileInterop-', source)
        app = (ROOT / 'macos/Sources/App/iOS/iOSApp.swift').read_text()
        self.assertIn('#if DEBUG && ION_CLOUD_VALIDATION', app)


if __name__ == '__main__':
    unittest.main()
