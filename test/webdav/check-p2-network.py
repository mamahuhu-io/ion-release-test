#!/usr/bin/env python3
"""Run real loopback HTTPS through production URLSession/HttpClient adapters.
Only test executables trust the ephemeral CA; no system trust store is changed.
"""
import argparse
import base64
import hashlib
import http.server
import importlib.util
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import tempfile
import threading
import time

ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('p1', ROOT/'test/webdav/check-p1-runtime.py')
p1=importlib.util.module_from_spec(spec);spec.loader.exec_module(p1)
SCENARIOS=json.loads((p1.DATA/'operation-traces-v1.json').read_text())['scenarios']

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*args):pass
    def do_PROPFIND(self):self.exchange()
    def do_GET(self):self.exchange()
    def do_PUT(self):self.exchange()
    def do_DELETE(self):self.exchange()
    def do_MKCOL(self):self.exchange()
    def do_MOVE(self):self.exchange()
    def do_LOCK(self):self.exchange()
    def do_UNLOCK(self):self.exchange()
    def exchange(self):
        try:
            ident=self.path.split('/')[1]
            state=self.server.states[ident]
            state['requests']+=1
            assert self.headers.get('Authorization')=='Basic '+base64.b64encode(b'user:test-only\n' if ident=='credentials' else b'user:test-only').decode()
            assert self.headers.get('Accept-Encoding')=='identity'
            content=self.rfile.read(int(self.headers.get('Content-Length','0')))
            if ident.startswith('bench-'):
                if self.command=='PROPFIND':return self.reply(207,p1.collection(self.server.origin+self.path))
                data=b'x'*int(ident.split('-')[1])
                if self.server.chunked_benchmark:return self.chunked(data,status=200,headers={'ETag':'"bench"'})
                return self.reply(200,data,{'ETag':'"bench"'})
            if ident=='cancel':time.sleep(2);return self.reply(200,b'')
            if ident=='redirect':return self.reply(302,b'',{'Location':self.server.origin+'/leaked/'})
            if ident=='limit':return self.reply(207,b'x'*65537)
            if ident=='chunk-limit':return self.chunked(b'x'*65537)
            if ident=='auth':return self.reply(401,b'',{'WWW-Authenticate':'Basic realm="test"'})
            if ident=='compressed':return self.reply(207,b'no compressed body',{'Content-Encoding':'gzip'})
            nonce=re.search(r'\.ion-[a-z-]+-([0-9a-f]{64})',self.path)
            if nonce:state['nonce']=nonce.group(1)
            base=self.server.origin+'/'+ident+'/dav/Backups/'
            paths={'$base':base,'$container':base+'IonVault/','$folder':base+'IonVault/production/'}
            paths['$vault']=paths['$folder']+'personal-vault.enc'
            for key,part in [('$probe','probe'),('$move_source','move-source'),('$move_other','move-other'),('$move_dest','move-target'),('$upload','upload')]:
                paths[key]=paths['$folder']+'.ion-'+part+'-'+state.get('nonce','')
            def body(value):
                if value.startswith('$collection:'):return p1.collection(paths[value.split(':',1)[1]])
                if value in ['A','B','C']:return ('ion-probe-'+state['nonce']+'-'+str(['A','B','C'].index(value))).encode()
                return value.encode()
            exchange=state['trace'][state['cursor']]
            state['cursor']+=1
            expected,response=exchange['request'],exchange['response']
            assert self.command==expected['method'],(ident,self.command,expected)
            assert self.server.origin+self.path==paths[expected['path']],(ident,self.path,expected)
            if self.command!='PROPFIND':assert content==body(expected['body'])
            for key,value in expected['headers'].items():
                if value in paths:value=paths[value]
                if value in ['"missing"','"wrong"']:
                    assert self.headers.get(key) in ['"ion-missing-'+state['nonce']+'-0"','"ion-missing-'+state['nonce']+'-1"']
                    continue
                assert self.headers.get(key)==value,(ident,key,self.headers.get(key),value)
            if response.get('transport_error')=='timeout':
                time.sleep(31)
                return
            headers=response.get('headers',{})
            if ident=='duplicate' and self.command=='GET':headers=[('ETag','"v"'),('ETag','"evil"')]
            self.reply(response['status'],body(response.get('body','')),headers)
        except (BrokenPipeError,ConnectionResetError,ssl.SSLError):pass
        except Exception as error:
            self.server.errors.append(repr(error))
            self.reply(500,b'')
    def reply(self,status,data,headers=None):
        self.send_response(status)
        for k,v in (headers.items() if isinstance(headers,dict) else headers or []):self.send_header(k,v)
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        view=memoryview(data)
        for pos in range(0,len(view),65536):self.wfile.write(view[pos:pos+65536])
    def chunked(self,data,status=207,headers=None):
        self.send_response(status)
        for key,value in (headers or {}).items():self.send_header(key,value)
        self.send_header('Transfer-Encoding','chunked');self.end_headers()
        for pos in range(0,len(data),8192):
            chunk=data[pos:pos+8192];self.wfile.write(f'{len(chunk):x}\r\n'.encode()+chunk+b'\r\n')
        self.wfile.write(b'0\r\n\r\n')

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--swift',type=Path)
    parser.add_argument('--dotnet',type=Path)
    parser.add_argument('--native-command',type=Path,help='Self-contained C# executable (Windows)')
    parser.add_argument('--certificate-directory',type=Path,help='Pre-generated test-only cert.pem, key.pem and cert.der')
    parser.add_argument('--library',required=True,type=Path)
    parser.add_argument('--report',type=Path)
    parser.add_argument('--benchmark',action='store_true')
    parser.add_argument('--memory',action='store_true')
    parser.add_argument('--repeat',type=int,default=20)
    parser.add_argument('--rss-budget-mib',type=int)
    parser.add_argument('--incremental-rss',action='store_true',help='Check the Windows native process peak minus its pre-operation working set')
    parser.add_argument('--chunked-benchmark',action='store_true')
    parser.add_argument('--language',choices=['both','swift','csharp'],default='both')
    parser.add_argument('--size',type=int,choices=[65536,1048576,33554432])
    parser.add_argument('--simulator',help='Run only Swift inside this booted simulator')
    args=parser.parse_args()
    if args.repeat < 1:parser.error("--repeat must be positive")
    if args.incremental_rss and not (args.native_command and args.rss_budget_mib):parser.error("--incremental-rss requires --native-command and --rss-budget-mib")
    if args.native_command and (args.simulator or args.language=='swift'):parser.error("--native-command requires C# without --simulator")
    run_swift = bool(args.simulator) or args.language != 'csharp'
    run_csharp = not args.simulator and args.language != 'swift'
    if not args.native_command:
        if run_swift and args.swift is None:
            parser.error("Swift checks require --swift")
        if run_csharp and args.dotnet is None:
            parser.error("C# checks require --dotnet or --native-command")
    with tempfile.TemporaryDirectory(prefix='ion-dav-p2-') as temporary:
        folder=Path(temporary)
        if args.certificate_directory:
            for name in ['cert.pem','key.pem','cert.der']:(folder/name).write_bytes((args.certificate_directory/name).read_bytes())
        else:
            (folder/'openssl.cnf').write_text('[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=localhost\n[ext]\nsubjectAltName=DNS:localhost\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyEncipherment,keyCertSign\nextendedKeyUsage=serverAuth\n')
            subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',str(folder/'key.pem'),'-out',str(folder/'cert.pem'),'-days','1','-config',str(folder/'openssl.cnf')],check=True,capture_output=True)
            subprocess.run(['openssl','x509','-in',str(folder/'cert.pem'),'-outform','DER','-out',str(folder/'cert.der')],check=True)
        server=http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler)
        server.daemon_threads=True
        server.chunked_benchmark=args.chunked_benchmark
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(folder/'cert.pem',folder/'key.pem')
        # Let each request thread perform TLS I/O. A stalled handshake must not
        # block the server's accept loop or prevent shutdown after a timeout.
        server.socket=context.wrap_socket(server.socket,server_side=True,do_handshake_on_connect=False)
        server.origin=f'https://localhost:{server.server_port}'
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        binary=ROOT/'test/webdav/native/bin/Debug/net10.0'
        if run_csharp:
            destination = (args.native_command.parent / 'ion-webdav.dll'
                           if args.native_command else binary / 'libion-webdav.dylib')
            contents = args.library.read_bytes()
            if not destination.exists() or destination.read_bytes() != contents:
                temporary_library = destination.with_suffix(destination.suffix + '.tmp')
                temporary_library.write_bytes(contents)
                temporary_library.replace(destination)
        all_results={}
        try:
            commands = [('swift-simulator',['xcrun','simctl','spawn',args.simulator,args.swift])] if args.simulator else [('swift',[args.swift]),('csharp',[args.dotnet,binary/'NetworkChecks.dll'])]
            if args.native_command:commands=[('csharp',[args.native_command])]
            if not args.simulator and args.language!='both':commands=[x for x in commands if x[0]==args.language]
            for language,command in commands:
                server.states={};server.errors=[];tasks=[]
                for scenario in SCENARIOS:
                    ident=scenario['id']
                    trace=[x for i,x in enumerate(p1.guarded_trace(scenario)) if not (ident=='probe-safe-move-fallback' and i>20 and x['request']['path']=='$move_source' and x['request']['method']=='GET' and x['response'].get('status')==404)]
                    server.states[ident]={'trace':trace,'cursor':0,'requests':0}
                    config=dict(p1.CONFIG,endpoint=server.origin+'/'+ident+'/dav/Backups/')
                    tasks.append({'id':ident,'target':config,'kind':{'probe':1,'fetch':2,'save':3}[scenario['kind']],
                                  'revision':p1.revision(scenario['revision'],config).decode() if scenario['revision'] else ''})
                for ident in ['redirect','limit','chunk-limit','auth','compressed','cancel','duplicate','untrusted','credentials']:
                    server.states[ident]={'cursor':0,'requests':0,'trace':SCENARIOS[0]['trace']}
                    tasks.append({'id':ident,'target':dict(p1.CONFIG,endpoint=server.origin+'/'+ident+'/dav/Backups/'),'kind':2,'revision':'','cancel':ident=='cancel'})
                    if ident=='credentials':tasks[-1]['password']='test-only\n'
                    if ident=='untrusted':tasks[-1]['target']['endpoint']=tasks[-1]['target']['endpoint'].replace('localhost','127.0.0.1')
                if args.benchmark or args.memory:
                    tasks=[]
                    for size in ([33554432] if args.memory else [args.size] if args.size else [65536,1048576,33554432]):
                        for repeat in range(1 if args.memory else args.repeat):
                            ident=f'bench-{size}-{repeat}'
                            server.states[ident]={'cursor':0,'requests':0}
                            tasks.append({'id':ident,'target':dict(p1.CONFIG,endpoint=server.origin+'/'+ident+'/dav/Backups/'),
                                          'kind':2,'revision':'','benchmark':True})

                path=folder/'tasks.json';path.write_text(json.dumps(tasks))
                env=dict(os.environ,ION_DAV_TEST_CA=str(folder/'cert.der'),SIMCTL_CHILD_ION_DAV_TEST_CA=str(folder/'cert.der'))
                timing=[] if os.name=='nt' else ['/usr/bin/time','-l']
                result=subprocess.run(timing+[str(x) for x in command]+[str(path)],capture_output=True,text=True,env=env,timeout=180)
                assert result.returncode==0,(language,result.stderr,result.stdout)
                if result.stderr:print(result.stderr,flush=True)
                results=json.loads(result.stdout)
                assert sorted(row['id'] for row in results)==sorted(task['id'] for task in tasks)
                assert not server.errors,(language,server.errors)
                for row in results:
                    ident=row['id'];state=server.states[ident]
                    scenario=next((s for s in SCENARIOS if s['id']==ident),None)
                    if ident.startswith('bench-'):
                        assert not row['error'] and row['body_bytes']==int(ident.split('-')[1]) and state['requests']==4,(language,row,state)
                    elif ident=='credentials':
                        assert not row['error'] and row['body_bytes']==10 and state['requests']==4
                    elif scenario:
                        expected=scenario['terminal']
                        assert row['error']==expected.get('error',''),(language,row,expected)
                        assert state['cursor']==len(state['trace']),(language,ident,state)
                        if expected.get('write_uncertain'):assert row['flags']&2
                        if expected.get('etag'):assert json.loads(row['revision'])['etag']==expected['etag']
                        if expected.get('body'):assert base64.b64decode(row['body'])==expected['body'].encode()
                    else:
                        assert row['error'],(language,row)
                        if ident=='cancel':assert row['error']=='cancelled'
                        if ident=='auth':assert row['error']=='authentication' and state['requests']==1,(language,row,state)
                        if ident=='redirect':assert state['requests']==1
                        if ident=='untrusted':assert row['error']=='tls' and state['requests']==0
                    row['requests']=state['requests']
                peak=re.search(r'process_peak_rss_bytes=([1-9]\d*)',result.stderr) or (None if args.simulator else re.search(r'(\d+)\s+maximum resident set size',result.stderr))
                peak_bytes=int(peak.group(1)) if peak else None
                baseline=re.search(r'process_baseline_rss_bytes=(\d+)',result.stderr)
                baseline_bytes=int(baseline.group(1)) if baseline else None
                increment=None
                if baseline_bytes is not None and peak_bytes is not None:
                    assert 0 < baseline_bytes <= peak_bytes, (language, baseline_bytes, peak_bytes)
                    increment=peak_bytes-baseline_bytes
                if args.rss_budget_mib:
                    measured=increment if args.incremental_rss else peak_bytes
                    assert measured is not None and measured <= args.rss_budget_mib*1024*1024, (language, 'RSS budget exceeded', measured)
                retained=re.search(r'retained_(?:malloc|managed)_bytes=(\d+)',result.stderr)
                all_results[language]={'scenarios':results,'process_peak_rss_bytes':peak_bytes,'retained_allocator_bytes_after_run':int(retained.group(1)) if retained else None}
                if increment is not None:
                    all_results[language].update(process_baseline_rss_bytes=baseline_bytes,peak_rss_increment_bytes=increment)
                runtime=re.search(r'^runtime=(.+)$',result.stderr,re.MULTILINE)
                if runtime:all_results[language]['runtime_identifier']=runtime.group(1).strip()
                print('PASS',language,len(results),'real HTTPS scenarios',flush=True)
        finally:server.shutdown();server.server_close()
        report={'scope':('iOS simulator real loopback HTTPS' if args.simulator else 'Windows real loopback HTTPS' if os.name=='nt' else 'macOS real loopback HTTPS')+'; actual production adapters with test-only ephemeral CA; not iPhone hardware or production-service acceptance',
                'results':all_results,'library_sha256':hashlib.sha256(args.library.read_bytes()).hexdigest()}
        if args.report:args.report.write_text(json.dumps(report,indent=2)+'\n')
if __name__=='__main__':main()
