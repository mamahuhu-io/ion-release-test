#!/usr/bin/env python3
"""Create and verify a local iOS Release archive. Never exports, installs or uploads."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True)
    parser.add_argument('--build-number', required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--derived-data', type=Path, default=Path('/tmp/ion-ios-appstore-derived'))
    parser.add_argument('--unsigned', action='store_true', help='Local compile audit only; cannot distribute this archive')
    parser.add_argument('--allow-provisioning-updates', action='store_true', help='Allow Xcode account/profile network changes')
    args = parser.parse_args()
    for value in (args.version, args.build_number):
        if not re.fullmatch(r'\d+(?:\.\d+){0,2}', value):
            parser.error('Version and build must contain one to three numeric components')
    output = args.output.expanduser().resolve()
    if output.suffix != '.xcarchive' or output.exists():
        parser.error('--output must be a new .xcarchive path')
    if args.unsigned and args.allow_provisioning_updates:
        parser.error('Unsigned local audit does not need provisioning updates')
    output.parent.mkdir(parents=True, exist_ok=True)
    command = ['xcodebuild', '-project', str(ROOT / 'macos/Ghostty.xcodeproj'),
               '-scheme', 'Ion-iOS-AppStore', '-configuration', 'Release',
               '-destination', 'generic/platform=iOS', '-archivePath', str(output),
               '-derivedDataPath', str(args.derived_data.expanduser().resolve()),
               '-skipPackageUpdates', '-onlyUsePackageVersionsFromResolvedFile',
               'ONLY_ACTIVE_ARCH=NO', 'COMPILER_INDEX_STORE_ENABLE=NO',
               'MARKETING_VERSION=' + args.version, 'CURRENT_PROJECT_VERSION=' + args.build_number]
    if args.unsigned:
        command += ['CODE_SIGNING_ALLOWED=NO', 'CODE_SIGNING_REQUIRED=NO']
    if args.allow_provisioning_updates:
        command += ['-allowProvisioningUpdates']
    subprocess.run(['bash', str(ROOT / 'macos/scripts/build-webdav.sh')], cwd=ROOT, check=True)
    subprocess.run(command + ['archive'], cwd=ROOT, check=True)
    verify = [sys.executable, str(ROOT / 'dist/ios/verify_app.py'), str(output)]
    if args.unsigned:
        verify.append('--allow-unsigned')
    subprocess.run(verify, cwd=ROOT, check=True)
    print('Local archive created. Export, App Store validation and live Production acceptance are separate steps.')


if __name__ == '__main__':
    main()
