#!/usr/bin/env python3
"""Package a self-contained Windows publish directory and sign its update metadata."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import zipfile


def file_sha256(file):
    digest = hashlib.sha256()
    with file.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def windows_name(name):
    reserved = r'(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\..*)?'
    return all(part and part not in ('.', '..') and not part.endswith(('.', ' '))
               and not re.fullmatch(reserved, part, re.I) and not any(ord(c) < 32 or 127 <= ord(c) <= 159 or c in ':<>"|?*\\' for c in part)
               for part in name.split('/'))


def pe_architecture(file):
    with file.open('rb') as source:
        if source.read(2) != b'MZ':
            raise ValueError(f'Not a Windows executable: {file.name}')
        source.seek(0x3c)
        offset = struct.unpack('<I', source.read(4))[0]
        source.seek(offset)
        if source.read(4) != b'PE\0\0':
            raise ValueError(f'Invalid PE header: {file.name}')
        machine = struct.unpack('<H', source.read(2))[0]
    return {0x8664: 'x64', 0xaa64: 'arm64'}.get(machine)


def package(directory, output, repository, tag, version, architecture, key, public_key=None):
    if directory.is_symlink():
        raise ValueError("Publish root is a symlink")
    directory, output = directory.resolve(), output.resolve()
    if directory == output or directory in output.parents or output in directory.parents:
        raise ValueError('Publish directory and release output must be separate')
    if not re.fullmatch(r'[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+', repository) or repository.split('/')[-1] in ('.', '..'):
        raise ValueError('Invalid repository')
    parts = version.split('.')
    if (not re.fullmatch(r'\d+\.\d+\.\d+\.\d+', version) or
            any(str(int(p)) != p or int(p) >= 65535 for p in parts) or
            tag != 'v' + '.'.join(parts[:3]) or architecture not in ('x64', 'arm64')):
        raise ValueError('Expected matching stable tag vX.Y.Z and .NET version X.Y.Z.BUILD')
    required = ['Ion.App.exe', 'Ion.App.dll', 'coreclr.dll', 'hostpolicy.dll', 'Microsoft.UI.Xaml.dll',
                'ion-windows-core.dll', 'ion-windows-renderer.dll', 'ion-windows-ssh.dll', 'ion-product-core.dll',
                'ion-session-launcher.exe', 'ion-ssh.exe', 'ion-ssh.runtimeconfig.json',
                'ion-webdav.dll', 'updater/Ion.Updater.exe', 'updater/Ion.Updater.dll',
                'updater/Ion.Updater.runtimeconfig.json', 'updater/coreclr.dll', 'updater/hostpolicy.dll']
    for name in required:
        if not (directory / name).is_file():
            raise ValueError(f'Missing publish file: {name}')
    for name in ('Ion.App.exe', 'updater/Ion.Updater.exe', 'coreclr.dll', 'updater/coreclr.dll'):
        if pe_architecture(directory / name) != architecture:
            raise ValueError(f'Wrong PE architecture: {name}')
    if not list(directory.glob('*.pri')):
        raise ValueError('Missing WinUI PRI resources')
    if directory.is_symlink():
        raise ValueError('Publish root is a symlink')
    files = []
    seen = set()
    for file in sorted(directory.rglob('*')):
        name = file.relative_to(directory).as_posix()
        if file.is_symlink() or not windows_name(name) or name.casefold() in seen:
            raise ValueError(f'Unsafe or duplicate publish path: {name}')
        seen.add(name.casefold())
        if file.is_file() and name != 'ion-installation.json':
            files.append(name)
    if len(files) + 1 > 50000 or sum((directory / name).stat().st_size for name in files) > 4 * 1024**3:
        raise ValueError('Publish directory exceeds updater extraction limits')
    public = subprocess.check_output(['openssl', 'pkey', '-in', str(key), '-pubout', '-outform', 'DER'])
    public_text = subprocess.check_output(['openssl', 'pkey', '-pubin', '-inform', 'DER', '-text', '-noout'], input=public).decode()
    bits = re.search(r'Public-Key: \((\d+) bit\)', public_text)
    actual_public = base64.b64encode(public).decode()
    if not bits or int(bits[1]) < 3072:
        raise ValueError('Windows update signing requires an RSA key of at least 3072 bits')
    if public_key is not None and actual_public != public_key:
        raise ValueError('Signing key does not match the embedded Windows public key')
    names = [f'Ion-{tag}-windows-{architecture}.zip', f'windows-{architecture}.json', f'windows-{architecture}.sig']
    if any((output / name).exists() for name in names):
        raise ValueError('Refusing to overwrite existing release assets')
    output.mkdir(parents=True, exist_ok=True)
    archive, manifest, signature = [output / name for name in names]
    inventory = dict(product='io.mamahuhu.ion', repository=repository, version=version,
                     architecture=architecture, public_key=actual_public, files=files)
    inventory_json = json.dumps(inventory)
    if len(inventory_json.encode('utf-8')) > 8 * 1024**2:
        raise ValueError('Installation inventory exceeds client limit')
    try:
        with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as zipped:
            for name in files:
                zipped.write(directory / name, name)
            zipped.writestr('ion-installation.json', inventory_json)
        if archive.stat().st_size > 2 * 1024**3:
            raise ValueError('Archive exceeds client download limit')
        checksum = file_sha256(archive)
        manifest.write_text(json.dumps(dict(repository=repository, version=version, architecture=architecture,
            url=f'https://github.com/{repository}/releases/download/{tag}/{archive.name}',
            size=archive.stat().st_size, sha256=checksum), separators=(',', ':')) + '\n', encoding='utf-8')
        subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(key), '-sigopt', 'rsa_padding_mode:pss',
            '-sigopt', 'rsa_pss_saltlen:digest', '-out', str(signature), str(manifest)], check=True)
    except Exception:
        for file in (archive, manifest, signature):
            file.unlink(missing_ok=True)
        raise
    return actual_public


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--repository', required=True)
    parser.add_argument('--tag', required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--architecture', choices=['x64', 'arm64'], required=True)
    parser.add_argument('--key', type=Path, required=True)
    parser.add_argument('--public-key', required=True, help='Base64 DER public key embedded in both executables')
    args = parser.parse_args()
    package(args.directory, args.output, args.repository, args.tag, args.version, args.architecture, args.key, args.public_key)
