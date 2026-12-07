#!/usr/bin/env python3
"""Check P0 contract artifacts; does not pretend to run the P1 state machine.

Requires a previously built, checksum-verified libxml2 2.15.4 source/build pair.
No network or application launch. C ABI checks compile objects only, not a DLL.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / 'ion-core/tests/webdav'
TARGETS = ['aarch64-macos', 'x86_64-macos', 'aarch64-ios', 'aarch64-ios-simulator', 'x86_64-ios-simulator', 'aarch64-windows-gnu', 'x86_64-windows-gnu', 'aarch64-linux-android']


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--xml-source', type=Path, required=True)
    parser.add_argument('--xml-build', type=Path, required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    assert '2.15.4' in (args.xml_source / 'VERSION').read_text()
    policies = json.loads((DATA/'target-policy-v1.json').read_text())['cases']
    rows = json.loads((DATA/'targets-v1.json').read_text())
    assert [row['id'] for row in rows] == [policy['id'] for policy in policies]
    revisions = json.loads((DATA/'revisions-v1.json').read_text())
    traces=json.loads((DATA/'operation-traces-v1.json').read_text())['scenarios']
    assert len({x['id'] for x in traces})==len(traces)
    for scenario in traces:
        owned=set()
        for exchange in scenario['trace']:
            q,r=exchange['request'],exchange['response']
            method,path,headers=q['method'],q['path'],q['headers']
            assert path.startswith('$')
            if method=='PUT':
                assert ('If-Match' in headers) != ('If-None-Match' in headers)
                if 'If-None-Match' in headers: assert headers['If-None-Match']=='*'
                if r.get('status')==201 and path!='$vault':owned.add(path)
            if method=='MOVE':
                assert path in owned and headers['Overwrite']=='F'
                if r.get('status')==201:
                    owned.remove(path); owned.add(headers['Destination'])
            if method=='DELETE':
                assert path in owned and path not in ['$base','$container','$folder','$vault'] and 'If-Match' in headers
                if r.get('status')==204: owned.remove(path)
            if 'transport_error' in r and method in ['PUT','MOVE']:
                assert scenario['terminal']['write_uncertain']
        if scenario['terminal'].get('error') in ['unsafe_replace','unsafe_conditions','unsupported']:
            assert all(e['request']['path']!='$vault' for e in scenario['trace'])
    with tempfile.TemporaryDirectory(prefix='ion-webdav-p0-contract-') as temporary:
        work=Path(temporary)
        for target in TARGETS:
            for language,tool,std in [('c','cc','c11'),('c++','c++','c++17')]:
                subprocess.run(['zig',tool,'-target',target,'-ffreestanding','-x',language,'-std='+std,'-Wall','-Wextra','-Werror','-c','-I'+str(ROOT/'ion-core/include'),str(ROOT/'test/webdav/p0/abi-smoke.c'),'-o',str(work/'smoke.o')],check=True)
        (work/'module.modulemap').write_text('module IonDAV { header "'+str(ROOT/'ion-core/include/ion_webdav.h')+'" export * }')
        (work/'Import.swift').write_text('import IonDAV\nfunc typecheck(_ op: OpaquePointer?) { let _: UInt32 = ion_dav_cancel(op); let _ = ion_dav_options(); let _ = ion_dav_action(); let _ = ion_dav_response() }\n')
        subprocess.run(['swiftc','-typecheck','-I',str(work),str(work/'Import.swift')],check=True)
        executable=work/'xml-smoke'
        subprocess.run(['cc','-std=c11','-Wall','-Wextra','-Werror','-I'+str(args.xml_source/'include'),'-I'+str(args.xml_build),str(ROOT/'test/webdav/p0/xml-parser-smoke.c'),str(args.xml_build/'libxml2.a'),'-lpthread','-lm','-o',str(executable)],check=True)
        cases=json.loads((DATA/'collections-v1.json').read_text())['cases']
        # Only parser feasibility is evaluated here. DAV collection semantics
        # (href/root/status) will be implemented and tested by P1.
        selected={'normal':True,'namespace-prefix':True,'comment':True,'cdata':True,'doctype':False,'entity':False,'invalid-entity':False,'malformed':False,'utf16-declaration':False}
        for case in cases:
            if case['id'] in selected:
                xml=work/'input.xml';xml.write_text(case['xml'])
                result=subprocess.run([str(executable),str(xml)],capture_output=True)
                assert result.returncode in [0,1],(case['id'],result.stderr)
                assert (result.returncode==0)==selected[case['id']],case['id']
        extra=[('depth','<a>'*13+'</a>'*13,False),('size','<a>'+('x'*65536)+'</a>',False),('attributes','<a '+ ' '.join(f'x{i}="v"' for i in range(65))+'/>',False)]
        for name,text,expected in extra:
            xml=work/'input.xml';xml.write_text(text)
            result=subprocess.run([str(executable),str(xml)],capture_output=True)
            assert result.returncode in [0,1] and (result.returncode==0)==expected,name
    files=[ROOT/'ion-core/include/ion_webdav.h', ROOT/'test/webdav/p0/abi-smoke.c',ROOT/'test/webdav/p0/xml-parser-smoke.c',Path(__file__).resolve(),*[DATA/n for n in ['targets-v1.json','target-policy-v1.json','revisions-v1.json','operation-traces-v1.json','collections-v1.json']]]
    report={'result':'passed','abi_c_cpp_compile_targets':TARGETS,'abi_compile_count':len(TARGETS)*2,'swift_header_import':'passed','canonical_policy_cases':len(policies),'revision_contract_cases':len(revisions),'trace_structural_checks':len(traces),'collection_semantic_vectors_for_P1':len(cases),'xml_parser_smoke_checks':len(selected)+len(extra),'xml_version':'2.15.4','xml_archive_sha256_expected':'98087fd181d9070724f3fbc65c7377db03038eb92bd882374daff44940138821','xml_static_library_sha256':hashlib.sha256((args.xml_build/'libxml2.a').read_bytes()).hexdigest(),'xml_parser_source_sha256':hashlib.sha256((args.xml_source/'parser.c').read_bytes()).hexdigest(),'scope':'declarations compiled; no ABI runtime implementation, no P1 state machine/collection semantic execution, no network/device acceptance','sha256':{str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in files}}
    if args.report:
        args.report.parent.mkdir(parents=True,exist_ok=True)
        args.report.write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({k:v for k,v in report.items() if k!='sha256'},indent=2))


if __name__=='__main__':main()
