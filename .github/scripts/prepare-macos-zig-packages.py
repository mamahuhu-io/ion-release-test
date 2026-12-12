#!/usr/bin/env python3
"""Seed macOS-only Zig packages through retrying downloads and pinned hash checks."""
import argparse
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def prepare(zig, manifest, name):
    source = (ROOT / manifest).read_text()
    block = re.search(r'\.' + re.escape(name) + r'\s*=\s*\.\{(.*?)\n\s*\}', source, re.S)
    if not block:
        raise ValueError(f'Missing pinned package: {manifest}: {name}')
    url = re.search(r'\.url\s*=\s*"([^"]+)"', block[1])[1]
    expected = re.search(r'\.hash\s*=\s*"([^"]+)"', block[1])[1]
    if not url.startswith('https://deps.files.ghostty.org/') or not url.endswith('.tar.gz'):
        raise ValueError('Expected the existing upstream tar.gz dependency URL')
    destination = ROOT / 'zig-pkg' / expected
    if destination.is_dir():
        return
    with tempfile.TemporaryDirectory(prefix='ion-zig-package-') as temporary:
        archive = Path(temporary) / 'package.tar.gz'
        subprocess.run(['curl', '--fail', '--location', '--retry', '3', '--retry-all-errors',
                        '--connect-timeout', '30', '--max-time', '300', '--output', str(archive), url], check=True)
        actual = subprocess.check_output([zig, 'fetch', '--pkg-dir', str(ROOT / 'zig-pkg'), str(archive)], text=True).strip()
        if actual != expected:
            raise ValueError(f'Pinned package hash mismatch: {name}')
        # Zig removes a common enclosing source directory; font archives can be flat.
        with tarfile.open(archive) as package:
            members = package.getmembers()
            roots = {Path(member.name).parts[0] for member in members if Path(member.name).parts}
            strip = int(len(roots) == 1 and any(len(Path(member.name).parts) > 1 for member in members))
            if any(Path(member.name).is_absolute() or '..' in Path(member.name).parts for member in members):
                raise ValueError('Unsafe source archive path')
        staged = Path(temporary) / 'unpacked'
        staged.mkdir()
        subprocess.run(['tar', '-xzf', str(archive), f'--strip-components={strip}', '-C', str(staged)], check=True)
        destination.parent.mkdir(exist_ok=True)
        staged.rename(destination)
        print(f'Verified and prepared pinned macOS package: {name}', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('zig')
    args = parser.parse_args()
    for name in ('libxev', 'vaxis', 'jetbrains_mono', 'nerd_fonts_symbols_only'):
        prepare(args.zig, 'build.zig.zon', name)
    prepare(args.zig, 'pkg/spirv-cross/build.zig.zon', 'spirv_cross')
