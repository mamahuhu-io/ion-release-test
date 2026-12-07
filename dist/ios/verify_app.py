#!/usr/bin/env python3
"""Check a local iOS Release app/archive. Never uploads or modifies an artifact."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
APP_ID = 'io.mamahuhu.ion.ios'
TEAM_ID = os.environ.get('ION_APPLE_TEAM_ID', '')
REASONS = {
    'NSPrivacyAccessedAPICategoryUserDefaults': {'CA92.1'},
    'NSPrivacyAccessedAPICategoryFileTimestamp': {'C617.1', '3B52.1'},
    'NSPrivacyAccessedAPICategorySystemBootTime': {'35F9.1'},
}


def metadata_errors(info, manifest):
    errors = []
    if info.get('CFBundleIdentifier') != APP_ID:
        errors.append('Unexpected iOS bundle identifier')
    if info.get('IonCloudKitEnvironment') != 'Production':
        errors.append('Release app must declare Production CloudKit')
    if info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
        errors.append('Expected a physical iPhoneOS build')
    if set(info.get('UIDeviceFamily', [])) != {1, 2}:
        errors.append('Expected declared iPhone and iPad support')
    for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
        if not re.fullmatch(r'\d+(?:\.\d+){0,2}', str(info.get(key, ''))):
            errors.append(f'Invalid {key}')
    if info.get('UIBackgroundModes'):
        errors.append('Unexpected background modes: review intended usage')
    if manifest.get('NSPrivacyTracking') is not False or manifest.get('NSPrivacyTrackingDomains') != []:
        errors.append('Unexpected tracking declaration')
    if manifest.get('NSPrivacyCollectedDataTypes') != []:
        errors.append('Data collection changed: review privacy policy and App Store labels')
    reasons = {entry.get('NSPrivacyAccessedAPIType'): set(entry.get('NSPrivacyAccessedAPITypeReasons', []))
               for entry in manifest.get('NSPrivacyAccessedAPITypes', [])}
    if reasons != REASONS:
        errors.append('Required reason API declarations differ from audited usage')
    return errors


def inspect_app(path, *, allow_unsigned=False, require_distribution=False):
    if path.suffix == '.xcarchive':
        archive = plistlib.loads((path / 'Info.plist').read_bytes())
        properties = archive.get('ApplicationProperties', {})
        if (properties.get('ApplicationPath') != 'Applications/Ion.app'
                or properties.get('CFBundleIdentifier') != APP_ID):
            raise ValueError('Expected an application archive with Ion ApplicationProperties, not a generic archive')
    app = path / 'Products/Applications/Ion.app' if path.suffix == '.xcarchive' else path
    if app.name != 'Ion.app' or not app.is_dir():
        raise ValueError('Expected Ion.app or a Release .xcarchive containing Ion.app')
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    manifest = plistlib.loads((app / 'PrivacyInfo.xcprivacy').read_bytes())
    errors = metadata_errors(info, manifest)
    source_manifest = plistlib.loads((ROOT / 'macos/Sources/App/iOS/PrivacyInfo.xcprivacy').read_bytes())
    if manifest != source_manifest:
        errors.append('Packaged app privacy manifest differs from source')
    executable = app / info.get('CFBundleExecutable', 'Ion')
    imports = subprocess.check_output(['nm', '-u', str(executable)], text=True)
    dav = app / 'Frameworks/IonDAV.framework'
    dylibs = subprocess.check_output(['otool', '-L', str(executable)], text=True)
    if ('@rpath/IonDAV.framework/IonDAV' not in dylibs or not (dav / 'IonDAV').is_file()
            or not (dav / 'IonDAV-XML-COPYRIGHT.txt').is_file()):
        errors.append('Built-in WebDAV framework or dependency copyright is missing')
    forbidden = sorted(set(re.findall(r'(?m)^\s*(_(?:fork|vfork|execve|posix_spawn|posix_spawnp|system|popen))\s*$', imports)))
    if forbidden:
        errors.append('Unexpected local process imports: ' + ', '.join(forbidden))
    symbols = subprocess.check_output(['nm', str(executable)], text=True, stderr=subprocess.DEVNULL)
    # Archive stripping removes internal Swift symbols; runtime type metadata remains.
    runtime_strings = subprocess.check_output(['strings', str(executable)], text=True)
    markers = symbols + '\n' + runtime_strings
    for marker in ['MobileSSHValidationView', 'MobileCloudValidationView', 'MobileWebDAVValidation',
                   'ion-webdav-test-root.der', 'ion-webdav-test-network.txt', 'MobileLocalRuntime', 'MobileLocalTerminal']:
        if marker in markers:
            errors.append(f'Test/local runtime entry in Release app: {marker}')
    if 'MobileRootView' not in markers or 'MobilePrivacyView' not in markers or 'settings.privacy' not in runtime_strings:
        errors.append('Ordinary mobile root or privacy view is missing')
    if (app / 'MainMenu.nib').exists() or (app / 'Frameworks/Sparkle.framework').exists():
        errors.append('macOS-only resources included')
    if require_distribution and allow_unsigned:
        raise ValueError('--require-distribution cannot be combined with --allow-unsigned')
    signature = 'not checked (explicit unsigned archive)'
    if not allow_unsigned:
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
        entitlements = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(app)], stderr=subprocess.DEVNULL)
        entitlements = plistlib.loads(entitlements)
        if entitlements.get('com.apple.developer.icloud-container-environment') != 'Production':
            errors.append('Signed CloudKit environment must be Production')
        if not TEAM_ID:
            errors.append('Set ION_APPLE_TEAM_ID to verify the signed application identity')
        elif entitlements.get('application-identifier') != TEAM_ID + '.' + APP_ID:
            errors.append('Unexpected signed application identity')
        if entitlements.get('com.apple.developer.icloud-container-identifiers') != ['iCloud.io.mamahuhu.ion']:
            errors.append('Unexpected signed CloudKit container')
        signature = ('verified development signature; Production CloudKit' if entitlements.get('get-task-allow')
                     else 'verified signature; Production CloudKit; distribution profile not yet checked')
        if require_distribution:
            profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(app / 'embedded.mobileprovision')]))
            if (entitlements.get('get-task-allow') is not False
                    or profile.get('Entitlements', {}).get('get-task-allow') is not False
                    or profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices')):
                errors.append('Expected App Store distribution signing, not development/ad-hoc/enterprise')
            else:
                signature = 'verified App Store distribution profile; Production CloudKit'
    spec = importlib.util.spec_from_file_location('localization_checks', ROOT / 'test/macos/apple-localization-checks.py')
    localization = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(localization)
    if localization.validate_resources(app) != localization.validate_resources(ROOT / 'macos/Sources/Localization'):
        errors.append('Packaged UI/permission translations differ from source')
    if errors:
        raise ValueError('\n'.join(errors))
    return {'app': str(app), 'bundle_id': info['CFBundleIdentifier'],
            'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
            'signature': signature, 'local_process_imports': forbidden,
            'privacy_and_localizations': 'passed', 'webdav_framework': 'embedded and linked', 'app_store_approval': 'not asserted',
            'encryption_declaration': 'must be completed in App Store Connect',
            'production_cloud_sync': 'requires separate live acceptance'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('path', type=Path)
    parser.add_argument('--allow-unsigned', action='store_true')
    parser.add_argument('--require-distribution', action='store_true')
    args = parser.parse_args()
    try:
        print(json.dumps(inspect_app(args.path, allow_unsigned=args.allow_unsigned,
                                    require_distribution=args.require_distribution), indent=2))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'FAIL: {error}\n')


if __name__ == '__main__':
    main()
