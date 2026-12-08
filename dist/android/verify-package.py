#!/usr/bin/env python3
"""Check candidate payload isolation and 16 KiB ELF/APK alignment, without executing it."""
import argparse
import json
from pathlib import Path
import struct
import zipfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('apk', type=Path)
args = parser.parse_args()
report = {'apk': str(args.apk.resolve()), 'libraries': []}
with args.apk.open('rb') as raw, zipfile.ZipFile(args.apk) as apk:
    names = apk.namelist()
    assert not any(n.startswith('assets/') and any(marker in n for marker in ['ssh-test-', 'tls-cert', 'ssh-vault-v1-vector']) for n in names), 'Test assets in production package'
    for name in names:
        if name.endswith('.dex'):
            data = apk.read(name)
            assert all(marker not in data for marker in [b'android-test-only', b'synthetic-password', b'10.0.2.2']), f'Test fixture marker in {name}'
        if not (name.startswith('lib/') and name.endswith('.so')):
            continue
        data = apk.read(name)
        assert data[:6] == b'\x7fELF\x02\x01', f'Expected 64-bit little-endian ELF: {name}'
        abi = name.split('/')[1]
        assert struct.unpack_from('<H', data, 18)[0] == {'arm64-v8a': 183, 'x86_64': 62}[abi], f'ELF machine/ABI mismatch: {name}'
        phoff = struct.unpack_from('<Q', data, 32)[0]
        entsize, count = struct.unpack_from('<HH', data, 54)
        alignments = [struct.unpack_from('<Q', data, phoff + i * entsize + 48)[0]
                      for i in range(count) if struct.unpack_from('<I', data, phoff + i * entsize)[0] == 1]
        assert alignments and min(alignments) >= 16384, f'ELF load alignment too small: {name}: {alignments}'
        entry = apk.getinfo(name)
        raw.seek(entry.header_offset + 26)
        filename, extra = struct.unpack('<HH', raw.read(4))
        offset = entry.header_offset + 30 + filename + extra
        assert entry.compress_type == zipfile.ZIP_STORED and offset % 16384 == 0, f'Native APK ZIP alignment: {name}'
        report['libraries'].append({'name': name, 'loadAlignments': alignments, 'zipOffset': offset})
    assert {n.split('/')[1] for n in names if n.startswith('lib/') and n.endswith('.so')} == {'arm64-v8a', 'x86_64'}
    assert all(f'lib/{abi}/libion-terminal.so' in names for abi in ['arm64-v8a', 'x86_64']), 'Native Ion terminal library missing'
    assert any(n.endswith('fonts/JetBrainsMonoNerdFont-Regular.ttf') for n in names)
    assert any(n.endswith('DEPENDENCIES.txt') for n in names)
print(json.dumps(report, indent=2))
