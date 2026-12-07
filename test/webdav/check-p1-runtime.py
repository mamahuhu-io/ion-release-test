#!/usr/bin/env python3
"""Black-box C ABI replay against the actual shared library; no network."""
import argparse
import ctypes as C
import hashlib
import json
from pathlib import Path
import tempfile
import random

ROOT=Path(__file__).resolve().parents[2]
DATA=ROOT/'ion-core/tests/webdav'
class Bytes(C.Structure): _fields_=[('data',C.c_void_p),('length',C.c_uint64)]
class Range(C.Structure): _fields_=[('offset',C.c_uint64),('length',C.c_uint64)]
class Options(C.Structure): _fields_=[('struct_size',C.c_uint32),('abi_version',C.c_uint32),('kind',C.c_uint32),('reserved',C.c_uint32),('target_json',Bytes),('ciphertext',Bytes),('revision',Bytes),('nonce',C.c_ubyte*32),('started_ms',C.c_uint64)]
class Action(C.Structure): _fields_=[('struct_size',C.c_uint32),('abi_version',C.c_uint32),('kind',C.c_uint32),('method',C.c_uint32),('flags',C.c_uint32),('retry_after_seconds',C.c_uint32),('request_id',C.c_uint64),('deadline_ms',C.c_uint64),('response_limit',C.c_uint64),*[(key,Range) for key in ['url','headers_json','body','revision','error_code']]]
class Response(C.Structure): _fields_=[('struct_size',C.c_uint32),('abi_version',C.c_uint32),('status_code',C.c_uint32),('transport_error',C.c_uint32),('request_id',C.c_uint64),('now_ms',C.c_uint64),('headers_json',Bytes),('body',Bytes)]
METHOD={1:'PROPFIND',2:'MKCOL',3:'GET',4:'PUT',5:'MOVE',6:'DELETE',7:'LOCK',8:'UNLOCK'}
NONCE=bytes(range(32))
BASE='https://dav.example.test/dav/Backups/'
CONFIG={'version':1,'policy':'canonical-v1','profile_id':'79dc087b-1fa9-4ebb-a903-8a91a74d9025','directory':'/','provider':'io.mamahuhu.ion.sync.webdav','endpoint':BASE,'username':'user','namespace':'production','authentication':'password'}
def encoded(obj):return json.dumps(obj,ensure_ascii=False,separators=(',',':')).encode()
def binding(config):return hashlib.sha256(json.dumps({'namespace':config['namespace'],'url':config['endpoint'],'username':config['username']},ensure_ascii=False,sort_keys=True,separators=(',',':')).replace('/','\\/').encode()).hexdigest()
def revision(tag,config=CONFIG):return encoded({'version':1,'target':binding(config),'etag':tag})
def bytearg(data):
    buffer=C.create_string_buffer(data)
    return buffer,Bytes(C.cast(buffer,C.c_void_p),len(data))
def collection(url):
    from xml.sax.saxutils import escape
    return ('<d:multistatus xmlns:d="DAV:"><d:response><d:href>'+escape(url)+'</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>').encode()
class Client:
    def __init__(self,lib,kind=1,data=b'',rev=b'',config=CONFIG,nonce=NONCE):
        self.lib=lib;self.handle=C.c_void_p();self.now=100;self.config=config;self.nonce=nonce
        buffers=[bytearg(x) for x in [encoded(config),data,rev]]
        o=Options(C.sizeof(Options),2,kind,0,*[b[1] for b in buffers],(C.c_ubyte*32)(*nonce),self.now)
        assert lib.ion_dav_create(C.byref(o),C.byref(self.handle))==0
        self.paths={'$base':config['endpoint'],'$container':config['endpoint']+'IonVault/','$folder':config['endpoint']+'IonVault/'+config['namespace']+'/'}
        self.paths['$vault']=self.paths['$folder']+'personal-vault.enc'
        for name,part in [('$probe','probe'),('$move_source','move-source'),('$move_other','move-other'),('$move_dest','move-target'),('$upload','upload')]:self.paths[name]=self.paths['$folder']+'.ion-'+part+'-'+nonce.hex()
        self.bodies={'A':('ion-probe-'+nonce.hex()+'-0').encode(),'B':('ion-probe-'+nonce.hex()+'-1').encode(),'C':('ion-probe-'+nonce.hex()+'-2').encode()}
    def close(self):
        if self.handle:self.lib.ion_dav_destroy(self.handle);self.handle=C.c_void_p()
    def next(self,now=None):
        if now is not None:self.now=now
        a=Action();a.struct_size=C.sizeof(a);a.abi_version=2;required=C.c_uint64()
        rc=self.lib.ion_dav_next(self.handle,self.now,C.byref(a),None,0,C.byref(required));assert rc in (0,2),rc
        buffer=C.create_string_buffer(required.value)
        assert self.lib.ion_dav_next(self.handle,self.now,C.byref(a),buffer,len(buffer),C.byref(required))==0
        parts={}
        for key in ['url','headers_json','body','revision','error_code']:
            r=getattr(a,key);assert r.offset+r.length<=required.value
            parts[key]=buffer.raw[r.offset:r.offset+r.length]
        if a.kind==1:
            parts['method']=METHOD[a.method];parts['url']=parts['url'].decode();parts['headers']=dict(json.loads(parts['headers_json']))
            assert 'Authorization' not in parts['headers']
            assert a.deadline_ms<=305100 and a.deadline_ms>self.now
        return a,parts
    def supply(self,action,status=200,body=b'',headers=None,transport=0,request_id=None):
        hbuf,h=bytearg(encoded(list((headers or {}).items())) if isinstance(headers,dict) or headers is None else encoded(headers))
        bbuf,b=bytearg(body)
        self.now+=1
        response=Response(C.sizeof(Response),2,status,transport,action.request_id if request_id is None else request_id,self.now,h,b)
        return self.lib.ion_dav_supply(self.handle,C.byref(response))
    def expand_body(self,body):
        if body.startswith('$collection:'):return collection(self.paths[body.split(':',1)[1]])
        return self.bodies.get(body,body.encode())

TOKEN = "<opaquelocktoken:fixture>"
LOCK_BODY = '<d:lockinfo xmlns:d="DAV:"><d:lockscope><d:exclusive/></d:lockscope><d:locktype><d:write/></d:locktype></d:lockinfo>'
LOCK_REPLY = '<prop xmlns="DAV:"><lockdiscovery><activelock><lockscope><exclusive/></lockscope><locktype><write/></locktype><depth>infinity</depth><timeout>Infinite</timeout><locktoken><href>opaquelocktoken:fixture</href></locktoken></activelock></lockdiscovery></prop>'


def guarded_trace(scenario):
    """Keep the original conditional-write vectors and layer the v2 lock exchanges on them."""
    if scenario['kind'] == 'fetch':
        return scenario['trace']
    trace = []
    created_probe = False
    checked_write = False
    def exchange(method, path, status, body='', headers=None, response_body='', response_headers=None):
        return dict(request=dict(method=method,path=path,body=body,headers=headers or {}),
                    response=dict(status=status,body=response_body,headers=response_headers or {}))
    for row in scenario['trace']:
        q, r = row['request'], row['response']
        trace.append(row)
        if q['method']=='PROPFIND' and q['path']=='$folder' and r.get('status')==207:
            headers={'Depth':'infinity','Timeout':'Infinite'}
            trace.append(exchange('LOCK','$folder',200,LOCK_BODY,headers,LOCK_REPLY,{'Lock-Token':TOKEN}))
            trace.append(exchange('LOCK','$folder',423,LOCK_BODY,headers))
        if q['method']=='PUT' and q['path']=='$probe' and r.get('status')==201 and q['headers'].get('If-None-Match')=='*':
            created_probe=True
        if created_probe and not checked_write and q['method']=='GET' and q['path']=='$probe' and r.get('body')=='A':
            checked_write=True
            trace.append(exchange('PUT','$probe',423,'B',{'If-Match':r['headers']['ETag']}))
            trace.append(row)
    if not scenario['terminal'].get('write_uncertain'):
        trace.append(exchange('UNLOCK','$folder',204,headers={'Lock-Token':TOKEN}))
    return trace


def replay(lib,scenario):
    c=Client(lib,{'probe':1,'fetch':2,'save':3}[scenario['kind']],b'ciphertext' if scenario['kind']=='save' else b'',revision(scenario['revision']) if scenario['revision'] else b'')
    try:
        for i,exchange in enumerate(guarded_trace(scenario)):
            expected=exchange['request'];response=exchange['response']
            # A confirmed MOVE transfers ownership; never GET/DELETE the old
            # source later. P0's optional legacy cleanup GET is deliberately absent.
            if scenario['id']=='probe-safe-move-fallback' and expected['method']=='GET' and expected['path']=='$move_source' and response.get('status')==404 and i>20:continue
            a,q=c.next()
            assert a.kind==1,(scenario['id'],i,q)
            assert q['method']==expected['method'] and q['url']==c.paths[expected['path']],(scenario['id'],i,q,expected)
            if q['method'] not in ('PROPFIND',):assert q['body']==c.expand_body(expected['body']),(scenario['id'],i,'body')
            for k,v in expected['headers'].items():
                value=q['headers'].get(k)
                if v in ['"wrong"','"missing"']:assert value.startswith('"ion-missing-')
                else:assert value==c.paths.get(v,v),(scenario['id'],i,k,value,v)
            if q['method']=='PUT':assert ('If-Match' in q['headers']) != ('If-None-Match' in q['headers'])
            if q['method']=='DELETE':assert q['url']!=c.paths['$vault'] and '/.ion-' in q['url'] and 'If-Match' in q['headers']
            assert c.supply(a,status=response.get('status',0),body=c.expand_body(response.get('body','')),headers=response.get('headers',{}),transport=2 if response.get('transport_error')=='timeout' else 0)==0
        a,q=c.next();terminal=scenario['terminal']
        if 'error' in terminal:assert a.kind==3 and q['error_code'].decode()==terminal['error'],(scenario['id'],q)
        else:
            assert a.kind==2,(scenario['id'],q)
            if terminal.get('etag'):assert json.loads(q['revision'])['etag']==terminal['etag']
            if terminal.get('body'):assert q['body']==terminal['body'].encode()
        if terminal.get('write_uncertain'):assert a.flags&2
    finally:c.close()

class Server:
    def __init__(self, client, mode='normal', missing=False):
        self.paths=client.paths;self.mode=mode;self.objects={};self.version=0
        self.dirs={self.paths['$base']} if missing else {self.paths[k] for k in ['$base','$container','$folder']}
        self.requests=[]
        self.locked=False
    def handle(self,q):
        method,url,h=q['method'],q['url'],q['headers'];self.requests.append((method,url))
        old=self.objects.get(url)
        if method=='LOCK':
            assert url==self.paths['$folder']
            if self.mode=='no-lock':return 405,b'',{},0
            if self.locked and self.mode!='shared-lock':return 423,b'',{},0
            self.locked=True
            return 200,LOCK_REPLY.encode(),{'Lock-Token':TOKEN},0
        if method=='UNLOCK':
            assert self.locked and h['Lock-Token']==TOKEN
            self.locked=False
            return 204,b'',{},0
        if method in ('PUT','MOVE','DELETE') and self.mode!='ignored-lock':
            assert self.locked
            if h.get('If')!=f"<{self.paths['$folder']}> ({TOKEN})":return 423,b'',{},0
        if method=='PROPFIND':return (207,collection(url),{},0) if url in self.dirs else (404,b'',{},0)
        if method=='MKCOL':
            assert url in [self.paths['$container'],self.paths['$folder']]
            if self.mode!='mkdir-lies':self.dirs.add(url)
            return 201,b'',{},0
        if method=='GET':
            if old:return 200,old[0],{'ETag':old[1]},0
            return 404,b'',{},0
        if method=='PUT':
            assert ('If-Match' in h)!=('If-None-Match' in h)
            allowed=(old is None) if 'If-None-Match' in h else old is not None and old[1]==h['If-Match']
            if self.mode=='move-only' and 'If-None-Match' in h:allowed=True
            if not allowed:return 412,b'',{},0
            self.version+=1;tag='"v'+str(self.version)+'"';self.objects[url]=(q['body'],tag)
            if self.mode=='lost-response' and url==self.paths['$vault']:return 0,b'',{},2
            return (201 if old is None else 204),b'',{'ETag':tag},0
        if method=='MOVE':
            assert h['Overwrite']=='F' and old is not None
            dest=h['Destination']
            if dest in self.objects:return 412,b'',{},0
            self.objects[dest]=old;del self.objects[url];return 201,b'',{},0
        if method=='DELETE':
            assert '/.ion-' in url and url!=self.paths['$vault'] and 'If-Match' in h
            if self.mode=='cleanup-fails':return 503,b'',{},0
            if old is None:return 404,b'',{},0
            if old[1]!=h['If-Match']:return 412,b'',{},0
            del self.objects[url];return 204,b'',{},0
        raise AssertionError(method)

def finish(c,server):
    for _ in range(150):
        a,q=c.next()
        if a.kind!=1:return a,q
        assert c.supply(a,*server.handle(q))==0
    raise AssertionError('unbounded protocol loop')

def faults(lib):
    checks=0
    config = dict(CONFIG, endpoint='https://DAV.example.test:443/%64av', directory='/中文 space/a&b')
    resolved = dict(CONFIG, endpoint='https://dav.example.test/dav/%E4%B8%AD%E6%96%87%20space/a%26b/')
    with_target = Client(lib, 2, config=config)
    try:
        length = C.c_uint64()
        assert lib.ion_dav_target_info(with_target.handle, None, 0, C.byref(length)) == 2
        storage = C.create_string_buffer(length.value + 64)
        assert lib.ion_dav_target_info(with_target.handle, storage, len(storage) - 1, C.byref(length)) == 2
        assert lib.ion_dav_target_info(with_target.handle, storage, len(storage), C.byref(length)) == 0
        assert storage.raw[:length.value].decode() == resolved['endpoint']
        assert storage.raw[length.value:].decode() == binding(resolved)
        assert with_target.next()[1]['url'] == resolved['endpoint']
        checks += 1
    finally:
        with_target.close()
    # Missing directories, safe MOVE creation, and cleanup failure isolation.
    for mode,missing in [('normal',True),('move-only',False),('cleanup-fails',False),('mkdir-lies',True),('lost-response',False)]:
        c=Client(lib,3,b'payload');server=Server(c,mode,missing)
        try:
            a,q=finish(c,server)
            if mode=='mkdir-lies':assert a.kind==3 and q['error_code']==b'invalid' and len(server.requests)<10
            elif mode=='lost-response':
                assert a.kind==3 and q['error_code']==b'timeout' and a.flags&2 and a.flags&8 and server.locked
                # Resolve remote outcome by fetching; do not repeat the write.
                follow=Client(lib,2,nonce=bytes([9])*32)
                try:
                    before=sum(m in ['PUT','MOVE'] for m,_ in server.requests)
                    fa,fq=finish(follow,server);assert fa.kind==2 and fq['body']==b'payload'
                    assert sum(m in ['PUT','MOVE'] for m,_ in server.requests)==before
                finally:follow.close()
            else:
                assert a.kind==2 and server.objects[c.paths['$vault']][0]==b'payload'
                if mode=='cleanup-fails':assert a.flags&8
                else:assert len(server.objects)==1
            checks+=1
        finally:c.close()
    # Status, TLS/connection errors, duplicates and header injection.
    for status,headers,transport,error in [(401,{},0,b'authentication'),(403,{},0,b'permission'),(507,{},0,b'quota'),(302,{},0,b'unsupported'),(429,{'Retry-After':'17'},0,b'rate_limited'),(503,{},0,b'service_unavailable'),(0,{},1,b'offline'),(0,{},3,b'tls'),(0,{},4,b'cancelled'),(0,{},5,b'invalid'),(207,[['ETag','"a"'],['etag','"b"']],0,b'invalid'),(207,{'X':'a\r\nInjected: yes'},0,b'invalid')]:
        c=Client(lib,2)
        try:
            a,q=c.next();assert c.supply(a,status,collection(q['url']),headers,transport)==0
            a,q=c.next();assert a.kind==3 and q['error_code']==error
            if status==429:assert a.retry_after_seconds==17
            checks+=1
        finally:c.close()
    # Two independent operations race on the same revision: exactly one wins.
    one=Client(lib,3,b'first',revision('"v1"'),nonce=bytes([11])*32)
    two=Client(lib,3,b'second',revision('"v1"'),nonce=bytes([12])*32)
    server=Server(one);server.objects[one.paths['$vault']]=(b'original','"v1"');server.version=1
    try:
        for _ in range(100):
            a,q=one.next()
            assert a.kind==1
            if q['method']=='PUT' and q['url']==one.paths['$vault']:break
            assert one.supply(a,*server.handle(q))==0
        else:raise AssertionError('no conditional vault write')
        b,r=finish(two,server)
        assert b.kind==3 and r['error_code']==b'write_locked' and not (b.flags&18)
        assert one.supply(a,*server.handle(q))==0
        a,q=finish(one,server)
        assert a.kind==2 and not server.locked and server.objects[one.paths['$vault']][0]==b'first'
        stale=Client(lib,3,b'second',revision('"v1"'),nonce=bytes([13])*32)
        try:
            a,q=finish(stale,server)
            assert a.kind==3 and q['error_code']==b'remote_changed' and not server.locked
        finally:stale.close()
        checks+=2
    finally:one.close();two.close()
    for mode in ['no-lock','shared-lock','ignored-lock']:
        c=Client(lib,3,b'payload');server=Server(c,mode)
        try:
            a,q=finish(c,server)
            assert a.kind==3 and q['error_code']==b'unsafe_conditions'
            assert ('PUT',c.paths['$vault']) not in server.requests
            checks+=1
        finally:c.close()
    # Idempotent next, invalid sequence, cancellation and time boundaries.
    for mode in ['sequence','cancel','timeout','clock-backwards','small-buffer','cleanup-deadline','late-response']:
        c=Client(lib,1)
        try:
            a,q=c.next();b,r=c.next();assert a.request_id==b.request_id and q==r
            if mode=='sequence':
                assert c.supply(a,207,collection(q['url']),request_id=a.request_id+1)==5
                assert c.supply(a,207,collection(q['url']))==0
                assert c.supply(a,207,collection(q['url']))==5
            elif mode=='cancel':
                assert lib.ion_dav_cancel(c.handle)==0 and lib.ion_dav_cancel(c.handle)==0
                assert c.supply(a,207,collection(q['url']))==5
                b,r=c.next();assert b.kind==3 and r['error_code']==b'cancelled'
            elif mode=='late-response':
                c.now=a.deadline_ms
                assert c.supply(a,207,collection(q['url']))==5
                b,r=c.next();assert b.kind==3 and r['error_code']==b'timeout'
            elif mode=='timeout':
                b,r=c.next(a.deadline_ms);assert b.kind==3 and r['error_code']==b'timeout'
            elif mode=='clock-backwards':
                required=C.c_uint64();b=Action();b.struct_size=C.sizeof(b);b.abi_version=2
                assert lib.ion_dav_next(c.handle,99,C.byref(b),None,0,C.byref(required))==5
            elif mode=='small-buffer':
                required=C.c_uint64();b=Action();b.struct_size=C.sizeof(b);b.abi_version=2;buffer=C.create_string_buffer(b'unchanged')
                assert lib.ion_dav_next(c.handle,c.now,C.byref(b),buffer,1,C.byref(required))==2
                assert buffer.value==b'unchanged'
            else:
                server=Server(c)
                for _ in range(100):
                    a,q=c.next()
                    if a.flags&4:break
                    assert c.supply(a,*server.handle(q))==0
                b,r=c.next(300100);assert r['method']=='UNLOCK' and b.flags&8
                assert c.supply(b,*server.handle(r))==0
                b,r=c.next();assert b.kind==2 and b.flags&8
            checks+=1
        finally:c.close()
    # Cancel after a vault PUT was issued: retain possible-commit semantics.
    c=Client(lib,3,b'payload');server=Server(c)
    try:
        for _ in range(100):
            a,q=c.next()
            if q.get('method')=='PUT' and q['url']==c.paths['$vault']:break
            assert c.supply(a,*server.handle(q))==0
        lib.ion_dav_cancel(c.handle);a,q=c.next();assert a.kind==3 and a.flags&26==26 and server.locked
        checks+=1
    finally:c.close()
    # Null/version/size/overflow validation without dereferencing bad pointers.
    required=C.c_uint64();a=Action();a.struct_size=C.sizeof(a);a.abi_version=2
    assert lib.ion_dav_next(None,0,C.byref(a),None,0,C.byref(required))==1
    out=C.c_void_p();o=Options();o.struct_size=C.sizeof(o);o.abi_version=1
    assert lib.ion_dav_create(C.byref(o),C.byref(out))==3 and not out
    o.abi_version=2;o.target_json=Bytes(None,2**64-1)
    assert lib.ion_dav_create(C.byref(o),C.byref(out))==1 and not out
    checks+=3
    # Bounded invalid JSON, duplicate keys, malformed UTF-8 and nested inputs.
    for payload in [b'{"version":1,"version":1}',b'['*1000+b']'*1000,b'\xff',b'{}',b'x'*262145]:
        buf,view=bytearg(payload);o=Options(C.sizeof(Options),2,1,0,view,Bytes(),Bytes(),(C.c_ubyte*32)(*NONCE),0)
        assert lib.ion_dav_create(C.byref(o),C.byref(out))==1 and not out
        checks+=1
    return checks

def parser_mutations(lib):
    randomizer=random.Random(29101);checks=0
    normal=collection(BASE)
    for _ in range(256):
        sample=bytearray(normal)
        for _ in range(randomizer.randrange(1,8)):
            if sample:sample[randomizer.randrange(len(sample))]=randomizer.randrange(256)
        c=Client(lib,2)
        try:
            a,q=c.next();assert c.supply(a,207,bytes(sample))==0
            a,q=c.next();assert a.kind in (1,3)
            if a.kind==1:assert q['method']=='PROPFIND' and q['url']==c.paths['$container']
            else:assert q['error_code']==b'unsupported'
            checks+=1
        finally:c.close()
    for text in [b'<x>'*13+b'</x>'*13,b'<a>'+b'x'*65536+b'</a>',b'<?xml version="1.0" encoding="ISO-8859-1"?>'+normal,b'<!DOCTYPE x [<!ENTITY bomb "xxxxxxxx">]>'+normal]:
        c=Client(lib,2)
        try:
            a,q=c.next();assert c.supply(a,207,text)==0
            a,q=c.next();assert a.kind==3
            checks+=1
        finally:c.close()
    # Entity decoding in a legal href must not be confused with a query.
    c=Client(lib,2,config=dict(CONFIG,endpoint='https://dav.example.test/a%26b/'))
    try:
        a,q=c.next();assert c.supply(a,207,collection(q['url']))==0
        a,q=c.next();assert a.kind==1 and q['method']=='PROPFIND';checks+=1
    finally:c.close()
    return checks

def main():
    parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('library',type=Path);parser.add_argument('--report',type=Path);args=parser.parse_args()
    lib=C.CDLL(str(args.library.resolve()))
    lib.ion_dav_create.argtypes=[C.POINTER(Options),C.POINTER(C.c_void_p)]
    lib.ion_dav_target_info.argtypes=[C.c_void_p,C.c_void_p,C.c_uint64,C.POINTER(C.c_uint64)]
    lib.ion_dav_next.argtypes=[C.c_void_p,C.c_uint64,C.POINTER(Action),C.c_void_p,C.c_uint64,C.POINTER(C.c_uint64)]
    lib.ion_dav_supply.argtypes=[C.c_void_p,C.POINTER(Response)]
    lib.ion_dav_cancel.argtypes=[C.c_void_p];lib.ion_dav_destroy.argtypes=[C.c_void_p];lib.ion_dav_destroy.restype=None
    assert lib.ion_dav_abi_version()==2
    scenarios=json.loads((DATA/'operation-traces-v1.json').read_text())['scenarios']
    for s in scenarios:replay(lib,s);print('PASS replay',s['id'],flush=True)
    cases=json.loads((DATA/'collections-v1.json').read_text())['cases']
    for case in cases:
        c=Client(lib,2,config=dict(CONFIG,endpoint=case['url']))
        try:
            a,q=c.next();assert c.supply(a,207,case['xml'].encode())==0
            a,q=c.next();assert (a.kind==1)==case['valid'],(case['id'],a.kind,q)
        finally:c.close()
    print('PASS collection vectors',len(cases),flush=True)
    fault_count=faults(lib);print('PASS ABI/server fault checks',fault_count,flush=True)
    mutation_count=parser_mutations(lib);print('PASS parser mutations/bounds',mutation_count,flush=True)
    report={'parser_mutations_and_bounds':mutation_count,'fault_checks':fault_count,'protocol_replays':len(scenarios),'collection_vectors':len(cases),'library_sha256':hashlib.sha256(args.library.read_bytes()).hexdigest(),'scope':'actual C ABI via ctypes and deterministic simulated HTTP; no native network/device acceptance'}
    paths = sorted((ROOT/'ion-core/src/webdav').glob('*')) + sorted(DATA.glob('*.json')) + [ROOT/'ion-core/include/ion_webdav.h', Path(__file__).resolve()]
    report['source_sha256'] = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths if p.is_file()}
    if args.report:args.report.write_text(json.dumps(report,indent=2)+'\n')
if __name__=='__main__':main()
