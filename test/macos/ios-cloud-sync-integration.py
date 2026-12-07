#!/usr/bin/env python3
"""Run real macOS and iOS sync implementations against an isolated encrypted-file CAS transport.
This verifies cross-platform interoperability, not live CloudKit account/capability access.
"""
import argparse
from contextlib import ExitStack
import ast
import json
import hashlib
import os
import plistlib
import re
import uuid
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--device', required=True, help='Simulator UDID or "booted", or a physical device identifier')
parser.add_argument('--live-cloud-app', type=Path, help='Opt in to a disposable live CloudKit zone using this signed Mac Debug app')
parser.add_argument('--physical', action='store_true', help='Explicitly install the isolated live test app on the selected physical iPhone')
parser.add_argument('--report', type=Path, default=Path('/tmp/ion-ios-cloud-interop.json'))
args = parser.parse_args()
if args.physical and not args.live_cloud_app:
    parser.error('--physical requires --live-cloud-app')
BUNDLE = 'io.mamahuhu.ion.ios.cloud-validation'

def run(cmd, **kwargs):
    kwargs.setdefault("timeout", 600)
    return subprocess.run([str(x) for x in cmd], check=True, text=True, **kwargs)

with tempfile.TemporaryDirectory(prefix='ion-cloud-interop-', dir='/tmp') as directory, ExitStack() as cleanup:
    root = Path(directory)
    inventory = ast.parse((ROOT / 'test/macos/sftp-unit-tests.py').read_text())
    names = next(ast.literal_eval(node) for node in ast.walk(inventory)
                 if isinstance(node, ast.List) and any(isinstance(item, ast.Constant) and item.value == 'SSHHostStore.swift' for item in node.elts))
    sources = [ROOT / 'macos/Sources/Features/SSH' / name for name in names]
    sources += [ROOT / 'macos/Sources/App/iOS' / (name + '.swift') for name in
                ['MobileHost', 'MobileSecrets', 'MobileHostStore', 'MobileVaultBridge', 'MobileSyncTarget', 'MobileCloudSync', 'MobileCloudValidation']]
    dav = ROOT / 'macos/build/WebDAV/IonDAV.xcframework'
    if not dav.exists():
        run(['bash', ROOT / 'macos/scripts/build-webdav.sh'])
    dav_frameworks = dav / 'macos-arm64_x86_64'
    sources.append(ROOT / 'macos/Sources/Helpers/L10n.swift')
    sources.append(ROOT / 'macos/Sources/Helpers/SSHCloudEnvironment.swift')
    snapshot = root / 'sources'; snapshot.mkdir()
    for source in sources:
        shutil.copy2(source, snapshot / source.name)
    sources = [snapshot / source.name for source in sources]
    probe_source = ROOT / 'test/macos/ios-cloud-sync-probe.swift'
    digest = hashlib.sha256(subprocess.check_output(['xcrun', 'swiftc', '--version']))
    for source in [*sources, probe_source]: digest.update(source.read_bytes())
    cache = Path('/private/tmp/ion-cloud-probe-cache'); cache.mkdir(exist_ok=True)
    cached = cache / digest.hexdigest()
    probe = root / 'probe'
    if cached.exists(): shutil.copy2(cached, probe)
    else:
        run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-DION_MOBILE_TESTS', '-DION_CLOUD_VALIDATION',
             '-F', dav_frameworks, '-framework', 'IonDAV',
             '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../Frameworks',
             '-Xlinker', '-rpath', '-Xlinker', dav_frameworks,
             *sources, probe_source, '-o', probe])
        shutil.copy2(probe, cached)
    fixture = root / 'fixture'; fixture.mkdir()
    live = args.live_cloud_app is not None
    if live:
        app = args.live_cloud_app.resolve()
        info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
        assert info['CFBundleIdentifier'] == 'io.mamahuhu.ion.debug'
        signed = subprocess.run(['codesign', '-dvv', str(app)], capture_output=True, text=True, check=True)
        authority = re.search(r'^Authority=(.+)$', signed.stderr, re.M)
        assert authority
        entitlements = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(app)], stderr=subprocess.DEVNULL)
        assert plistlib.loads(entitlements)['com.apple.developer.icloud-container-environment'] == 'Development'
        probe_app = root / 'IonMobileCloudProbe.app'
        executable = probe_app / 'Contents/MacOS/probe'; executable.parent.mkdir(parents=True)
        shutil.copy2(probe, executable)
        shutil.copytree(app / 'Contents/Frameworks/IonDAV.framework',
                        probe_app / 'Contents/Frameworks/IonDAV.framework', symlinks=True)
        (probe_app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': 'io.mamahuhu.ion.debug', 'CFBundleExecutable': 'probe',
            'CFBundlePackageType': 'APPL', 'CFBundleName': 'Ion Controlled Mobile Cloud Test'}))
        shutil.copy2(app / 'Contents/embedded.provisionprofile', probe_app / 'Contents/embedded.provisionprofile')
        policy = root / 'probe.entitlements'; policy.write_bytes(entitlements)
        run(['codesign', '--force', '--options', 'runtime', '--timestamp', '--sign', authority[1], '--entitlements', policy, probe_app])
        probe = executable
        (fixture / 'zone.txt').write_text('IonMobileInterop-' + str(uuid.uuid4()))
    prefix = 'live-' if live else ''
    if live: cleanup.callback(lambda: subprocess.run([str(probe), str(fixture), 'live-cleanup'], check=False))
    run([probe, fixture, prefix + 'seed'])
    build_log = args.report.with_suffix('.build.log')
    sdk = 'iphoneos' if args.physical else 'iphonesimulator'
    products = Path('/private/tmp/ion-ios-cloud-validation-device-products' if args.physical else '/private/tmp/ion-ios-cloud-validation-products')
    build = ['xcodebuild', '-project', ROOT / 'macos/Ghostty.xcodeproj', '-target', 'Ghostty-iOS',
             '-configuration', 'Debug', '-sdk', sdk, '-skipPackageUpdates',
             '-onlyUsePackageVersionsFromResolvedFile', 'ARCHS=arm64', 'ONLY_ACTIVE_ARCH=YES',
             'COMPILER_INDEX_STORE_ENABLE=NO', 'PRODUCT_BUNDLE_IDENTIFIER=' + BUNDLE,
             'OTHER_SWIFT_FLAGS=$(inherited) -DION_CLOUD_VALIDATION',
             'INFOPLIST_KEY_CFBundleDisplayName=Ion Sync Test', 'SYMROOT=' + str(products)]
    if args.physical: build += ['-allowProvisioningUpdates']
    else:
        build += ['CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-',
                  'CODE_SIGN_ENTITLEMENTS=' + str(ROOT / 'macos' / ('IonIOS.entitlements' if live else 'IonIOSLocal.entitlements'))]
    with build_log.open('w') as log:
        run(build + ['build'], stdout=log, stderr=subprocess.STDOUT)
    app = products / ('Debug-' + sdk) / 'Ion.app'
    installed = False
    results = []
    try:
        if args.physical:
            run(['codesign', '--verify', '--deep', '--strict', app])
            run(['xcrun', 'devicectl', 'device', 'install', 'app', '--device', args.device, app])
            installed = True
            transfer = ['--device', args.device, '--domain-type', 'appDataContainer', '--domain-identifier', BUNDLE]
            run(['xcrun', 'devicectl', 'device', 'copy', 'to', *transfer,
                 '--source', fixture / 'zone.txt', '--destination', 'Documents/zone.txt'])
            documents = root / 'device-results'; documents.mkdir()
        else:
            run(['xcrun', 'simctl', 'install', args.device, app]); installed = True
            container = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', args.device, BUNDLE, 'data'], text=True).strip())
            documents = container / 'Documents'; documents.mkdir(exist_ok=True)
            shutil.copy2(fixture / ('zone.txt' if live else 'remote.json'), documents / ('zone.txt' if live else 'remote.json'))
        for phase in [prefix + 'one', prefix + 'two']:
            if args.physical:
                run(['xcrun', 'devicectl', 'device', 'process', 'launch', '--device', args.device,
                     '--terminate-existing', '--environment-variables', json.dumps({'ION_CLOUD_PHASE': phase}), BUNDLE])
            else:
                env = dict(os.environ, SIMCTL_CHILD_ION_CLOUD_PHASE=phase)
                run(['xcrun', 'simctl', 'launch', '--terminate-running-process', args.device, BUNDLE], env=env)
            output = documents / ('cloud-' + phase + '-results.json')
            deadline = time.monotonic() + 180
            while time.monotonic() < deadline:
                if args.physical:
                    for name in ['cloud-error.txt', 'cloud-diagnostic.json', output.name]:
                        subprocess.run(['xcrun', 'devicectl', 'device', 'copy', 'from', *transfer,
                                        '--source', 'Documents/' + name, '--destination', str(documents / name),
                                        '--quiet', '--timeout', '10'], capture_output=True, timeout=15)
                if (documents / 'cloud-error.txt').exists():
                    if (documents / 'cloud-diagnostic.json').exists(): print((documents / 'cloud-diagnostic.json').read_text(), flush=True)
                    raise RuntimeError((documents / 'cloud-error.txt').read_text())
                if output.exists():
                    checks = json.loads(output.read_text()); results.extend(checks)
                    print(f'iOS phase {phase}: {len(checks)} checks passed', flush=True)
                    break
                time.sleep(2)
            else: raise RuntimeError('Timed out waiting for iOS validation')
            if not args.physical: run(['xcrun', 'simctl', 'terminate', args.device, BUNDLE])
            if phase == prefix + 'one':
                if not live: shutil.copy2(documents / 'remote.json', fixture / 'remote.json')
                run([probe, fixture, prefix + 'verify'])
                if not live: shutil.copy2(fixture / 'remote.json', documents / 'remote.json')
        report = {'transport': 'CloudKit-Development-disposable-zone' if live else 'isolated-file-CAS',
                  'live_cloudkit': 'passed' if live else 'not_verified', 'macos_controller': 'passed',
                  'ios_device': args.device, 'physical': args.physical, 'checks': results}
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
        print('Cross-platform interoperability passed:', len(results), 'mobile checks + macOS round trip')
    finally:
        if installed:
            if args.physical: subprocess.run(['xcrun', 'devicectl', 'device', 'uninstall', 'app', '--device', args.device, BUNDLE], check=False)
            else: subprocess.run(['xcrun', 'simctl', 'uninstall', args.device, BUNDLE], check=False)
