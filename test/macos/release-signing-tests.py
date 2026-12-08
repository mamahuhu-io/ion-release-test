#!/usr/bin/env python3
"""Offline regression checks for release profile selection and re-signing."""
import copy
import datetime
import hashlib
import importlib.util
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'dist/macos'))

# Synthetic identities for offline tests; never use a real Team ID here.
TEAM = 'ABCDE12345'
BUNDLE = 'io.mamahuhu.ion'
APP = TEAM + '.' + BUNDLE
os.environ['ION_APPLE_TEAM_ID'] = TEAM
os.environ['ION_SIGNING_IDENTITY'] = 'Developer ID Application: Example (' + TEAM + ')'
os.environ['ION_KEYCHAIN_PROFILE'] = 'offline-test-keychain'


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / 'dist/macos' / (name + '.py'))
    value = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(value)
    return value


verify = module('verify_release')
notary = module('notarize')
dmg = module('package_dmg')
CERT = b'offline-test-certificate'
IDENTITIES = hashlib.sha1(CERT).hexdigest().upper() + ' "Developer ID Application: Example (' + TEAM + ')"'


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.profile = {
            'ExpirationDate': datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1),
            'Platform': ['OSX'], 'TeamIdentifier': [TEAM], 'ProvisionsAllDevices': True,
            'DeveloperCertificates': [CERT],
            'Entitlements': {'com.apple.application-identifier': APP,
                             'keychain-access-groups': [TEAM + '.*'],
                             'com.apple.developer.icloud-container-identifiers': ['iCloud.io.mamahuhu.ion'],
                             'com.apple.developer.icloud-services': ['CloudKit'],
                             'com.apple.developer.icloud-container-environment': ['Development', 'Production']}}

    def errors(self):
        return verify.profile_errors(self.profile, BUNDLE, TEAM, IDENTITIES)

    def test_valid_developer_id_profile(self):
        self.assertEqual(self.errors(), [])

    def test_missing_cloudkit_container_rejected(self):
        self.profile['Entitlements']['com.apple.developer.icloud-container-identifiers'] = []
        self.assertTrue(self.errors())

    def test_wrong_cloudkit_container_rejected(self):
        self.profile['Entitlements']['com.apple.developer.icloud-container-identifiers'] = ['iCloud.other']
        self.assertTrue(self.errors())

    def test_missing_cloudkit_service_rejected(self):
        self.profile['Entitlements']['com.apple.developer.icloud-services'] = []
        self.assertTrue(self.errors())

    def test_apple_wildcard_cloudkit_service_authorization_accepted(self):
        self.profile['Entitlements']['com.apple.developer.icloud-services'] = '*'
        self.profile['Entitlements']['com.apple.developer.icloud-container-environment'] = 'Production'
        self.assertEqual(self.errors(), [])

    def test_development_only_cloudkit_rejected(self):
        self.profile['Entitlements']['com.apple.developer.icloud-container-environment'] = ['Development']
        self.assertTrue(self.errors())

    def test_expired(self):
        self.profile['ExpirationDate'] -= datetime.timedelta(days=2)
        self.assertTrue(self.errors())

    def test_missing_expiry(self):
        del self.profile['ExpirationDate']
        self.assertTrue(self.errors())

    def test_development_profile_rejected(self):
        self.profile['ProvisionsAllDevices'] = False
        self.profile['ProvisionedDevices'] = ['test-device']
        self.assertTrue(self.errors())

    def test_debug_permission_rejected(self):
        self.profile['Entitlements']['get-task-allow'] = True
        self.assertTrue(self.errors())

    def test_other_app_rejected(self):
        self.profile['Entitlements']['com.apple.application-identifier'] = TEAM + '.other'
        self.assertTrue(self.errors())

    def test_other_team_rejected(self):
        self.profile['TeamIdentifier'] = ['OTHER']
        self.assertTrue(self.errors())

    def test_ios_rejected(self):
        self.profile['Platform'] = ['iOS']
        self.assertTrue(self.errors())

    def test_missing_keychain_group_rejected(self):
        self.profile['Entitlements']['keychain-access-groups'] = []
        self.assertTrue(self.errors())

    def test_profile_without_matching_private_identity_rejected(self):
        self.profile['DeveloperCertificates'] = [b'other-certificate']
        self.assertTrue(self.errors())

    def test_certificate_and_team_must_be_same_identity(self):
        identities = IDENTITIES.replace(TEAM, 'OTHER') + '\nApple Development: Example (' + TEAM + ')'
        with patch.object(verify, 'codesigning_identities', return_value=identities):
            with self.assertRaises(SystemExit):
                verify.preflight_signing(TEAM)

    def policy(self, policy):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / 'Ion.app'
            (app / 'Contents').mkdir(parents=True)
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': BUNDLE}))
            result = subprocess.CompletedProcess([], 0, stdout=plistlib.dumps(policy))
            with patch.object(notary.subprocess, 'run', return_value=result):
                return plistlib.loads(notary.signed_entitlements(app))

    def test_resigning_preserves_expanded_entitlements(self):
        policy = copy.deepcopy(self.profile['Entitlements'])
        policy['keychain-access-groups'] = [APP]
        policy['com.apple.security.device.audio-input'] = True
        self.assertEqual(self.policy(policy), policy)

    def test_resigning_rejects_raw_source_entitlements(self):
        policy = {'com.apple.application-identifier': '$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)'}
        with self.assertRaises(ValueError):
            self.policy(policy)

    def test_resigning_rejects_debuggable_app(self):
        policy = {'com.apple.application-identifier': APP, 'keychain-access-groups': [APP],
                  'com.apple.security.get-task-allow': True}
        with self.assertRaises(ValueError):
            self.policy(policy)

    def check_release_policy(self, *, debug=False, timestamp=True, certificate=CERT):
        profile = copy.deepcopy(self.profile)
        profile['ExpirationDate'] = profile['ExpirationDate'].replace(tzinfo=None)
        policy = copy.deepcopy(profile['Entitlements'])
        policy['keychain-access-groups'] = [APP]
        policy['com.apple.developer.icloud-container-environment'] = 'Production'
        if debug:
            policy['com.apple.security.get-task-allow'] = True
        display = 'Authority=Developer ID Application: Example\nflags=0x10000(runtime)\n'
        if timestamp:
            display += 'Timestamp=Oct 18 2026\n'

        def run(command, **_):
            if any(value.startswith('--extract-certificates=') for value in command):
                prefix = next(value.split('=', 1)[1] for value in command if value.startswith('--extract-certificates='))
                Path(prefix + '0').write_bytes(certificate)
                stdout = ''
            elif command[0] == 'security':
                stdout = plistlib.dumps(profile).decode()
            else:
                stdout = plistlib.dumps(policy).decode()
            return subprocess.CompletedProcess(command, 0, stdout=stdout, stderr='')

        with patch.object(verify, 'codesign_display', return_value=display), patch.object(verify, 'run', side_effect=run):
            verify.require_release_policy(Path('/offline/Ion.app'), BUNDLE, TEAM)

    def test_release_policy_accepts_matching_profile_and_signer(self):
        self.check_release_policy()

    def test_release_policy_rejects_injected_debugging(self):
        with self.assertRaises(SystemExit):
            self.check_release_policy(debug=True)

    def test_release_policy_rejects_missing_timestamp(self):
        with self.assertRaises(SystemExit):
            self.check_release_policy(timestamp=False)

    def test_release_policy_rejects_wrong_signing_certificate(self):
        with self.assertRaises(SystemExit):
            self.check_release_policy(certificate=b'other-certificate')

    def test_release_artifact_rejects_debug_core(self):
        result = subprocess.CompletedProcess([], 0, stdout='Build Config\n  - build mode    : .Debug\n')
        with patch.object(verify, 'run', return_value=result), self.assertRaises(SystemExit):
            verify.require_optimized_core(Path('/offline/Ion.app'))

    def test_release_artifact_accepts_optimized_core(self):
        for mode in ['ReleaseFast', 'ReleaseSafe', 'ReleaseSmall', 'fast', 'safe', 'small']:
            result = subprocess.CompletedProcess([], 0, stdout='Build Config\n  - build mode    : .' + mode + '\n')
            with patch.object(verify, 'run', return_value=result):
                verify.require_optimized_core(Path('/offline/Ion.app'))

    def test_dmg_preserves_notarized_app_and_only_signs_the_disk_image(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / 'Ion.app'
            contents = app / 'Contents'
            contents.mkdir(parents=True)
            (contents / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString': '0.1.22'}))
            (contents / 'fixture-signature').write_bytes(b'expanded-entitlements-and-stapled-ticket')
            output = Path(folder) / 'Ion.dmg'
            commands = []
            copied = []

            def run(command, **_):
                commands.append(command)
                if command[0] == 'ditto':
                    shutil.copytree(command[1], command[2])
                    copied.append(Path(command[2]))
                if command[0] == 'python3' and copied and command[2] == str(copied[0]):
                    self.assertEqual((copied[0] / 'Contents/fixture-signature').read_bytes(),
                                     b'expanded-entitlements-and-stapled-ticket')
                if command[:2] == ['hdiutil', 'create']:
                    output.write_bytes(b'offline-test-image')
                return subprocess.CompletedProcess(command, 0, stdout='', stderr='')

            with patch.object(sys, 'argv', ['package_dmg', str(app), '--output', str(output)]), patch.object(dmg, 'run', side_effect=run):
                self.assertEqual(dmg.main(), 0)
            signatures = [command for command in commands if command[0] == 'codesign']
            self.assertEqual(len(signatures), 1)
            self.assertEqual(signatures[0][-1], str(output.resolve()))
            self.assertIn('--timestamp', signatures[0])
            self.assertFalse(any('--entitlements' in command for command in commands))
            self.assertTrue(any(command[0] == 'python3' and command[2] == str(copied[0])
                                and '--allow-unnotarized' not in command for command in commands))

    def test_dmg_signing_retries_without_dropping_timestamp(self):
        command = ['codesign', '--force', '--sign', 'offline-identity', '--timestamp', '/offline/Ion.dmg']
        failure = subprocess.CompletedProcess(command, 1, stdout='', stderr='timestamp service unavailable')
        success = subprocess.CompletedProcess(command, 0, stdout='', stderr='')
        with patch.object(dmg, 'run', side_effect=[failure, success]) as run, patch.object(dmg.time, 'sleep'):
            dmg.sign_disk_image(command)
        self.assertEqual([call.args[0] for call in run.call_args_list], [command, command])

    def test_dmg_signing_permanent_failure_remains_fatal(self):
        command = ['codesign', '--force', '--sign', 'offline-identity', '--timestamp', '/offline/Ion.dmg']
        failure = subprocess.CompletedProcess(command, 1, stdout='', stderr='identity unavailable')
        with patch.object(dmg, 'run', return_value=failure) as run, patch.object(dmg.time, 'sleep'):
            with self.assertRaises(subprocess.CalledProcessError):
                dmg.sign_disk_image(command)
        self.assertEqual(run.call_count, 3)


class ReleaseScriptArgumentsTests(unittest.TestCase):
    def invoke(self, *arguments):
        return subprocess.run(['/bin/bash', str(ROOT / 'dist/macos/build_release.sh'), *arguments],
                              capture_output=True, text=True)

    def test_help_is_safe_without_a_build_or_credentials(self):
        result = self.invoke('--help')
        self.assertEqual(result.returncode, 0)
        self.assertIn('no notarization upload', result.stdout)

    def test_missing_or_invalid_versions_fail_before_building(self):
        for arguments in [[], ['--version'], ['--version', '../../escape'], ['--version', '01.2.3']]:
            with self.subTest(arguments=arguments):
                self.assertNotEqual(self.invoke(*arguments).returncode, 0)

    def test_formal_distribution_rejects_dirty_source_before_signing(self):
        with tempfile.TemporaryDirectory() as folder:
            fake_git = Path(folder) / 'git'
            fake_git.write_text('#!/bin/sh\ncase "$1" in\nrev-parse) echo public-fixture-commit;;\nrev-list) echo 123;;\nstatus) echo " M fixture.txt";;\n*) exit 1;;\nesac\n')
            fake_git.chmod(0o755)
            environment = dict(os.environ, PATH=folder + os.pathsep + os.environ['PATH'])
            result = subprocess.run(['/bin/bash', str(ROOT / 'dist/macos/build_release.sh'),
                                     '--version', '0.1.22', '--notarize'],
                                    env=environment, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('requires a clean worktree', result.stderr)
            self.assertNotIn('checking local codesigning identities', result.stdout)

    def test_dmg_requires_explicit_notarization(self):
        result = self.invoke('--version', '0.1.22', '--dmg')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('--dmg requires --notarize', result.stderr)


if __name__ == '__main__':
    unittest.main()
