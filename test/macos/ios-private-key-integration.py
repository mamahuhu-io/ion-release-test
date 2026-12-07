#!/usr/bin/env python3
"""Run production key import/Keychain/SSH code in an isolated iOS Simulator app.

Requires AsyncSSH in --fixture-python. No system sshd or real credentials used.
Normal Ion's data and Keychain access group are never modified.
"""
import argparse
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import shutil

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = 'io.mamahuhu.ion.ios.validation'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--fixture-python', required=True)
    parser.add_argument('--report', required=True, type=Path)
    parser.add_argument('--products', default='/private/tmp/ion-ios-key-validation-products')
    args = parser.parse_args()
    subprocess.run([args.fixture_python, '-c', 'import asyncssh'], check=True)
    def run(command, **kwargs):
        return subprocess.run(command, check=True, text=True, capture_output=True, **kwargs).stdout.strip()
    with tempfile.TemporaryDirectory(prefix='ion-ios-key-validation-', dir='/private/tmp') as directory:
        fixture = Path(directory)
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
        with (fixture / 'server.log').open('w') as server_log:
            server = subprocess.Popen([args.fixture_python, str(ROOT/'test/macos/ios-ssh-fixture.py'), str(fixture), str(port)],
                                      stdout=server_log, stderr=server_log)
            installed = False
            try:
                for _ in range(100):
                    if (fixture/'state.json').exists(): break
                    if server.poll() is not None: raise RuntimeError('SSH fixture startup failed')
                    time.sleep(.1)
                else: raise TimeoutError('SSH fixture startup timed out')
                build = ['xcodebuild', '-project', 'macos/Ghostty.xcodeproj', '-target', 'Ghostty-iOS',
                         '-configuration', 'Debug', '-sdk', 'iphonesimulator', '-skipPackageUpdates',
                         '-onlyUsePackageVersionsFromResolvedFile', 'ARCHS=arm64', 'ONLY_ACTIVE_ARCH=YES',
                         'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-', 'COMPILER_INDEX_STORE_ENABLE=NO',
                         'PRODUCT_BUNDLE_IDENTIFIER='+BUNDLE, 'OTHER_SWIFT_FLAGS=$(inherited) -DION_MOBILE_VALIDATION',
                         'SYMROOT='+args.products, 'build']
                print('Building isolated iOS key validation app...', flush=True)
                args.report.parent.mkdir(parents=True, exist_ok=True)
                log = args.report.with_suffix('.build.log')
                with log.open('w') as output:
                    subprocess.run(build, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT, check=True)
                run(['xcrun','simctl','install',args.device,str(Path(args.products)/'Debug-iphonesimulator/Ion.app')])
                installed = True
                # Installation may move the data container; always query the current path.
                container = Path(run(['xcrun','simctl','get_app_container',args.device,BUNDLE,'data']))
                destination = container/'Documents/Fixture'
                destination.mkdir(parents=True, exist_ok=True)
                for name in ['host.pub','client','client-encrypted','rsa','rsa-encrypted']:
                    shutil.copyfile(fixture/name, destination/name)
                (destination/'malformed').write_text('-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n-----END OPENSSH PRIVATE KEY-----\n')
                (destination/'oversized').write_bytes(b'A'*(128*1024+1))
                result_file = container/'Documents/private-key-results.json'
                result_file.unlink(missing_ok=True)
                run(['xcrun', 'simctl', 'launch',
                     '--stderr=' + str(args.report.with_suffix('.console.log').resolve()),
                     args.device, BUNDLE],
                    env=dict(os.environ, SIMCTL_CHILD_ION_VALIDATION_PORT=str(port)))
                print('Running file import, Keychain, authentication and terminal scenarios...', flush=True)
                deadline = time.monotonic()+150
                delivered = 0
                while time.monotonic() < deadline:
                    if result_file.exists():
                        report = json.loads(result_file.read_text())
                        for entry in report['entries'][delivered:]:
                            print(('PASS ' if entry['passed'] else 'FAIL ')+entry['name'], flush=True)
                        delivered = len(report['entries'])
                        if report['complete']:
                            report['fixture_statistics'] = json.loads((fixture/'state.json').read_text())
                            report['isolation'] = {'bundle':BUNDLE, 'host':'127.0.0.1', 'port':port}
                            args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2)+'\n')
                            assert len(report['entries']) == 21 and all(x['passed'] for x in report['entries']), 'iOS SSH or appearance scenario failed'
                            stats = report['fixture_statistics']
                            assert stats['authenticated'] == stats['sessions'] == stats['connections'] == 4, stats
                            assert stats['password_attempts'] == 0, stats
                            print('PASS: 21 iOS scenarios; 4 key authentications, no password attempts.', flush=True)
                            return
                    time.sleep(.25)
                raise TimeoutError('iOS validation timed out; inspect ' + str(args.report.with_suffix('.console.log')))
            finally:
                if installed:
                    subprocess.run(['xcrun','simctl','uninstall',args.device,BUNDLE], capture_output=True)
                server.terminate()
                try: server.wait(timeout=5)
                except subprocess.TimeoutExpired: server.kill(); server.wait()


if __name__ == '__main__': main()
