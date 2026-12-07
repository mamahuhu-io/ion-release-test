#!/usr/bin/env python3
"""Loopback-only W3 integration server. All keys and credentials are public fixtures."""
import asyncio, asyncssh, json, pathlib, re, sys
out = pathlib.Path(sys.argv[1]).resolve(); out.mkdir(parents=True, exist_ok=True)
log = (out / 'server.jsonl').open('a', buffering=1)
def event(kind, **data): log.write(json.dumps({'kind':kind, **data},ensure_ascii=False)+'\n')
def host_key(name):
    path=out/name
    if path.exists(): return asyncssh.import_private_key(path.read_bytes())
    value=asyncssh.generate_private_key('ssh-ed25519'); path.write_bytes(value.export_private_key('pkcs8-pem')); return value
key = host_key('host-a.pem')
other = host_key('host-b.pem')
client = asyncssh.import_private_key((out/'client-encrypted.pem').read_bytes(),'fixture-key-password') if (out/'client-encrypted.pem').exists() else asyncssh.generate_private_key('ssh-ed25519')
(out/'client-encrypted.pem').write_bytes(client.export_private_key('pkcs8-pem',passphrase='fixture-key-password'))
(out/'client.pub').write_bytes(client.export_public_key())
servers = {}
current_key = key
class Server(asyncssh.SSHServer):
    def connection_made(self, conn): self.conn=conn
    def begin_auth(self, username): self.user=username; event('auth',user=username); return True
    def password_auth_supported(self): return self.user.startswith('fixture')
    def validate_password(self, username, password): return username.startswith('fixture') and password=='PUBLIC-SSH-FIXTURE'
    def public_key_auth_supported(self): return self.user in ('key','agent')
    def validate_public_key(self, username, public_key):
        if username=='agent':
            path=out/'windows-agent.pub'
            return path.exists() and public_key==asyncssh.import_public_key(path.read_bytes())
        return public_key==client.convert_to_public()
    def kbdint_auth_supported(self): return self.user=='kbd'
    def get_kbdint_challenge(self, username, lang, submethods): return ('Public fixture','Two prompts; no real OTP requested','', [('Fixture OTP',False),('Fixture PIN',False)])
    def validate_kbdint_response(self, username, responses): return responses==['123456','654321']
    def connection_requested(self, dest_host,dest_port,orig_host,orig_port):
        event('forward',host=dest_host,port=dest_port)
        return dest_host=='127.0.0.1' and dest_port in (22322,22323)
    def session_requested(self): return Session(self.user)
class Session(asyncssh.SSHServerSession):
    def __init__(self,user): self.user=user; self.pending=b''
    def connection_made(self, channel): self.channel=channel
    def pty_requested(self,term,size,modes): event('pty',user=self.user,term=term,cols=size[0],rows=size[1]); return True
    def shell_requested(self): return True
    def session_started(self): self.channel.write('\x1b[32mION_REMOTE_READY 中😀\x1b[0m\r\n\x1b[6n'.encode())
    def terminal_size_changed(self,width,height,pw,ph): event('resize',user=self.user,cols=width,rows=height); self.channel.write(f'RESIZE:{width}x{height}\r\n'.encode())
    def data_received(self,data,datatype):
        if b'\x1b[' in data and b'R' in data: event('vt-response',user=self.user)
        self.pending+=data
        self.pending=re.sub(rb"\x1b\[[0-9;]+R",b"",self.pending)
        while b'\r' in self.pending or b'\n' in self.pending:
            position=min(x for x in [self.pending.find(b'\r'),self.pending.find(b'\n')] if x>=0)
            command,self.pending=self.pending[:position],self.pending[position+1:]
            if command==b'drop': self.channel.get_connection().abort(); return
            if command==b'blackhole':
                transport=self.channel.get_connection()._transport
                transport.pause_reading(); asyncio.get_running_loop().call_later(15,transport.resume_reading); return
            if command==b'flood': self.channel.write((b'FLOOD-0123456789\r\n'*524288)+b'FLOOD_END\r\n'); continue
            if command.startswith(b'exit '): self.channel.exit(int(command.split()[1])); return
            if command==b'rotate-key': asyncio.create_task(rotate()); self.channel.exit(0); return
            self.channel.write(b'REPLY:'+command+b'\r\n')
async def start(port,hostkey,**kw):
    servers[port]=await asyncssh.create_server(Server,'127.0.0.1',port,server_host_keys=[hostkey],encoding=None,line_editor=False,**kw)
async def rotate():
    global current_key
    current_key = other if current_key is key else key
    servers[22322].close(); await servers[22322].wait_closed(); await start(22322,current_key); event('rotated')
async def main():
    await start(22322,key); await start(22323,other); await start(22326,key,kex_algs=['diffie-hellman-group14-sha1'])
    event('ready',asyncssh=asyncssh.__version__,host_a=key.get_fingerprint(),host_b=other.get_fingerprint())
    await asyncio.Event().wait()
asyncio.run(main())
