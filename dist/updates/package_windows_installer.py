#!/usr/bin/env python3
"""Build a current-user EXE from the exact signed portable payload, then sign its identity."""
import argparse
import base64
import json
from pathlib import Path
import subprocess
import tempfile
import zipfile
from package_windows import file_sha256, windows_name


def build(directory, version, architecture, compiler, key, public_key):
    parts = version.split('.')
    if len(parts) != 4 or any(not p.isdigit() or str(int(p)) != p or int(p) >= 65535 for p in parts):
        raise ValueError('Expected canonical four-part Windows version')
    if architecture not in ('x64', 'arm64'):
        raise ValueError('Invalid architecture')
    release_version = '.'.join(parts[:3])
    metadata_file = directory / f'windows-{architecture}.json'
    metadata = json.loads(metadata_file.read_bytes())
    archive_name = f'Ion-v{release_version}-windows-{architecture}.zip'
    archive = directory / archive_name
    expected_url = f"https://github.com/{metadata['repository']}/releases/download/v{release_version}/{archive_name}"
    if (metadata['version'] != version or metadata['architecture'] != architecture or metadata['url'] != expected_url
            or metadata['sha256'] != file_sha256(archive) or metadata['size'] != archive.stat().st_size):
        raise ValueError('Installer input does not match signed ZIP identity')
    base = f'Ion-v{release_version}-windows-{architecture}-setup.exe'
    output = directory / base
    manifest = directory / f'windows-{architecture}-setup.json'
    signature = directory / f'windows-{architecture}-setup.sig'
    if any(path.exists() for path in (output, manifest, signature)):
        raise ValueError('Refusing to overwrite installer assets')
    script = Path(__file__).resolve().parents[1] / 'windows/Ion.iss'
    with tempfile.TemporaryDirectory(prefix='ion-installer-') as temporary:
        root = Path(temporary)
        public = root / 'public.der'
        public.write_bytes(base64.b64decode(public_key, validate=True))
        subprocess.run(['openssl', 'dgst', '-sha256', '-keyform', 'DER', '-verify', str(public),
                        '-sigopt', 'rsa_padding_mode:pss', '-sigopt', 'rsa_pss_saltlen:digest',
                        '-signature', str(directory / f'windows-{architecture}.sig'), str(metadata_file)], check=True)
        payload = root / 'payload'
        payload.mkdir()
        with zipfile.ZipFile(archive) as zipped:
            names = zipped.namelist()
            inventory = json.loads(zipped.read('ion-installation.json'))
            if (len({n.casefold() for n in names}) != len(names) or any(not windows_name(n) for n in names)
                    or set(names) != set(inventory['files']) | {'ion-installation.json'}
                    or inventory['version'] != version or inventory['architecture'] != architecture
                    or inventory['public_key'] != public_key or inventory['repository'] != metadata['repository']):
                raise ValueError('Unsafe or mismatched installer payload')
            zipped.extractall(payload)
        numbers = [int(p) for p in parts]
        try:
            subprocess.run([str(compiler), '/Qp', f'/DSourceDir={payload}', f'/DOutputDir={directory.resolve()}',
                            f'/DArch={architecture}', f'/DReleaseVersion={release_version}', f'/DFileVersion={version}',
                            f'/DVersionMS={(numbers[0] << 16) | numbers[1]}',
                            f'/DVersionLS={(numbers[2] << 16) | numbers[3]}', str(script)], check=True)
            if not output.is_file() or output.stat().st_size == 0:
                raise ValueError('Installer compiler did not produce the expected EXE')
            manifest.write_text(json.dumps(dict(repository=metadata['repository'], version=version, architecture=architecture,
                url=f"https://github.com/{metadata['repository']}/releases/download/v{release_version}/{base}",
                scope='current-user', payload_sha256=metadata['sha256'], size=output.stat().st_size,
                sha256=file_sha256(output)), separators=(',', ':')) + '\n', encoding='utf-8')
            subprocess.run(['openssl', 'dgst', '-sha256', '-sign', str(key), '-sigopt', 'rsa_padding_mode:pss',
                            '-sigopt', 'rsa_pss_saltlen:digest', '-out', str(signature), str(manifest)], check=True)
            subprocess.run(['openssl', 'dgst', '-sha256', '-keyform', 'DER', '-verify', str(public),
                            '-sigopt', 'rsa_padding_mode:pss', '-sigopt', 'rsa_pss_saltlen:digest',
                            '-signature', str(signature), str(manifest)], check=True)
        except Exception:
            for path in (output, manifest, signature):
                path.unlink(missing_ok=True)
            raise


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    for name in ('version', 'architecture', 'public-key'):
        parser.add_argument('--' + name, required=True)
    parser.add_argument('--compiler', type=Path, required=True)
    parser.add_argument('--key', type=Path, required=True)
    args = parser.parse_args()
    build(args.directory, args.version, args.architecture, args.compiler, args.key, args.public_key)
