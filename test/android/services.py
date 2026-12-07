#!/usr/bin/env python3
"""Loopback-only synthetic SSH and TLS DAV for Android instrumentation.
Requires paramiko; no user SSH keys, credentials or remote servers are accessed.
"""
import importlib.util
import json
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ed25519, ec
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
import paramiko

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / '.build/android/qa-services'
OUT.mkdir(parents=True, exist_ok=True)
# Match the emulator's host-loopback address, trusted only by the test client.
subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-keyout',str(OUT/'tls-key.pem'),'-out',str(OUT/'tls-cert.pem'),'-days','2','-subj','/CN=Ion Android QA','-addext','subjectAltName=IP:10.0.2.2,IP:127.0.0.1,DNS:localhost'],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
subprocess.run(['openssl','x509','-in',str(OUT/'tls-cert.pem'),'-outform','DER','-out',str(OUT/'tls-cert.der')],check=True)
server_key = paramiko.RSAKey.generate(2048)
client_key = paramiko.RSAKey.generate(2048)
client_key.write_private_key_file(str(OUT/'ssh-test-key.pem'))
accepted_keys = [client_key.asbytes()]
for name, key in [('ed25519', ed25519.Ed25519PrivateKey.generate()), ('ecdsa', ec.generate_private_key(ec.SECP256R1()))]:
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
                            serialization.BestAvailableEncryption(b'key-fixture-passphrase'))
    path = OUT / ('ssh-test-' + name + '.pem')
    path.write_bytes(pem)
    public = paramiko.PKey.from_path(path, password=b'key-fixture-passphrase')
    accepted_keys.append(public.asbytes())
# Use the existing protocol fixture without changing its normal TLS rejection test.
spec=importlib.util.spec_from_file_location('ion_dav_fixture',ROOT/'test/webdav/fixtures/server.py')
dav=importlib.util.module_from_spec(spec);spec.loader.exec_module(dav)
http=dav.ThreadingHTTPServer(('127.0.0.1',28443),dav.Handler)
ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER);ctx.load_cert_chain(OUT/'tls-cert.pem',OUT/'tls-key.pem')
http.socket=ctx.wrap_socket(http.socket,server_side=True)
threading.Thread(target=http.serve_forever,daemon=True).start()
listener=socket.socket();listener.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);listener.bind(('127.0.0.1',28222));listener.listen(8)
class Server(paramiko.ServerInterface):
    def get_allowed_auths(self,username):return 'password,publickey'
    def check_auth_password(self,username,password):return paramiko.AUTH_SUCCESSFUL if username=='ion-fixture' and password=='android-test-only' else paramiko.AUTH_FAILED
    def check_auth_publickey(self,username,key):return paramiko.AUTH_SUCCESSFUL if username=='ion-fixture' and key.asbytes() in accepted_keys else paramiko.AUTH_FAILED
    def check_channel_request(self,kind,chanid):return paramiko.OPEN_SUCCEEDED if kind=='session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
    def check_channel_pty_request(self,*args):return True
    def check_channel_shell_request(self,channel):return True
    def check_channel_window_change_request(self,*args):return True

def ssh_connection(sock):
    transport=paramiko.Transport(sock);transport.add_server_key(server_key)
    try:
        transport.start_server(server=Server());channel=transport.accept(30)
        if channel is None:return
        time.sleep(.2);channel.sendall(b'\x1b[32mION_ANDROID_SSH_READY\x1b[0m\r\n'+ '中文终端测试\r\n'.encode())
        while transport.is_active():
            data=channel.recv(32768)
            if not data:break
            channel.sendall(data)
    except Exception:pass
    finally:transport.close()
def accept():
    while True:
        try: sock,_=listener.accept()
        except OSError: return
        threading.Thread(target=ssh_connection,args=(sock,),daemon=True).start()
threading.Thread(target=accept,daemon=True).start()
print(json.dumps({'ssh':28222,'https':28443,'assets':str(OUT)}),flush=True)
def stop(*_):http.shutdown();listener.close();sys.exit(0)
signal.signal(signal.SIGTERM,stop)
while True:time.sleep(60)
