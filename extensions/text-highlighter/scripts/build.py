#!/usr/bin/env python3
"""Build isolated SwiftHighlight package from a pinned, SHA-256 checked source archive.

Python/Curl/Swift are development tools only. The output executable downloads nothing.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
VERSION = '0.1.0'


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def prepare(direct=False):
    lock = json.loads((ROOT / 'upstream.lock.json').read_text())
    cache = ROOT / '.upstream'
    cache.mkdir(exist_ok=True)
    archive = cache / 'SwiftHighlight.tar.gz'
    if not archive.exists() or sha(archive) != lock['sha256']:
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            download = Path(tmp) / 'source.tar.gz'
            args = ['curl.exe' if os.name == 'nt' else '/usr/bin/curl', '-L', '--fail', '--max-time', '120']
            if direct:
                args += ['--noproxy', '*']
            subprocess.run([*args, lock['archive_url'], '-o', str(download)], check=True)
            if sha(download) != lock['sha256']:
                raise ValueError('Upstream archive checksum mismatch')
            shutil.copyfile(download, archive)
    destination = cache / 'SwiftHighlight'
    # Restore only the allowlisted upstream sources from verified bytes on every build.
    # No scripts/plugins execute, no mutable branch lookup, and no archive path traversal.
    expected = 'SwiftHighlight-' + lock['revision']
    expected_files = set()
    with tarfile.open(archive) as tar:
        for member in tar:
            path = PurePosixPath(member.name)
            if not path.parts or path.parts[0] != expected or '..' in path.parts or path.is_absolute():
                raise ValueError('Unsafe upstream archive path')
            parts = path.parts[1:]
            if not parts or parts[0] not in ['Package.swift', 'Sources', 'Tests', 'LICENSE', 'README.md', 'CHANGELOG.md']:
                continue
            target = destination.joinpath(*parts)
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                target.parent.mkdir(parents=True, exist_ok=True)
                expected_files.add(target.relative_to(destination))
                if any(part.is_symlink() for part in [target, *target.parents] if part != destination.parent):
                    raise ValueError('Symlink in dependency cache')
                data = tar.extractfile(member).read()
                if os.name == 'nt' and parts in (
                    ('Sources', 'SwiftHighlight', 'Engine', 'Matcher.swift'),
                    ('Sources', 'SwiftHighlight', 'Engine', 'Tokenizer.swift'),
                ):
                    original = b'import Musl\n#endif'
                    if data.count(original) != 1:
                        raise ValueError('Unexpected SwiftHighlight platform imports')
                    data = data.replace(original, b'import Musl\n#elseif canImport(ucrt)\nimport ucrt\n#endif')
                if not target.exists() or target.read_bytes() != data:
                    target.write_bytes(data)
            else:
                raise ValueError('Unsupported upstream archive entry')
    if any(p.is_file() and p.relative_to(destination) not in expected_files for p in destination.rglob('*')):
        raise ValueError('Unexpected file in dependency cache; use a fresh verified cache')
    return lock


def build_windows(triple, output):
    # Compile the tokenizer directly. The upstream renderers depend on Apple UI
    # APIs, and Ion renders protocol spans in its own preview controls.
    flags = ['swiftc', '-target', triple, '-swift-version', '6', '-Osize', '-I', str(output)]
    upstream = ROOT / '.upstream/SwiftHighlight/Sources/SwiftHighlight'
    tokenizer = sorted(path for path in upstream.rglob('*.swift') if not path.is_relative_to(upstream / 'Render'))
    core = sorted((ROOT / 'Sources/IonHighlighterCore').glob('*.swift'))
    modules = [
        ('SwiftHighlight', tokenizer, ['-enable-upcoming-feature', 'ExistentialAny']),
        ('IonHighlighterCore', core, []),
    ]
    objects = []
    for name, sources, options in modules:
        obj = output / f'{name}.obj'
        module = output / f'{name}.swiftmodule'
        subprocess.run([*flags, '-whole-module-optimization', '-parse-as-library', '-module-name', name,
                        '-emit-module', '-emit-module-path', str(module), '-emit-object', '-o', str(obj),
                        *options, *map(str, sources)], check=True)
        objects.append(str(obj))
    executable = output / 'ion-text-highlighter.exe'
    subprocess.run([*flags, '-module-name', 'IonTextHighlighter', '-use-ld=lld',
                    str(ROOT / 'Sources/IonTextHighlighter/main.swift'), *objects, '-o', str(executable)], check=True)
    return executable


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--direct', action='store_true', help='Bypass proxy only for downloading the pinned archive')
    machine = {'AMD64': 'x86_64', 'ARM64': 'arm64'}.get(platform.machine(), platform.machine())
    parser.add_argument('--arch', choices=['arm64', 'x86_64'], default=machine)
    parser.add_argument('--output', type=Path, default=ROOT / 'dist')
    parser.add_argument('--prepare-only', action='store_true')
    parser.add_argument('--runtime-dir', type=Path, help='Windows: matching Swift redistributable DLLs')
    args = parser.parse_args()
    lock = prepare(args.direct)
    if args.prepare_only:
        print('Verified upstream source: ' + lock['revision'])
        return
    windows = os.name == 'nt'
    if args.runtime_dir and not windows:
        parser.error('--runtime-dir is only used for Windows builds')
    runtime = sorted(args.runtime_dir.glob('*.dll')) if args.runtime_dir else []
    if windows and not any(path.name.lower() == 'swiftcore.dll' for path in runtime):
        parser.error('--runtime-dir must contain the matching Windows Swift runtime, including swiftCore.dll')
    system = 'windows' if windows else 'macos'
    folder = args.output.resolve() / f'IonTextHighlighter-{VERSION}-{system}-{args.arch}-development'
    archive = folder.with_name(folder.name + '.zip')
    if folder.exists() or archive.exists():
        raise ValueError('Output exists; choose a different --output directory')
    triple = ({'arm64': 'aarch64', 'x86_64': 'x86_64'}[args.arch] + '-unknown-windows-msvc'
              if windows else args.arch + '-apple-macosx13.0')
    executable = folder / ('ion-text-highlighter.exe' if windows else 'ion-text-highlighter')
    if windows:
        with tempfile.TemporaryDirectory(prefix='ion-highlighter-') as temporary:
            built = build_windows(triple, Path(temporary))
            folder.mkdir(parents=True)
            shutil.copyfile(built, executable)
    else:
        command = ['swift', 'build', '--package-path', str(ROOT), '--disable-sandbox', '-c', 'release',
                   '--triple', triple, '-Xswiftc', '-Osize', '-Xlinker', '-dead_strip',
                   '-Xlinker', '-dead_strip_dylibs']
        subprocess.run(command, check=True)
        bin_dir = Path(subprocess.check_output([*command, '--show-bin-path'], text=True).strip())
        folder.mkdir(parents=True)
        shutil.copyfile(bin_dir / executable.name, executable)
    for library in runtime:
        shutil.copyfile(library, folder / library.name)
    if not windows:
        executable.chmod(0o755)
        subprocess.run(['xcrun', 'strip', '-S', '-x', str(executable)], check=True)
        subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', '--identifier',
                        'io.mamahuhu.ion.text-highlighter', str(executable)], check=True)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(executable)], check=True)
    shutil.copyfile(ROOT / 'LICENSE', folder / 'LICENSE')
    shutil.copyfile(ROOT / 'licenses/SwiftHighlight.LICENSE', folder / 'SwiftHighlight.LICENSE')
    (folder / 'README.txt').write_text(
        'Ion Text Highlighter ' + VERSION + ' — DEVELOPMENT BUILD\n'
        f'Copy folder to a permanent local location. Select {executable.name} in Ion highlighter settings.\n'
        'This development build requires explicit trust in Ion. Retain both MIT licenses.\n'
        + ('Keep the included Swift runtime DLLs next to the executable.\n' if windows else
           'No runtime resources, Swift toolchain or network access required.\n')
        + 'Upstream source: ' + lock['repository'] + '/commit/' + lock['revision'] + '\n', encoding='utf-8')
    info = None
    if args.arch == machine:
        env = None
        if windows:
            system_root = os.environ['SystemRoot']
            env = {'SystemRoot': system_root, 'PATH': str(Path(system_root) / 'System32')}
        info = json.loads(subprocess.check_output([str(executable), '--ion-highlighter-info'],
                                                  cwd=folder, env=env, timeout=5))
        if info['version'] != VERSION or len(info['languages']) != 33:
            raise ValueError('Unexpected built capabilities')
        (folder / 'capabilities.json').write_text(json.dumps(info, indent=2) + '\n')
    manifest = dict(version=VERSION, protocol=1, upstream=lock, architecture=args.arch, platform=system,
                    distribution='development', notarization='not-applicable' if windows else 'not-submitted',
                    executed=args.arch == machine, binary_bytes=executable.stat().st_size,
                    sha256={p.name: sha(p) for p in folder.iterdir() if p.is_file()})
    (folder / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    if windows:
        with zipfile.ZipFile(archive, 'x', zipfile.ZIP_DEFLATED) as output:
            for path in sorted(folder.iterdir()):
                output.write(path, path.relative_to(folder.parent))
    else:
        subprocess.run(['/usr/bin/ditto', '-c', '-k', '--keepParent', '--norsrc', str(folder), str(archive)], check=True)
    record = dict(manifest, archive=archive.name, archive_bytes=archive.stat().st_size, archive_sha256=sha(archive),
                  expanded_bytes=sum(p.stat().st_size for p in folder.iterdir() if p.is_file()))
    folder.with_name(folder.name + '.build.json').write_text(json.dumps(record, indent=2) + '\n')
    folder.with_name(folder.name + '.sha256').write_text(record['archive_sha256'] + '  ' + archive.name + '\n')
    print(json.dumps(record, indent=2))


if __name__ == '__main__':
    main()
