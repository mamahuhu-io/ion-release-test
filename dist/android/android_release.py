#!/usr/bin/env python3
"""Package and independently validate an installable, production-signed universal APK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
APP_ID = 'io.mamahuhu.ion.android'
ABIS = ['arm64-v8a', 'x86_64']


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def identity(version, build, repository, certificate):
    if not re.fullmatch(r'(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)', version):
        raise ValueError('Expected canonical X.Y.Z Android version')
    if not re.fullmatch(r'[1-9][0-9]*', str(build)) or not 0 < int(build) <= 2100000000:
        raise ValueError('Invalid Android version code')
    if not re.fullmatch(r'[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+', repository) or repository.split('/')[-1] in ('.', '..'):
        raise ValueError('Invalid release repository')
    if not re.fullmatch(r'[0-9a-fA-F]{64}', certificate):
        raise ValueError('Expected the existing Android signing certificate SHA-256 (64 hex digits)')


def run_tool(name, *arguments):
    sdk = os.environ.get('ANDROID_HOME') or os.environ.get('ANDROID_SDK_ROOT')
    if not sdk:
        raise ValueError('ANDROID_HOME is required for APK verification')
    tool = Path(sdk) / 'build-tools/35.0.0' / name
    return subprocess.run([str(tool), *map(str, arguments)], check=True, capture_output=True, text=True).stdout


def inspect(apk, version, build, certificate):
    # APK signature verification authenticates the actual package, not just a JSON claim.
    signing = run_tool('apksigner', 'verify', '--verbose', '--print-certs', apk)
    fingerprints = re.findall(r'^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$', signing, re.M)
    if [value.lower() for value in fingerprints] != [certificate.lower()] or 'Verified using v2 scheme (APK Signature Scheme v2): true' not in signing:
        raise ValueError('APK signer or APK v2 signature mismatch; retain the existing production certificate')
    badging = run_tool('aapt', 'dump', 'badging', apk)
    match = re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.M)
    if not match or match.groups() != (APP_ID, str(build), version):
        raise ValueError('APK package/version mismatch (debug and QA builds cannot be released)')
    if "sdkVersion:'28'" not in badging or "targetSdkVersion:'36'" not in badging:
        raise ValueError('Unexpected APK SDK requirements')
    manifest = run_tool('aapt', 'dump', 'xmltree', apk, 'AndroidManifest.xml')
    if 'application-debuggable' in badging or re.search(r'android:(?:debuggable|testOnly)\b[^\r\n]*=(?:\(type 0x12\))?(?:0xffffffff|0x0*1|true|-1)\b', manifest):
        raise ValueError('Debuggable/test-only APK cannot be released')
    run_tool('zipalign', '-c', '-P', '16', '4', apk)
    # Reuse the owning Android payload/isolation and ELF/ZIP alignment checks.
    subprocess.run([sys.executable, str(ROOT / 'dist/android/verify-package.py'), str(apk)],
                   check=True, capture_output=True, text=True)


def metadata(apk, version, build, repository, certificate):
    return dict(repository=repository, version=version, versionCode=int(build), applicationId=APP_ID,
                url=f'https://github.com/{repository}/releases/download/v{version}/{apk.name}',
                certificateSha256=certificate.lower(), abis=ABIS, minSdk=28, targetSdk=36,
                size=apk.stat().st_size, sha256=digest(apk))


def package(apk, output, version, build, repository, certificate):
    identity(version, build, repository, certificate)
    inspect(apk, version, build, certificate.lower())
    output.mkdir(parents=True, exist_ok=False)
    destination = output / f'Ion-v{version}-android-universal.apk'
    try:
        shutil.copy2(apk, destination)
        # Verify copied bytes too, before publishing the manifest/checksums.
        if digest(destination) != digest(apk):
            raise ValueError('APK changed during packaging')
        inspect(destination, version, build, certificate.lower())
        (output / 'android.json').write_text(json.dumps(metadata(destination, version, build, repository, certificate), indent=2)+'\n', encoding='utf-8')
        (output / 'SHA256SUMS').write_text(''.join(digest(path)+'  '+path.name+'\n' for path in sorted(output.iterdir())), encoding='utf-8')
    except Exception:
        shutil.rmtree(output)
        raise
    return destination


def validate(directory, repository, version, build, certificate):
    identity(version, build, repository, certificate)
    name = f'Ion-v{version}-android-universal.apk'
    apk = directory / name
    expected = metadata(apk, version, build, repository, certificate)
    actual = json.loads((directory / 'android.json').read_bytes())
    if actual != expected:
        raise ValueError('Android release metadata, certificate, version or checksum mismatch')
    inspect(apk, version, build, certificate.lower())
    return {name, 'android.json'}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=['package', 'verify'])
    parser.add_argument('--apk', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    for name in ('version', 'build', 'repository', 'certificate'):
        parser.add_argument('--'+name, required=True)
    args = parser.parse_args()
    if args.command == 'package':
        if args.apk is None:
            parser.error('--apk is required for packaging')
        print(package(args.apk, args.output, args.version, args.build, args.repository, args.certificate))
    else:
        validate(args.output, args.repository, args.version, args.build, args.certificate)
        print('PASS Android signature, identity, payload and alignment')
