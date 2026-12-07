#!/usr/bin/env python3.12
"""Build pinned static SSH dependencies with Zig. Outputs stay under artifacts/."""
import argparse, hashlib, json, os, pathlib, shutil, subprocess, sys, tarfile, urllib.request
ROOT = pathlib.Path(__file__).resolve().parents[1]
MANIFEST = ROOT / 'third-party/ssh-dependencies.json'

def digest(path):
    return hashlib.file_digest(path.open('rb'), 'sha256').hexdigest()

def run(args, cwd, env=None):
    print('+', ' '.join(map(str, args)), flush=True)
    subprocess.run(list(map(str, args)), cwd=cwd, env=env, check=True)

def main():
    if sys.version_info < (3, 12):
        raise RuntimeError("Python 3.12+ is required for safe tar extraction")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('arch', choices=['arm64', 'x64'])
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--clean', action='store_true', help='Remove only this architecture’s generated dependency tree before rebuilding')
    args = parser.parse_args()
    if not 1 <= args.jobs <= 32:
        parser.error('--jobs must be 1–32')
    manifest = json.loads(MANIFEST.read_text())
    cache = ROOT / 'artifacts/w3-deps'
    cache.mkdir(parents=True, exist_ok=True)
    archives = {}
    for name in ['openssl', 'libssh2']:
        dep = manifest[name]
        archive = cache / f'{name}-{dep["version"]}.tar.gz'
        if not archive.exists():
            partial = archive.with_suffix('.partial')
            print('Downloading', dep['url'], flush=True)
            urllib.request.urlretrieve(dep['url'], partial)
            partial.rename(archive)
        if digest(archive) != dep['sha256']:
            raise ValueError('Archive checksum mismatch: ' + name)
        archives[name] = archive
    for patch in manifest['patches']:
        if digest(ROOT / patch['file']) != patch['sha256']:
            raise ValueError('Patch checksum mismatch: ' + patch['file'])
    build = cache / args.arch
    # Deliberately fail rather than reuse a partially configured tree.
    if args.clean and build.exists():
        shutil.rmtree(build)
    if build.exists():
        raise RuntimeError(f"Generated tree already exists: {build}; use --clean to rebuild")
    build.mkdir()
    for name, archive in archives.items():
        with tarfile.open(archive) as tar:
            tar.extractall(build, filter='data')
    openssl = build / ('openssl-' + manifest['openssl']['version'])
    libssh = build / ('libssh2-' + manifest['libssh2']['version'])
    for patch in manifest['patches']:
        run(['patch', '--batch', '--fuzz=0', '-p1', '-i', ROOT / patch['file']], libssh)
    target = {'arm64': 'aarch64-windows-gnu', 'x64': 'x86_64-windows-gnu'}[args.arch]
    zig = shutil.which('zig')
    if not zig:
        raise RuntimeError('Zig is required')
    zig_version = subprocess.check_output([zig, 'version'], text=True).strip()
    if zig_version != '0.15.2':
        raise RuntimeError('This build is verified with Zig 0.15.2; found ' + zig_version)
    wrappers = build / 'tools'
    wrappers.mkdir()
    for name, command in [('cc', ['cc', '-target', target]), ('ar', ['ar']), ('ranlib', ['ranlib'])]:
        wrapper = wrappers / name
        # mingw64 Configure emits -m64 for every arch; it is inapplicable to AArch64.
        wrapper.write_text('#!/usr/bin/env python3\nimport os,sys\na=[x for x in sys.argv[1:] if x != "-m64"]\nos.execv(' + repr(zig) + ',[' + repr(zig) + ']+' + repr(command) + '+a)\n')
        wrapper.chmod(0o755)
    prefix = build / 'install'
    env = dict(os.environ, CC=str(wrappers / 'cc'), AR=str(wrappers / 'ar'), RANLIB=str(wrappers / 'ranlib'))
    run(['perl', 'Configure', 'mingw64', 'no-shared', 'no-asm', 'no-tests', 'no-apps', 'no-module', 'no-engine', 'no-legacy', 'no-zlib', 'no-comp', 'no-dso', '--prefix=' + str(prefix), '--libdir=lib', '-D_WIN32_WINNT=0x0A00'], openssl, env)
    run(['make', '-j' + str(args.jobs), 'build_libs'], openssl, env)
    run(['make', 'install_dev'], openssl, env)
    cmake = build / 'libssh-build'
    run(['cmake', '-S', libssh, '-B', cmake, '-G', 'Ninja', '-DCMAKE_SYSTEM_NAME=Windows', '-DCMAKE_C_COMPILER=' + str(wrappers / 'cc'), '-DCMAKE_AR=' + str(wrappers / 'ar'), '-DCMAKE_RANLIB=' + str(wrappers / 'ranlib'), '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_C_FLAGS=-DLIBSSH2_NO_RSA_SHA1 -DLIBSSH2_NO_AES_CBC', '-DCMAKE_POLICY_VERSION_MINIMUM=3.5', '-DBUILD_SHARED_LIBS=OFF', '-DBUILD_STATIC_LIBS=ON', '-DBUILD_EXAMPLES=OFF', '-DBUILD_TESTING=OFF', '-DENABLE_ZLIB_COMPRESSION=OFF', '-DCRYPTO_BACKEND=OpenSSL', '-DOPENSSL_USE_STATIC_LIBS=TRUE', '-DOPENSSL_CRYPTO_LIBRARY=' + str(prefix / 'lib/libcrypto.a'), '-DOPENSSL_INCLUDE_DIR=' + str(prefix / 'include'), '-DCMAKE_INSTALL_PREFIX=' + str(prefix)], build, env)
    run(['cmake', '--build', cmake, '--parallel', str(args.jobs)], build, env)
    run(['cmake', '--install', cmake], build, env)
    notices = prefix / 'notices'
    notices.mkdir()
    shutil.copy2(openssl / 'LICENSE.txt', notices / 'OpenSSL-LICENSE.txt')
    shutil.copy2(libssh / 'COPYING', notices / 'libssh2-COPYING.txt')
    shutil.copy2(MANIFEST, notices / MANIFEST.name)
    (prefix / 'build.json').write_text(json.dumps({'arch': args.arch, 'target': target, 'zig': subprocess.check_output([zig, 'version'], text=True).strip(), 'manifestSha256': digest(MANIFEST)}, indent=2) + '\n')
    print('PASS static dependency build:', prefix, flush=True)

if __name__ == '__main__':
    main()
