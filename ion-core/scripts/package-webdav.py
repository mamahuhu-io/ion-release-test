#!/usr/bin/env python3
"""Package isolated IonDAV XCFramework and Windows DLLs. No app/test dependency."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]

def run(args):
    subprocess.run([str(x) for x in args], check=True)

def output(args):
    return subprocess.check_output([str(x) for x in args], text=True).strip()

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--cache', type=Path, default=ROOT/'.zig-cache/ion-webdav')
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--platform', choices=['apple', 'windows', 'all'], default='all')
    p.add_argument('--sign', default='-', help='Apple signing identity; default local ad-hoc')
    args = p.parse_args()
    cache, dest = args.cache.resolve(), args.output.resolve()
    dest.mkdir(parents=True, exist_ok=True)
    # The shared builder verifies both upstream archive and extracted sources.
    run([sys.executable, ROOT/'ion-core/scripts/build-webdav.py', '--cache', cache, '--output', cache/'libiondav.dylib', '--prepare-only'])
    source = cache/'libxml2-2.15.4'
    receipts = []
    specs = []
    if args.platform in ('all', 'apple'):
        specs += [('macos-arm64', 'aarch64-macos.13.0', 'arm64-apple-macos13.0', 'macosx'),
                  ('macos-x64', 'x86_64-macos.13.0', 'x86_64-apple-macos13.0', 'macosx'),
                  ('ios-arm64', 'aarch64-ios.16.0', 'arm64-apple-ios16.0', 'iphoneos'),
                  ('sim-arm64', 'aarch64-ios.16.0-simulator', 'arm64-apple-ios16.0-simulator', 'iphonesimulator'),
                  ('sim-x64', 'x86_64-ios.16.0-simulator', 'x86_64-apple-ios16.0-simulator', 'iphonesimulator')]
    if args.platform in ('all', 'windows'):
        specs += [('windows-arm64', 'aarch64-windows-gnu', None, None), ('windows-x64', 'x86_64-windows-gnu', None, None)]
    for name, target, triple, sdkname in specs:
        build = cache/('package-'+name)
        build.mkdir(parents=True, exist_ok=True)
        flags = ['-DBUILD_SHARED_LIBS=OFF', '-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_POSITION_INDEPENDENT_CODE=ON']
        for opt in ['PROGRAMS','TESTS','PYTHON','ICONV','ISO8859X','CATALOG','MODULES','HTML','VALID','XINCLUDE','XPATH','OUTPUT','SAX1']:
            flags.append('-DLIBXML2_WITH_'+opt+'=OFF')
        if sdkname:
            sdk = output(['xcrun', '--sdk', sdkname, '--show-sdk-path'])
            clang = output(['xcrun', '--sdk', sdkname, '--find', 'clang'])
            cc = [clang, '-target', triple, '-isysroot', sdk]
            flags += ['-DCMAKE_SYSTEM_NAME='+('Darwin' if sdkname=='macosx' else 'iOS'),
                      '-DCMAKE_OSX_SYSROOT='+sdk, '-DCMAKE_OSX_ARCHITECTURES='+triple.split('-')[0],
                      '-DCMAKE_OSX_DEPLOYMENT_TARGET='+('13.0' if sdkname=='macosx' else '16.0'),
                      '-DCMAKE_C_COMPILER='+clang, '-DCMAKE_C_FLAGS=-fvisibility=hidden', '-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY']
        else:
            wrapper = build/'zig-cc'
            wrapper.write_text('#!/bin/sh\nexec '+shlex.quote(shutil.which('zig'))+' cc -target '+target+' "$@"\n')
            wrapper.chmod(0o755)
            ar = build/'zig-ar'
            ar.write_text('#!/bin/sh\nexec '+shlex.quote(shutil.which('zig'))+' ar \"$@\"\n')
            ar.chmod(0o755)
            ranlib = build/'zig-ranlib'
            ranlib.write_text('#!/bin/sh\nexec '+shlex.quote(shutil.which('zig'))+' ranlib \"$@\"\n')
            ranlib.chmod(0o755)
            # Private static XML has no standalone Windows version resource.
            resource_policy = build/'private-static-xml.cmake'
            resource_policy.write_text('set_source_files_properties(\"'+str(source/'win32/libxml2.rc')+'\" PROPERTIES HEADER_FILE_ONLY TRUE)\n')
            flags += ['-DCMAKE_PROJECT_INCLUDE='+str(resource_policy), '-DCMAKE_SYSTEM_NAME=Windows', '-DCMAKE_C_COMPILER='+str(wrapper),
                      '-DCMAKE_AR='+str(ar), '-DCMAKE_RANLIB='+str(ranlib),
                      '-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY', '-DCMAKE_RC_COMPILER='+shutil.which('true')]
        run(['cmake', '-S', source, '-B', build, *flags])
        run(['cmake', '--build', build, '-j', '4'])
        xml = build/('libxml2.a' if sdkname else 'libxml2.a')
        if not sdkname:
            # Rebuild the COFF archive index with the target-aware tool, never host ranlib.
            xml.unlink(missing_ok=True)
            run(['zig','ar','rcs',xml,*sorted((build/'CMakeFiles/LibXml2.dir').glob('*.obj'))])
        bridge = ROOT/'ion-core/src/webdav/xml_bridge.c'
        if sdkname:
            obj = build/'runtime.o'
            run(['zig','build-obj',ROOT/'ion-core/src/webdav/runtime.zig','-target',target,'-O','ReleaseSafe','-lc','-fPIC','-fcompiler-rt','-femit-bin='+str(obj)])
            exports = build/'exports.txt'
            exports.write_text(''.join('_ion_dav_'+x+'\n' for x in ['abi_version','create','target_info','next','supply','cancel','destroy']))
            binary = build/'IonDAV'
            install_name = '@rpath/IonDAV.framework/' + ('Versions/A/' if sdkname == 'macosx' else '') + 'IonDAV'
            run([*cc,'-dynamiclib','-fvisibility=hidden','-DLIBXML_STATIC','-I'+str(source/'include'),'-I'+str(build),bridge,obj,xml,
                 '-Wl,-install_name,'+install_name,'-Wl,-exported_symbols_list,'+str(exports),'-o',binary])
        else:
            outdir = dest/name
            outdir.mkdir(exist_ok=True)
            binary = outdir/'ion-webdav.dll'
            run(['zig','build-lib',ROOT/'ion-core/src/webdav/runtime.zig','-dynamic','-target',target,'-O','ReleaseSafe','-lc','-lws2_32','-lbcrypt',
                 '-I',source/'include','-I',build,'-cflags','-DLIBXML_STATIC','--',bridge,xml,'-femit-bin='+str(binary)])
            shutil.copyfile(source/'Copyright', outdir/'IonDAV-XML-COPYRIGHT.txt')
        receipts.append({'target':target, 'sha256':hashlib.sha256(binary.read_bytes()).hexdigest()})
    if args.platform in ('all','apple'):
        frameworks = []
        for group, names, platform_name in [('macos',['macos-arm64','macos-x64'],'MacOSX'),('ios',['ios-arm64'],'iPhoneOS'),('simulator',['sim-arm64','sim-x64'],'iPhoneSimulator')]:
            framework = dest/group/'IonDAV.framework'
            if framework.exists(): shutil.rmtree(framework)
            versioned = group == 'macos'
            contents = framework/'Versions/A' if versioned else framework
            resources = contents/'Resources' if versioned else contents
            (contents/'Headers').mkdir(parents=True)
            (contents/'Modules').mkdir()
            resources.mkdir(exist_ok=True)
            run(['lipo','-create',*[cache/('package-'+name)/'IonDAV' for name in names],'-output',contents/'IonDAV'])
            shutil.copyfile(ROOT/'ion-core/include/ion_webdav.h', contents/'Headers/ion_webdav.h')
            shutil.copyfile(source/'Copyright',resources/'IonDAV-XML-COPYRIGHT.txt')
            (contents/'Modules/module.modulemap').write_text('framework module IonDAV {\n  umbrella header "ion_webdav.h"\n  export *\n}\n')
            info={'CFBundleIdentifier':'io.mamahuhu.ion.webdav','CFBundleName':'IonDAV','CFBundleExecutable':'IonDAV',
                  'CFBundlePackageType':'FMWK','CFBundleVersion':'1','CFBundleShortVersionString':'1.0',
                  'CFBundleSupportedPlatforms':[platform_name],'MinimumOSVersion':'13.0' if group=='macos' else '16.0'}
            (resources/'Info.plist').write_bytes(plistlib.dumps(info))
            if versioned:
                (framework/'Versions/Current').symlink_to('A')
                for name in ['IonDAV', 'Headers', 'Modules', 'Resources']:
                    (framework/name).symlink_to('Versions/Current/'+name)
            run(['codesign','--force','--sign',args.sign,framework])
            frameworks += ['-framework',framework]
        xc = dest/'IonDAV.xcframework'
        if xc.exists(): shutil.rmtree(xc)
        run(['xcodebuild','-create-xcframework',*frameworks,'-output',xc])
        run(['codesign','--force','--sign',args.sign,xc])
    (dest/'manifest.json').write_text(json.dumps({'zig_version':output(['zig','version']),'slices':receipts,'signing':args.sign,'scope':'linked libraries; app embedding and device execution are separate gates'},indent=2)+'\n')

if __name__=='__main__':main()
