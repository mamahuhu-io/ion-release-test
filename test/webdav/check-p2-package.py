#!/usr/bin/env python3
"""Inspect the linked, signed Apple/Windows production package (no device claim)."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess

ROOT=Path(__file__).resolve().parents[2]
def out(args):return subprocess.check_output(list(map(str,args)),text=True,stderr=subprocess.STDOUT)
def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('package',type=Path)
    parser.add_argument('--llvm-readobj',required=True)
    parser.add_argument('--report',type=Path,required=True)
    args=parser.parse_args();package=args.package.resolve()
    functions={'ion_dav_'+name for name in ['abi_version','create','target_info','next','supply','cancel','destroy']}
    results={}
    for folder,arches in [('macos',{'arm64','x86_64'}),('ios',{'arm64'}),('simulator',{'arm64','x86_64'})]:
        framework=package/folder/'IonDAV.framework';binary=framework/'IonDAV'
        assert set(out(['lipo','-archs',binary]).split())==arches
        for arch in arches:
            symbols={line.split()[-1].removeprefix('_') for line in out(['nm','-arch',arch,'-gU',binary]).splitlines() if line.strip()}
            assert symbols==functions,(folder,arch,symbols)
        dependencies=out(['otool','-L',binary]);assert 'libxml' not in dependencies.lower()
        assert (framework/'Headers/ion_webdav.h').read_bytes()==(ROOT/'ion-core/include/ion_webdav.h').read_bytes()
        resources=framework/'Resources' if folder=='macos' else framework
        if folder=='macos':
            assert (framework/'Versions/Current').is_symlink()
            assert (resources/'Info.plist').is_file()
            assert '@rpath/IonDAV.framework/Versions/A/IonDAV' in dependencies
        assert (resources/'IonDAV-XML-COPYRIGHT.txt').stat().st_size>1000
        out(['codesign','--verify','--strict',framework])
        results[folder]={'architectures':sorted(arches),'sha256':hashlib.sha256(binary.read_bytes()).hexdigest(),'dependencies':dependencies.splitlines(),'signature':'verified (local ad-hoc)'}
    out(['codesign','--verify','--deep','--strict',package/'IonDAV.xcframework'])
    metadata=plistlib.loads((package/'IonDAV.xcframework/Info.plist').read_bytes())
    assert len(metadata['AvailableLibraries'])==3
    for arch,machine in [('arm64','COFF-ARM64'),('x64','COFF-x86-64')]:
        binary=package/('windows-'+arch)/'ion-webdav.dll'
        exported=out([args.llvm_readobj,'--coff-exports',binary]);assert 'Format: '+machine in exported
        names=set(re.findall(r'  Name: (.*)',exported))
        assert names-functions <= {'_DllMainCRTStartup'} and functions<=names,names
        imports=out([args.llvm_readobj,'--coff-imports',binary])
        assert 'libxml' not in imports.lower()
        results['windows-'+arch]={'format':machine,'sha256':hashlib.sha256(binary.read_bytes()).hexdigest(),'exports':sorted(names),'imports':re.findall(r'  Name: (.*)',imports),'execution':'not verified on Windows'}
    report={'scope':'linked package inspection; no app publish/Windows execution/iPhone device claim','packages':results,'xcframework_libraries':metadata['AvailableLibraries']}
    args.report.write_text(json.dumps(report,indent=2)+'\n');print('PASS seven linked architecture slices, export isolation, three signed frameworks and XCFramework')
if __name__=='__main__':main()
