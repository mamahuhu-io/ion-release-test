#!/usr/bin/env python3
"""Link the owned SSH bridge against the pinned static dependencies."""
import pathlib, subprocess
root = pathlib.Path(__file__).resolve().parents[1]
for arch, target in [('arm64','aarch64-windows-gnu'),('x64','x86_64-windows-gnu')]:
    prefix = root / 'artifacts/w3-deps' / arch / 'install'
    output = root / 'artifacts' / arch / 'bin/ion-windows-ssh.dll'
    subprocess.run(['zig','cc','-target',target,'-shared','-O2','-Wall','-Wextra','-Werror','-I',str(prefix/'include'),str(root/'Ion.NativeBridge/native/ssh.c'),str(prefix/'lib/libssh2.a'),str(prefix/'lib/libcrypto.a'),'-lws2_32','-lbcrypt','-lcrypt32','-ladvapi32','-luser32','-o',str(output)],check=True)
    print('PASS SSH bridge',arch,flush=True)
