#!/usr/bin/env python3
"""Build Android VT and shared product/DAV objects from their owning sources."""
import argparse
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
NDK_VERSION = '28.2.13676358'
ZIG_VERSION = '0.17.1'

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--abi', action='append', choices=['arm64-v8a', 'x86_64'])
    args = parser.parse_args()
    zig = os.environ.get('ZIG', 'zig')
    version = subprocess.check_output([zig, 'version'], text=True).strip()
    if version != ZIG_VERSION:
        sys.exit(f'Expected Zig {ZIG_VERSION}; found {version}')
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    if not sdk:
        sdk = str(Path.home() / ('Library/Android/sdk' if sys.platform == 'darwin' else 'Android/Sdk'))
    ndk = Path(sdk) / 'ndk' / NDK_VERSION
    if not (ndk / 'source.properties').exists():
        sys.exit(f'Install Android NDK {NDK_VERSION} under {sdk}')
    env = dict(os.environ, ANDROID_HOME=sdk, ANDROID_NDK_HOME=str(ndk))
    def run(command):
        subprocess.run(command, cwd=ROOT, env=env, check=True)
    run([sys.executable, str(ROOT / 'ion-core/scripts/build-webdav.py'), '--prepare-only', '--output', str(ROOT / '.build/android/unused')])
    for abi in args.abi or ['arm64-v8a', 'x86_64']:
        target = {'arm64-v8a': 'aarch64', 'x86_64': 'x86_64'}[abi] + '-linux-android.28'
        output = ROOT / '.build/android' / abi
        run([zig, 'build', '-Demit-lib-vt=true', '-Demit-xcframework=false', '-Dtarget=' + target, '-Doptimize=ReleaseFast', '--prefix', str(output)])
        for name, source in [('ion-product', 'ion-core/src/policy.zig'), ('ion-dav', 'ion-core/src/webdav/runtime.zig')]:
            run([zig, 'build-obj', str(ROOT / source), '-target', target, '-lc', '-O', 'ReleaseSafe', '-fPIC', '-fno-compiler-rt', '-femit-bin=' + str(output / (name + '.o'))])

if __name__ == '__main__':
    main()
