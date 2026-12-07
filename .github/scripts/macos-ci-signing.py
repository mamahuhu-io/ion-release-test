#!/usr/bin/env python3
"""Prepare/clean a disposable macOS CI signing environment. Never logs credential arguments."""
from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shlex
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'dist/macos'))
from verify_release import profile_errors, preflight_signing, preflight_profile

REQUIRED = ('APPLE_CERTIFICATE', 'APPLE_CERTIFICATE_PASSWORD', 'APPLE_SIGNING_IDENTITY',
            'APPLE_ID', 'APPLE_PASSWORD', 'APPLE_TEAM_ID', 'ION_PROVISIONING_PROFILE_BASE64')


def run(command, description):
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=180)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f'{description} exceeded its deadline') from None
    if result.returncode:
        # CalledProcessError includes argv (and passwords); never propagate it.
        raise RuntimeError(f'{description} failed (exit {result.returncode})')
    return result.stdout


def write_private(path, data):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'wb') as output:
        output.write(data)
    path.chmod(0o600)


def decode(value):
    try:
        data = base64.b64decode(''.join(value.split()), validate=True)
    except (ValueError, TypeError):
        raise ValueError('Signing material must use valid Base64 encoding') from None
    if not data or len(data) > 10 * 1024 * 1024:
        raise ValueError('Signing material is empty or too large')
    return data


def environment(values):
    for name, value in values.items():
        if '\n' in value or '\r' in value:
            raise ValueError(f'Invalid line break in {name}')
    with open(os.environ['GITHUB_ENV'], 'a', encoding='utf-8') as output:
        for name, value in values.items():
            output.write(f'{name}={value}\n')


def setup(state_path):
    missing = [name for name in REQUIRED if not os.environ.get(name)]
    if missing:
        raise ValueError('Missing required signing configuration: ' + ', '.join(missing))
    team = os.environ['APPLE_TEAM_ID']
    identity = os.environ['APPLE_SIGNING_IDENTITY']
    if not re.fullmatch('[A-Z0-9]{10}', team) or '\n' in identity or '\r' in identity:
        raise ValueError('Invalid signing identity/team')
    if not identity.startswith('Developer ID Application:') or not identity.endswith(f'({team})'):
        raise ValueError('APPLE_SIGNING_IDENTITY must be the full Developer ID Application identity for APPLE_TEAM_ID')
    if state_path.exists():
        raise ValueError('Signing setup already has state; clean it up before retrying')
    folder = state_path.parent / 'ion-signing'
    folder.mkdir(mode=0o700)
    state = dict(folder=str(folder), keychain=str(folder/'signing.keychain-db'),
                 certificate=str(folder/'certificate.p12'), profile_source=str(folder/'profile.provisionprofile'),
                 search_list=shlex.split(run(['security', 'list-keychains', '-d', 'user'], 'Read Keychain search list')))
    write_private(state_path, json.dumps(state).encode())
    try:
        write_private(Path(state['certificate']), decode(os.environ['APPLE_CERTIFICATE']))
        write_private(Path(state['profile_source']), decode(os.environ['ION_PROVISIONING_PROFILE_BASE64']))
        profile = plistlib.loads(run(['security', 'cms', '-D', '-i', state['profile_source']], 'Decode Ion provisioning profile').encode())
        errors = profile_errors(profile, 'io.mamahuhu.ion', team, None)
        if errors:
            raise ValueError('Invalid Ion Developer ID profile: ' + '; '.join(errors))
        profile_uuid = profile.get('UUID', '')
        try:
            if str(uuid.UUID(profile_uuid)).lower() != profile_uuid.lower():
                raise ValueError('noncanonical UUID')
        except (ValueError, TypeError, AttributeError):
            raise ValueError('Provisioning profile UUID is invalid') from None
        installed = Path.home()/'Library/Developer/Xcode/UserData/Provisioning Profiles'/(profile_uuid+'.provisionprofile')
        installed.parent.mkdir(parents=True, exist_ok=True)
        if installed.is_symlink():
            raise ValueError('Refusing to replace a linked provisioning profile')
        state['installed_profile'] = str(installed)
        if installed.exists():
            backup = folder/'previous-profile.provisionprofile'
            write_private(backup, installed.read_bytes()); state['profile_backup'] = str(backup)
        write_private(state_path, json.dumps(state).encode())
        write_private(installed, Path(state['profile_source']).read_bytes())
        password = secrets.token_hex(24)
        print('::add-mask::' + password, flush=True)
        keychain = state['keychain']
        run(['security', 'create-keychain', '-p', password, keychain], 'Create temporary Keychain')
        run(['security', 'set-keychain-settings', '-lut', '21600', keychain], 'Set Keychain lifetime')
        run(['security', 'unlock-keychain', '-p', password, keychain], 'Unlock temporary Keychain')
        run(['security', 'import', state['certificate'], '-P', os.environ['APPLE_CERTIFICATE_PASSWORD'],
             '-t', 'cert', '-f', 'pkcs12', '-k', keychain, '-T', '/usr/bin/codesign', '-T', '/usr/bin/security'], 'Import signing certificate')
        run(['security', 'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s', '-k', password, keychain], 'Authorize signing tools')
        run(['security', 'list-keychains', '-d', 'user', '-s', keychain, *state['search_list']], 'Set temporary Keychain search list')
        identities = run(['security', 'find-identity', '-v', '-p', 'codesigning', keychain], 'Inspect imported signing identity')
        selected = '\n'.join(line for line in identities.splitlines() if f'"{identity}"' in line)
        errors = profile_errors(profile, 'io.mamahuhu.ion', team, selected)
        if errors:
            # Certificate fingerprints are public identifiers, never private key material.
            import hashlib
            imported = re.findall(r'\b[0-9A-Fa-f]{40}\b', identities)
            expected = [hashlib.sha1(cert).hexdigest().upper() for cert in profile.get('DeveloperCertificates', [])]
            print('Valid imported certificate fingerprints: ' + (', '.join(imported) or 'none'))
            print('Profile certificate fingerprints: ' + ', '.join(expected))
            print('Configured identity name matched: ' + str(bool(selected)))
            raise ValueError('Imported signing identity does not match Ion profile: ' + '; '.join(errors))
        preflight_signing(team)
        preflight_profile(profile_uuid, 'io.mamahuhu.ion', team)
        profile_name = 'ion-ci-notary'
        run(['xcrun', 'notarytool', 'store-credentials', profile_name,
             '--apple-id', os.environ['APPLE_ID'], '--password', os.environ['APPLE_PASSWORD'],
             '--team-id', team, '--keychain', keychain], 'Validate and store notarization credentials')
        environment(dict(ION_APPLE_TEAM_ID=team, ION_SIGNING_IDENTITY=identity,
                         ION_PROVISIONING_PROFILE=profile_uuid, ION_SIGNING_KEYCHAIN=keychain,
                         ION_NOTARY_KEYCHAIN=keychain, ION_KEYCHAIN_PROFILE=profile_name))
        print('Ion CI signing environment is ready')
    except BaseException:
        try:
            cleanup(state_path)
        except Exception:
            print('Signing cleanup needs retry in the always() step', file=sys.stderr)
        raise


def cleanup(state_path):
    if not state_path.exists():
        return
    state = json.loads(state_path.read_text())
    errors = []
    def attempt(action):
        try: action()
        except Exception as error: errors.append(type(error).__name__)
    attempt(lambda: run(['security', 'list-keychains', '-d', 'user', '-s', *state['search_list']], 'Restore Keychain search list'))
    if Path(state['keychain']).exists():
        attempt(lambda: run(['security', 'delete-keychain', state['keychain']], 'Delete temporary Keychain'))
    if state.get('installed_profile'):
        profile = Path(state['installed_profile'])
        if state.get('profile_backup'):
            attempt(lambda: write_private(profile, Path(state['profile_backup']).read_bytes()))
        else:
            attempt(lambda: profile.unlink(missing_ok=True))
    for name in ('certificate', 'profile_source'):
        attempt(lambda name=name: Path(state[name]).unlink(missing_ok=True))
    if not errors:
        import shutil
        shutil.rmtree(state['folder'])
        state_path.unlink()
    else:
        raise RuntimeError('Temporary signing cleanup incomplete; retry cleanup (credentials are not printed)')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['setup', 'cleanup'])
    parser.add_argument('--state', type=Path, required=True)
    args = parser.parse_args()
    try:
        (setup if args.action == 'setup' else cleanup)(args.state)
    except Exception as error:
        print('CI signing error: ' + str(error), file=sys.stderr)
        raise SystemExit(1)
