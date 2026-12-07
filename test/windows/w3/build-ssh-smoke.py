#!/usr/bin/env python3
"""Cross-build offline native dependency probes; run outputs on Windows."""
import pathlib, subprocess
root = pathlib.Path(__file__).resolve().parents[3]
for arch, target in [('arm64', 'aarch64-windows-gnu'), ('x64', 'x86_64-windows-gnu')]:
    generated = root / 'windows/artifacts/w3-deps' / arch
    prefix = generated / 'install'
    subprocess.run(['zig', 'cc', '-target', target, '-O2', '-DLIBSSH2_STATIC', '-I', str(prefix / 'include'), str(root / 'test/windows/w3/ssh-dependency-smoke.c'), str(prefix / 'lib/libssh2.a'), str(prefix / 'lib/libcrypto.a'), '-lws2_32', '-lcrypt32', '-ladvapi32', '-lbcrypt', '-luser32', '-o', str(generated / 'ssh-dependency-smoke.exe')], check=True)
    print('PASS compiled offline probe:', arch)
