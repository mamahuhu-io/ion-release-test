#!/usr/bin/env python3
"""Build the production DAV core with its private, pinned XML dependency.

No dependency on test/ or platform UI. The host library is used by P1 black-box
checks; signed Apple frameworks and native network adapters belong to P2.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import shutil
import subprocess
import tarfile
import urllib.request

ROOT=Path(__file__).resolve().parents[2]
XML_VERSION='2.15.4'
XML_HASH='98087fd181d9070724f3fbc65c7377db03038eb92bd882374daff44940138821'
XML_URL=f'https://download.gnome.org/sources/libxml2/2.15/libxml2-{XML_VERSION}.tar.xz'

def run(args):subprocess.run(list(map(str,args)),check=True)
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache',type=Path,default=ROOT/'.zig-cache/ion-webdav')
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--optimize',choices=['Debug','ReleaseSafe'],default='ReleaseSafe')
    parser.add_argument('--prepare-only',action='store_true',help='Verify/extract the pinned XML sources without compiling')
    parser.add_argument('--test',action='store_true',help='Run core tests after the production build')
    parser.add_argument('--check-targets',action='store_true',help='Compile runtime objects for all planned 64-bit targets (not linked platform libraries)')
    args=parser.parse_args()
    cache=args.cache.resolve();cache.mkdir(parents=True,exist_ok=True)
    archive=cache/f'libxml2-{XML_VERSION}.tar.xz'
    if not archive.exists():
        temporary=archive.with_suffix('.download')
        with urllib.request.urlopen(XML_URL,timeout=60) as response, temporary.open('wb') as output:
            while chunk:=response.read(1024*1024):output.write(chunk)
        if hashlib.sha256(temporary.read_bytes()).hexdigest()!=XML_HASH:raise RuntimeError('libxml2 checksum mismatch')
        temporary.rename(archive)
    assert hashlib.sha256(archive.read_bytes()).hexdigest()==XML_HASH,'libxml2 checksum mismatch'
    source=cache/f'libxml2-{XML_VERSION}'
    if not source.exists():
        with tarfile.open(archive) as bundle:
            for entry in bundle.getmembers():
                for name in [entry.name,entry.linkname]:
                    if name and (Path(name).is_absolute() or '..' in Path(name).parts):raise RuntimeError('Unsafe archive path')
            bundle.extractall(cache)
    # Verify cached sources too: an archive hash alone must not attest to a
    # subsequently edited extraction. CMake generates files in the build tree.
    with tarfile.open(archive) as bundle:
        for entry in bundle.getmembers():
            if entry.isfile():
                content=bundle.extractfile(entry).read()
                if (cache/entry.name).read_bytes()!=content:raise RuntimeError('Modified XML cache source: '+entry.name)
    if args.prepare_only:return
    build=cache/'xml-build'
    flags=['-DBUILD_SHARED_LIBS=OFF','-DCMAKE_BUILD_TYPE=Release','-DCMAKE_POSITION_INDEPENDENT_CODE=ON','-DCMAKE_C_FLAGS=-fvisibility=hidden']
    for option in ['PROGRAMS','TESTS','PYTHON','ICONV','ISO8859X','CATALOG','MODULES','HTML','VALID','XINCLUDE','XPATH','OUTPUT','SAX1']:
        flags.append('-DLIBXML2_WITH_'+option+'=OFF')
    run(['cmake','-S',source,'-B',build,*flags]);run(['cmake','--build',build,'-j','4'])
    # XML is static inside this private library; symbols stay hidden. No global
    # parser loader or system XML library is selected by the host environment.
    common=['-lc','-O',args.optimize,'-I',source/'include','-I',build,
            '-cflags','-DLIBXML_STATIC','-fvisibility=hidden','--',ROOT/'ion-core/src/webdav/xml_bridge.c',build/'libxml2.a']
    args.output=args.output.resolve();args.output.parent.mkdir(parents=True,exist_ok=True)
    run(['zig','build-lib',ROOT/'ion-core/src/webdav/runtime.zig','-dynamic',*common,'-femit-bin='+str(args.output)])
    if args.test:run(['zig','test',ROOT/'ion-core/webdav_tests.zig',*common])
    targets=['aarch64-macos','x86_64-macos','aarch64-ios','aarch64-ios-simulator','x86_64-ios-simulator','aarch64-windows-gnu','x86_64-windows-gnu','aarch64-linux-android'] if args.check_targets else []
    for target in targets:
        run(['zig','build-obj',ROOT/'ion-core/src/webdav/runtime.zig','-target',target,'-lc','-O',args.optimize,'-femit-bin='+str(cache/(target+'.o'))])
    report={'zig_version':subprocess.check_output(['zig','version'],text=True).strip(),'runtime_object_targets':targets,'xml_version':XML_VERSION,'xml_archive_sha256':XML_HASH,'library_sha256':hashlib.sha256(args.output.read_bytes()).hexdigest(),'architecture':platform.machine(),'optimize':args.optimize,'scope':'host production shared library; no native network or signed framework acceptance'}
    shutil.copyfile(source/'Copyright',args.output.with_suffix(args.output.suffix+'.COPYRIGHT'))
    args.output.with_suffix(args.output.suffix+'.json').write_text(json.dumps(report,indent=2)+'\n')
if __name__=='__main__':main()
