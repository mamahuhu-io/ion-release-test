#!/usr/bin/env python3
"""Collect already-built candidates; never invent or request a production key."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
output = args.output.expanduser().resolve()
candidate = json.loads((ROOT / 'android/app/build/outputs/apk/qa/output-metadata.json').read_text())['elements'][0]
release = json.loads((ROOT / 'android/app/build/outputs/apk/release/output-metadata.json').read_text())['elements'][0]
version_name = candidate['versionName'].removesuffix('-qa')
version_code = candidate['versionCode']
if release['versionCode'] != version_code or release['versionName'] != version_name:
    raise SystemExit('Stale release output: rebuild assembleRelease and bundleRelease for this candidate.')
prefix = f'Ion-Android-{version_name}-{version_code}'
release_file = release['outputFile']
unsigned = release_file.endswith('-unsigned.apk')
release_label = 'unsigned' if unsigned else 'release'
files = {
    'android/app/build/outputs/apk/qa/app-qa.apk': prefix + '-candidate.apk',
    'android/app/build/outputs/apk/release/' + release_file: prefix + '-' + release_label + '.apk',
    'android/app/build/outputs/bundle/release/app-release.aab': prefix + '-' + release_label + '.aab',
    'android/app/build/outputs/mapping/release/mapping.txt': 'release-mapping.txt',
    'android/app/build/outputs/mapping/qa/mapping.txt': 'candidate-mapping.txt',
}
for source, name in files.items():
    path = ROOT / source
    if not path.is_file():
        raise SystemExit(f'Build output missing: {source}')
output.mkdir(parents=True, exist_ok=False)
for source, name in files.items():
    shutil.copy2(ROOT / source, output / name)
shutil.copy2(ROOT / 'android/README.md', output / 'README.md')
shutil.copy2(ROOT / 'docs/android-candidate-validation.md', output / 'VALIDATION.md')
metadata = {
    'versionName': version_name,
    'versionCode': version_code,
    'createdUTC': datetime.datetime.now(datetime.timezone.utc).isoformat(),
    'sourceCommit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
    'branch': subprocess.check_output(['git', 'branch', '--show-current'], cwd=ROOT, text=True).strip(),
    'uncommittedChangesIncluded': bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=ROOT, text=True).strip()),
    'candidateSigning': 'Android development certificate; io.mamahuhu.ion.android.qa',
    'productionSigning': 'unsigned' if unsigned else 'dedicated release certificate; verify SIGNATURE.txt with apksigner',
    'abis': ['arm64-v8a', 'x86_64'],
    'minSdk': 28, 'targetSdk': 36,
    'toolchain': {'zig': '0.17.1', 'gradle': '8.13', 'agp': '8.12.1', 'ndk': '28.2.13676358', 'jdk': '17'},
}
(output / 'BUILD.json').write_text(json.dumps(metadata, indent=2) + '\n')
checksums = []
for path in sorted(output.iterdir()):
    if path.is_file(): checksums.append(hashlib.sha256(path.read_bytes()).hexdigest() + '  ' + path.name)
(output / 'SHA256SUMS').write_text('\n'.join(checksums) + '\n')
print(output)
