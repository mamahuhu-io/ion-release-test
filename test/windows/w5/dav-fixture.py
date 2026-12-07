#!/usr/bin/env python3
"""Reuse Apple's actual DAV fault fixture on fixed loopback ports. RESET clears
only this process's synthetic in-memory objects between sequential architectures.
No disk/server accounts, trust store or real vault are accessed.
"""
import importlib.util,pathlib,threading,json,signal,time,ssl,tempfile,subprocess
from http.server import ThreadingHTTPServer
root=pathlib.Path(__file__).resolve().parents[3]
spec=importlib.util.spec_from_file_location('dav_fixture',root/'test/webdav/fixtures/server.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class Handler(m.Handler):
 def do_RESET(self):
  if self.headers.get('Authorization')!=m.AUTH:self.reply(401);return
  with m.lock:m.files.clear();m.directories.clear();m.write_locks.clear();m.dropped_writes.clear();m.armed.clear();m.methods.clear();m.counter=0
  self.reply(204)
certdir=tempfile.TemporaryDirectory(prefix='ion-w5-tls-');cert=pathlib.Path(certdir.name)
subprocess.run(['/usr/bin/openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',str(cert/'key.pem'),'-out',str(cert/'cert.pem'),'-days','1','-subj','/CN=localhost'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
srv=ThreadingHTTPServer(('127.0.0.1',58956),Handler)
tls=ThreadingHTTPServer(('127.0.0.1',58957),Handler)
context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);context.load_cert_chain(cert/'cert.pem',cert/'key.pem');tls.socket=context.wrap_socket(tls.socket,server_side=True)
threading.Thread(target=tls.serve_forever,daemon=True).start()
signal.signal(signal.SIGINT,lambda *_:exit(0));signal.signal(signal.SIGTERM,lambda *_:exit(0))
print(json.dumps({'http':58956}),flush=True)
try:srv.serve_forever()
finally:srv.server_close();tls.server_close();certdir.cleanup()
