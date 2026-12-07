#!/usr/bin/env python3
"""Offline CI-signing tests: no real Keychain, signing credentials or Apple requests."""
import base64
import contextlib
import datetime
import importlib.util
import io
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT/'dist/macos'))
import notary_service

spec = importlib.util.spec_from_file_location('ci_signing', ROOT/'.github/scripts/macos-ci-signing.py')
ci = importlib.util.module_from_spec(spec); spec.loader.exec_module(ci)

TEAM = 'ABCDE12345'
UUID = '11111111-2222-3333-4444-555555555555'


class SigningEnvironmentTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.state = self.root/'state.json'
        self.home = self.root/'home'; self.home.mkdir()
        self.env = dict(APPLE_CERTIFICATE=base64.b64encode(b'fixture-p12').decode(),
                        APPLE_CERTIFICATE_PASSWORD='fixture-certificate-password',
                        APPLE_SIGNING_IDENTITY=f'Developer ID Application: Fixture ({TEAM})',
                        APPLE_ID='fixture@example.invalid', APPLE_PASSWORD='fixture-app-password', APPLE_TEAM_ID=TEAM,
                        ION_PROVISIONING_PROFILE_BASE64=base64.b64encode(b'fixture-profile').decode(),
                        GITHUB_ENV=str(self.root/'github-env'))
        self.profile = dict(UUID=UUID, Name='Ion fixture', Platform=['OSX'], TeamIdentifier=[TEAM], ProvisionsAllDevices=True,
            DeveloperCertificates=[b'fixture-certificate'], ExpirationDate=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)+datetime.timedelta(days=1),
            Entitlements={'com.apple.application-identifier':TEAM+'.io.mamahuhu.ion', 'keychain-access-groups':[TEAM+'.*'],
                'com.apple.developer.icloud-container-identifiers':['iCloud.io.mamahuhu.ion'],
                'com.apple.developer.icloud-services':['CloudKit'], 'com.apple.developer.icloud-container-environment':'Production'})
        self.commands = []
        self.installed = self.home/'Library/Developer/Xcode/UserData/Provisioning Profiles'/(UUID+'.provisionprofile')
        self.stack = contextlib.ExitStack()
        self.stack.enter_context(patch.dict(os.environ, self.env))
        self.stack.enter_context(patch.object(Path, 'home', return_value=self.home))
        self.stack.enter_context(patch.object(ci, 'preflight_signing'))
        self.stack.enter_context(patch.object(ci, 'preflight_profile'))
        self.stack.enter_context(patch.object(ci, 'run', side_effect=self.fake_run))
        self.output = self.stack.enter_context(contextlib.redirect_stdout(io.StringIO()))

    def tearDown(self):
        self.stack.close(); self.temporary.cleanup()

    def fake_run(self, command, description):
        self.commands.append(command)
        if command == ['security', 'list-keychains', '-d', 'user']:
            return '"/fixture/login keychain-db"\n"/fixture/second.keychain-db"\n'
        if command[:2] == ['security', 'find-identity']:
            return hashlib.sha1(b'fixture-certificate').hexdigest().upper() + f' "Developer ID Application: Fixture ({TEAM})"'
        if command[:3] == ['security', 'cms', '-D']:
            return plistlib.dumps(self.profile).decode()
        if command[:2] == ['security', 'create-keychain']:
            Path(command[-1]).write_bytes(b'fixture-keychain')
        if command[:2] == ['security', 'delete-keychain']:
            Path(command[-1]).unlink()
        return ''

    def test_setup_and_cleanup_round_trip(self):
        ci.setup(self.state)
        state = json.loads(self.state.read_text())
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o600)
        self.assertTrue(self.installed.exists())
        command = next(c for c in self.commands if c[:3] == ['xcrun', 'notarytool', 'store-credentials'])
        self.assertEqual(command[-2:], ['--keychain', state['keychain']])
        environment = (self.root/'github-env').read_text()
        self.assertIn('ION_PROVISIONING_PROFILE='+UUID, environment)
        self.assertIn('ION_NOTARY_KEYCHAIN='+state['keychain'], environment)
        self.assertNotIn(self.env['APPLE_PASSWORD'], environment+self.output.getvalue())
        self.assertNotIn(self.env['APPLE_CERTIFICATE_PASSWORD'], environment+self.output.getvalue())
        ci.cleanup(self.state)
        self.assertFalse(self.state.exists()); self.assertFalse(self.installed.exists())
        self.assertFalse(Path(state['folder']).exists())
        self.assertIn(['security', 'list-keychains', '-d', 'user', '-s', '/fixture/login keychain-db', '/fixture/second.keychain-db'], self.commands)
        ci.cleanup(self.state)  # Idempotent always() cleanup.

    def test_uppercase_profile_uuid_is_preserved_for_xcode_lookup(self):
        profile_uuid = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE'
        self.profile['UUID'] = profile_uuid
        ci.setup(self.state)
        ci.preflight_profile.assert_called_once_with(profile_uuid, 'io.mamahuhu.ion', TEAM)
        self.assertIn('ION_PROVISIONING_PROFILE='+profile_uuid, (self.root/'github-env').read_text())
        ci.cleanup(self.state)

    def test_existing_profile_is_restored(self):
        self.installed.parent.mkdir(parents=True); self.installed.write_bytes(b'previous profile')
        ci.setup(self.state); ci.cleanup(self.state)
        self.assertEqual(self.installed.read_bytes(), b'previous profile')

    def test_wrong_team_profile_is_rejected_before_import(self):
        self.profile['TeamIdentifier']=['OTHER12345']
        with self.assertRaisesRegex(ValueError, 'different team'): ci.setup(self.state)
        self.assertFalse(any(c[:2] == ['security', 'import'] for c in self.commands))
        self.assertFalse(self.state.exists())

    def test_imported_certificate_must_be_in_the_profile(self):
        self.profile['DeveloperCertificates']=[b'other-certificate']
        with self.assertRaisesRegex(ValueError, 'does not match Ion profile'): ci.setup(self.state)
        self.assertFalse(self.state.exists()); self.assertFalse(self.installed.exists())

    def test_missing_cloudkit_is_rejected(self):
        self.profile['Entitlements']['com.apple.developer.icloud-container-identifiers']=[]
        with self.assertRaisesRegex(ValueError, 'CloudKit'): ci.setup(self.state)
        self.assertFalse(self.installed.exists())

    def test_missing_secret_does_not_change_keychain(self):
        with patch.dict(os.environ, APPLE_PASSWORD=''):
            with self.assertRaisesRegex(ValueError, 'APPLE_PASSWORD'): ci.setup(self.state)
        self.assertFalse(self.commands)

    def test_wrong_signing_identity_team_rejected(self):
        with patch.dict(os.environ, APPLE_SIGNING_IDENTITY='Developer ID Application: Fixture (OTHER12345)'):
            with self.assertRaises(ValueError): ci.setup(self.state)
        self.assertFalse(self.commands)

    def test_import_failure_cleans_up(self):
        def failing(command, description):
            if command[:2] == ['security','import']: raise RuntimeError('certificate import failed')
            return self.fake_run(command, description)
        with patch.object(ci, 'run', side_effect=failing):
            with self.assertRaisesRegex(RuntimeError, 'import failed'): ci.setup(self.state)
        self.assertFalse(self.state.exists()); self.assertFalse(self.installed.exists())
        self.assertFalse((self.root/'ion-signing').exists())

    def test_cleanup_continues_after_restore_error_and_can_retry(self):
        ci.setup(self.state)
        def failing(command, description):
            if command[:4] == ['security','list-keychains','-d','user']: raise RuntimeError('restore failed')
            return self.fake_run(command, description)
        with patch.object(ci, 'run', side_effect=failing), self.assertRaises(RuntimeError): ci.cleanup(self.state)
        state = json.loads(self.state.read_text())
        self.assertFalse(Path(state['certificate']).exists()); self.assertFalse(self.installed.exists())
        ci.cleanup(self.state); self.assertFalse(self.state.exists())

    def test_base64_wrap_is_supported_but_invalid_input_rejected(self):
        self.assertEqual(ci.decode(' Zm\n9v '), b'foo')
        with self.assertRaises(ValueError): ci.decode('not base64!')


class NotaryTests(unittest.TestCase):
    def result(self, status='Accepted', code=0):
        return subprocess.CompletedProcess([], code, stdout=json.dumps(dict(status=status,id=UUID)), stderr='')

    def test_accepted_submission_uses_explicit_keychain_and_deadline(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(notary_service.subprocess, 'run', return_value=self.result()) as run:
            result = notary_service.submit(Path('Ion.zip'), 'fixture-profile', keychain='/fixture/temp.keychain-db', timeout=42, log_directory=folder)
            self.assertEqual(result['status'],'Accepted')
            command = run.call_args.args[0]
            self.assertIn('--keychain', command); self.assertIn('42s', command)
            self.assertEqual(run.call_args.kwargs['timeout'],162)
            self.assertEqual((Path(folder)/'Ion.zip.submission.json').stat().st_mode & 0o777,0o600)

    def test_rejected_status_even_with_zero_exit_is_failure_and_fetches_log(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(notary_service.subprocess,'run',return_value=self.result('Invalid')) as run:
            with self.assertRaisesRegex(RuntimeError,'not accepted'): notary_service.submit(Path('Ion.dmg'),'fixture',log_directory=folder)
            self.assertEqual(run.call_count,2)
            self.assertEqual(run.call_args.args[0][:3],['xcrun','notarytool','log'])

    def test_nonzero_exit_with_accepted_status_is_failure(self):
        with patch.object(notary_service.subprocess,'run',return_value=self.result(code=1)):
            with self.assertRaises(RuntimeError): notary_service.submit(Path('Ion.zip'),'fixture')

    def test_invalid_json_hides_tool_output(self):
        response=subprocess.CompletedProcess([],1,stdout='fixture-secret-do-not-echo',stderr='fixture-secret-do-not-echo')
        with patch.object(notary_service.subprocess,'run',return_value=response):
            with self.assertRaises(RuntimeError) as error: notary_service.submit(Path('Ion.zip'),'fixture')
            self.assertNotIn('fixture-secret', str(error.exception))

    def test_process_timeout_is_bounded(self):
        with patch.object(notary_service.subprocess,'run',side_effect=subprocess.TimeoutExpired('notarytool',1)):
            with self.assertRaisesRegex(RuntimeError,'deadline'): notary_service.submit(Path('Ion.zip'),'fixture')

    def test_credential_command_failure_does_not_print_password(self):
        result=subprocess.CompletedProcess([],1,stdout='',stderr='fixture-password')
        with patch.object(ci.subprocess,'run',return_value=result):
            with self.assertRaises(RuntimeError) as error: ci.run(['security','import','--password','fixture-password'],'Import certificate')
            self.assertNotIn('fixture-password',str(error.exception))

    def test_app_and_dmg_entrypoints_forward_explicit_notary_keychain(self):
        for filename, arguments in [('notarize', []), ('package_dmg', ['--notarize'])]:
            spec = importlib.util.spec_from_file_location('ci_fixture_'+filename, ROOT/'dist/macos'/(filename+'.py'))
            module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
            with tempfile.TemporaryDirectory() as folder:
                app = Path(folder)/'Ion.app'; (app/'Contents').mkdir(parents=True)
                (app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':'1.2.3'}))
                argv=[filename, str(app), *arguments, '--keychain-profile', 'fixture', '--notary-keychain', '/fixture/notary.keychain-db', '--signing-identity', 'fixture-identity']
                if filename == 'package_dmg': argv += ['--output', str(Path(folder)/'Ion.dmg')]
                def fake_run(command, **kwargs):
                    if command[:2] == ['hdiutil','create']: Path(command[-1]).write_bytes(b'fixture')
                    return subprocess.CompletedProcess(command,0,stdout='',stderr='')
                with patch.object(sys,'argv',argv), patch.object(module,'run',side_effect=fake_run), patch.object(module,'submit_from_environment') as submit:
                    if filename == 'notarize':
                        with patch.object(module,'resign_for_notarization'): self.assertEqual(module.main(),0)
                    else: self.assertEqual(module.main(),0)
                    self.assertEqual(submit.call_count,1)
                    self.assertEqual(submit.call_args.args[1:],('fixture','/fixture/notary.keychain-db'))

    def test_credential_tool_timeout_is_bounded_and_does_not_echo_argv(self):
        with patch.object(ci.subprocess,'run',side_effect=subprocess.TimeoutExpired(['tool','fixture-password'],180)):
            with self.assertRaisesRegex(RuntimeError,'deadline') as error: ci.run(['tool','fixture-password'],'Credential tool')
            self.assertNotIn('fixture-password',str(error.exception))

    @unittest.skipUnless(shutil.which('nu'), 'Nushell is required to probe build arguments')
    def test_release_build_explicitly_receives_ci_signing_settings(self):
        with tempfile.TemporaryDirectory() as folder:
            root=Path(folder); capture=root/'capture.py'; arguments=root/'args.json'
            capture.write_text('import json,sys\nfrom pathlib import Path\nPath('+repr(str(arguments))+').write_text(json.dumps(sys.argv[1:]))\n')
            fake=root/'env'; fake.write_text('#!/bin/sh\nexec /usr/bin/python3 '+shlex_quote(str(capture))+' "$@"\n'); fake.chmod(0o755)
            env=dict(os.environ,PATH=folder+os.pathsep+os.environ['PATH'],ION_APPLE_TEAM_ID=TEAM,
                ION_SIGNING_IDENTITY=f'Developer ID Application: Fixture ({TEAM})',ION_SIGNING_KEYCHAIN='/fixture/keychain with spaces.keychain-db')
            result=subprocess.run([shutil.which('nu'),str(ROOT/'macos/build.nu'),'--configuration','Release','--action','clean'],env=env,capture_output=True,text=True)
            self.assertEqual(result.returncode,0,result.stderr)
            args=json.loads(arguments.read_text())
            self.assertIn('DEVELOPMENT_TEAM='+TEAM,args)
            self.assertIn('CODE_SIGN_IDENTITY='+env['ION_SIGNING_IDENTITY'],args)
            self.assertIn('OTHER_CODE_SIGN_FLAGS=$(inherited) --timestamp --keychain "/fixture/keychain with spaces.keychain-db"',args)
            self.assertFalse(any('APPLE_PASSWORD' in arg for arg in args))


def shlex_quote(value):
    import shlex
    return shlex.quote(value)


if __name__ == '__main__': unittest.main()
