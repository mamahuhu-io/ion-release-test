#!/usr/bin/env python3
"""Repeat local vault checks and keep machine-readable evidence; never claim manual authentication."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--app', required=True, type=Path, help='Certificate-signed Ion.app to inspect')
parser.add_argument('--fixture-python', type=Path, help='Python with Paramiko for the local SSH fixture')
parser.add_argument('--output', required=True, type=Path, help='JSON report; step logs stay beside it')
args = parser.parse_args()
application = args.app.resolve()
output = args.output.resolve()
output.parent.mkdir(parents=True, exist_ok=True)
report = {'schema': 1, 'started': datetime.datetime.now(datetime.timezone.utc).isoformat(),
          'application': str(application), 'steps': [], 'automated_status': 'running',
          'manual_acceptance': {'status': 'pending', 'note': 'Touch ID, Mac password, physical sleep and shipped-app flows require separately recorded human checks.'}}


def save():
    temporary = output.with_suffix(output.suffix + '.tmp')
    temporary.write_text(json.dumps(report, indent=2, ensure_ascii=False) + '\n')
    os.replace(temporary, output)


def step(name, command, timeout=600, required=True):
    log = output.parent / (output.stem + '-' + name + '.log')
    print('Running ' + name, flush=True)
    started = time.monotonic()
    try:
        environment = dict(os.environ)
        if name == 'modules':
            environment.pop('ION_TEST_FILTER', None)
            environment.pop('ION_VAULT_TEST_KEYCHAIN', None)
        with log.open('w') as stream:
            result = subprocess.run(command, cwd=ROOT, env=environment, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        status, code = ('passed' if result.returncode == 0 else 'failed'), result.returncode
    except subprocess.TimeoutExpired:
        status, code = 'timed-out', None
    value = {'name': name, 'status': status, 'required': required, 'returncode': code,
             'seconds': round(time.monotonic() - started, 2), 'log': str(log),
             'log_sha256': hashlib.sha256(log.read_bytes()).hexdigest()}
    text = log.read_text(errors='replace')
    if name == 'modules':
        counts = re.findall(r'Test run with (\d+) tests in (\d+) suites? passed', text)
        if counts:
            value['tests'] = sum(int(count) for count, _ in counts)
            value['suites'] = sum(int(suites) for _, suites in counts)
    if name == 'shells': value['scenarios'] = len(re.findall(r'^\S+ \S+ OK$', text, re.M))
    report['steps'].append(value); save()
    return status == 'passed'


save()
try:
    report['source_revision'] = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    report['working_tree_dirty'] = bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT))
    report['platform'] = subprocess.check_output(['sw_vers'], text=True).strip()
    report['xcode'] = subprocess.check_output(['xcodebuild', '-version'], text=True).strip()
    info = plistlib.loads((application / 'Contents/Info.plist').read_bytes())
    executable = application / 'Contents/MacOS' / info['CFBundleExecutable']
    report['executable_sha256'] = hashlib.sha256(executable.read_bytes()).hexdigest()
    signature = subprocess.run(['codesign', '-dvv', '--entitlements', ':-', str(application)], capture_output=True, check=True)
    policy = plistlib.loads(signature.stdout)
    identifier = policy['com.apple.application-identifier']
    assert identifier in policy['keychain-access-groups'], 'App has no matching Keychain access group'
    assert identifier.endswith('.' + info['CFBundleIdentifier']), 'Signing app identifier does not match bundle'
    authority = re.search(r'^Authority=(.+)$', signature.stderr.decode(), re.M)
    assert authority, 'Ad-hoc signature cannot establish the real Keychain acceptance case'
    report['signing'] = {'authority': authority[1], 'app_identifier': identifier,
                         'access_groups': policy['keychain-access-groups']}
    if not step('signature', ['codesign', '--verify', '--deep', '--strict', str(application)]):
        raise AssertionError('Application signature verification failed; remaining checks were not launched')
    step('modules', [sys.executable, str(ROOT / 'test/macos/sftp-unit-tests.py')])
    step('shells', [sys.executable, str(ROOT / 'test/macos/ssh-vault-cli-wait.py')], timeout=120)
    step('protected-keychain', [sys.executable, str(ROOT / 'test/macos/ssh-vault-local-auth-keychain.py'), str(application)])
    if args.fixture_python:
        step('ssh-authentication', [str(args.fixture_python), str(ROOT / 'test/macos/ssh-vault-auth-integration.py'), str(executable)])
    else:
        report['steps'].append({'name': 'ssh-authentication', 'status': 'not-run', 'required': True,
                                'note': 'Supply --fixture-python with Paramiko installed; no dependencies are installed automatically.'})
except (OSError, ValueError, KeyError, AssertionError, subprocess.SubprocessError) as error:
    report['error'] = str(error)
report['finished'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
report['automated_status'] = 'passed' if not report.get('error') and all(s['status'] == 'passed' for s in report['steps'] if s['required']) else 'incomplete-or-failed'
report['release_acceptance'] = 'pending-human-and-distribution-checks'
save()
print(str(output), flush=True)
sys.exit(0 if report['automated_status'] == 'passed' else 1)
