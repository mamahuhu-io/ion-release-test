#!/usr/bin/env python3
"""Offline cross-check of every asset before a GitHub Release may be published."""
import argparse
import base64
import json
from pathlib import Path
import plistlib
import re
import xml.etree.ElementTree as ET
import zipfile
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from verify_sparkle import verify as verify_sparkle
from package_windows import windows_name, file_sha256

NS = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'


def validate(directory, repository, version, build, sparkle_key, windows_key):
    if not re.fullmatch(r'[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+', repository) or not re.fullmatch(r'\d+\.\d+\.\d+', version) or not str(build).isdigit():
        raise ValueError('Invalid release identity')
    build = str(build)
    expected = {'appcast.xml'}
    feed = directory / 'appcast.xml'
    tree = ET.parse(feed)
    if tree.findtext('channel/link') != f'https://github.com/{repository}/releases/latest/download/appcast.xml':
        raise ValueError('Unexpected appcast feed URL')
    items = tree.findall('channel/item')
    if len(items) != 1:
        raise ValueError('Expected exactly one stable release item')
    item = items[0]
    enclosure = item.find('enclosure')
    if enclosure is None or (item.findtext(NS+'version') or enclosure.get(NS+'version')) != build or (item.findtext(NS+'shortVersionString') or enclosure.get(NS+'shortVersionString')) != version:
        raise ValueError('macOS appcast version/build mismatch')
    archive_name = f'Ion-{version}-{build}-stable.zip'
    prefix = f'https://github.com/{repository}/releases/download/v{version}/'
    if enclosure.get('url') != prefix + archive_name:
        raise ValueError('macOS archive URL mismatch')
    verify_sparkle(feed, directory, sparkle_key)
    with zipfile.ZipFile(directory / archive_name) as archive:
        info = plistlib.loads(archive.read('Ion.app/Contents/Info.plist'))
    for field, value in [('IONUpdateRepository', repository), ('SUPublicEDKey', sparkle_key),
                         ('CFBundleShortVersionString', version), ('CFBundleVersion', build)]:
        if info.get(field) != value:
            raise ValueError('macOS bundle configuration mismatch: '+field)
    dmg = f'Ion-{version}-{build}-universal.dmg'
    if not (directory / dmg).is_file() or (directory / dmg).stat().st_size == 0:
        raise ValueError('Missing macOS DMG')
    expected.update([archive_name, dmg])
    public = serialization.load_der_public_key(base64.b64decode(windows_key, validate=True))
    if not isinstance(public, rsa.RSAPublicKey) or public.key_size < 3072:
        raise ValueError('Invalid Windows signing key')
    for architecture in ('x64', 'arm64'):
        metadata_name = f'windows-{architecture}.json'
        signature_name = f'windows-{architecture}.sig'
        raw = (directory / metadata_name).read_bytes()
        public.verify((directory / signature_name).read_bytes(), raw,
                      padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=32), hashes.SHA256())
        metadata = json.loads(raw)
        archive_name = f'Ion-v{version}-windows-{architecture}.zip'
        for field, value in [('repository', repository), ('version', version+'.'+build),
                             ('architecture', architecture), ('url', prefix+archive_name)]:
            if metadata.get(field) != value:
                raise ValueError('Windows manifest mismatch: '+field)
        archive_path = directory / archive_name
        checksum = file_sha256(archive_path)
        if metadata.get('size') != archive_path.stat().st_size or metadata.get('sha256') != checksum:
            raise ValueError('Windows archive checksum/length mismatch')
        with zipfile.ZipFile(archive_path) as archive:
            inventory = json.loads(archive.read('ion-installation.json'))
            files = archive.namelist()
            if len({name.casefold() for name in files}) != len(files) or any(not windows_name(name) for name in files):
                raise ValueError('Unsafe/duplicate ZIP paths')
            inventory_files = inventory.get('files', [])
            if len(inventory_files) != len(set(inventory_files)) or set(inventory_files) | {'ion-installation.json'} != set(files):
                raise ValueError('Windows file inventory mismatch')
            for field, value in [('product', 'io.mamahuhu.ion'), ('repository', repository), ('version', version+'.'+build),
                                 ('architecture', architecture), ('public_key', windows_key)]:
                if inventory.get(field) != value:
                    raise ValueError('Windows inventory mismatch: '+field)
        expected.update([metadata_name, signature_name, archive_name])
    actual = {file.name for file in directory.iterdir()}
    if actual - {'SHA256SUMS'} != expected:
        raise ValueError('Missing or unexpected release assets: '+str(actual ^ expected))
    checksums = []
    for name in sorted(expected):
        checksums.append(file_sha256(directory / name)+'  '+name)
    (directory / 'SHA256SUMS').write_text('\n'.join(checksums)+'\n', encoding='utf-8')
    return len(expected)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    for argument in ('repository', 'version', 'build', 'sparkle-key', 'windows-key'):
        parser.add_argument('--'+argument, required=True)
    args = parser.parse_args()
    count = validate(args.directory, args.repository, args.version, args.build, args.sparkle_key, args.windows_key)
    print(f'PASS {count} release assets and generated SHA256SUMS')
