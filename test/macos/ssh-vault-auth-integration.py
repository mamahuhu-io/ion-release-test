#!/usr/bin/env python3
"""Local password/key-passphrase SSH acceptance; Paramiko is a fixture-only dependency.
Run with a Python containing paramiko==4.0.0 and pass the built Ion executable.
"""
import ast
import base64
from pathlib import Path
import socket
import select
import subprocess
import sys
import tempfile
import threading
import time
import paramiko
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

ROOT = Path(__file__).resolve().parents[2]
SSH = ROOT / 'macos/Sources/Features/SSH'
DAV_FRAMEWORKS = ROOT / "macos/build/WebDAV/macos"
helper = Path(sys.argv[1]).resolve()
assert helper.is_file()
tree = ast.parse((ROOT / 'test/macos/sftp-service-integration.py').read_text())
names = []
for node in ast.walk(tree):
    if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'sources' for t in node.targets):
        names.extend(ast.literal_eval(node.value.generators[0].iter))
with tempfile.TemporaryDirectory(prefix='ion-vault-auth-', dir='/tmp') as temporary:
    folder = Path(temporary)
    (folder / '.ssh').mkdir(mode=0o700)
    key = Ed25519PrivateKey.generate()
    (folder / "client 'key'").write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.OpenSSH,
                                                       serialization.BestAvailableEncryption(b'fixture-only-key-passphrase')))
    (folder / "client 'key'").chmod(0o600)
    public = key.public_key().public_bytes(serialization.Encoding.OpenSSH, serialization.PublicFormat.OpenSSH).decode().split()[1]
    server_key = paramiko.RSAKey.generate(2048)
    listener = socket.socket(); listener.bind(('127.0.0.1', 0)); listener.listen(8); listener.settimeout(1)
    port = listener.getsockname()[1]
    jump_listener = socket.socket(); jump_listener.bind(('127.0.0.1', 0)); jump_listener.listen(8); jump_listener.settimeout(1)
    jump_port = jump_listener.getsockname()[1]
    jump_passwords = []
    known = folder / 'known-hosts'
    known.write_text(''.join(f'[127.0.0.1]:{p} {server_key.get_name()} {server_key.get_base64()}\n' for p in [port, jump_port]))
    (folder / '.ssh/config').write_text(f'Host *\n StrictHostKeyChecking yes\n UserKnownHostsFile {known}\n')
    events = []; transports = []; stop = threading.Event()
    class Server(paramiko.ServerInterface):
        def __init__(self, jump=False): self.jump = jump; self.key_accepted = False; self.forward = {}
        def get_allowed_auths(self, username): return 'keyboard-interactive' if username == 'mfa' and self.key_accepted else 'password,publickey'
        def check_auth_password(self, username, password):
            if self.jump: jump_passwords.append(password)
            good = username == 'fixture' and password == ('fixture-only-jump' if self.jump else 'fixture-only-login')
            if good: events.append('password')
            return paramiko.AUTH_SUCCESSFUL if good else paramiko.AUTH_FAILED
        def check_auth_publickey(self, username, key):
            good = username in ['fixture', 'mfa'] and not self.jump and key.get_base64() == public
            if good:
                events.append('publickey'); self.key_accepted = True
                return paramiko.AUTH_PARTIALLY_SUCCESSFUL if username == 'mfa' else paramiko.AUTH_SUCCESSFUL
            return paramiko.AUTH_FAILED
        def check_auth_interactive(self, username, submethods):
            return paramiko.InteractiveQuery('MFA', 'Fixture verification', ('Verification code:', False))
        def check_auth_interactive_response(self, responses):
            if responses == ['123456']:
                events.append('keyboard-interactive'); return paramiko.AUTH_SUCCESSFUL
            return paramiko.AUTH_FAILED
        def check_channel_direct_tcpip_request(self, channel, origin, destination):
            if self.jump and destination == ('127.0.0.1', port):
                self.forward[channel] = destination; return paramiko.OPEN_SUCCEEDED
            return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
        def check_channel_request(self, kind, channel): return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
        def check_channel_pty_request(self, *args): return True
        def check_channel_shell_request(self, channel):
            def shell():
                try:
                    channel.send(b'controlled fixture\n')
                    while channel.recv(1024):
                        channel.send_exit_status(0); channel.close(); break
                except (OSError, EOFError): pass
            threading.Thread(target=shell, daemon=True).start()
            return True
    def relay(channel, destination):
        try:
            remote = socket.create_connection(destination, timeout=5)
            while not stop.is_set():
                ready, _, _ = select.select([channel, remote], [], [], 1)
                for readable in ready:
                    data = readable.recv(65536)
                    if not data: return
                    (remote if readable is channel else channel).sendall(data)
        except (OSError, EOFError): pass
        finally:
            channel.close()
            if 'remote' in locals(): remote.close()
    def handle(client, jump=False):
        transport = paramiko.Transport(client); transports.append(transport)
        transport.add_server_key(server_key)
        transport.set_subsystem_handler('sftp', paramiko.SFTPServer, paramiko.SFTPServerInterface)
        try:
            server = Server(jump)
            transport.start_server(server=server)
            channels = []
            while transport.is_active() and not stop.is_set():
                channel = transport.accept(.1)
                if channel:
                    channels.append(channel)
                    if channel.chanid in server.forward:
                        threading.Thread(target=relay, args=(channel, server.forward[channel.chanid]), daemon=True).start()
        except (OSError, EOFError, paramiko.SSHException): pass
        finally: transport.close()
    def serve(sock, jump=False):
        while not stop.is_set():
            try: client, _ = sock.accept()
            except socket.timeout: continue
            except OSError: break
            threading.Thread(target=handle, args=(client, jump), daemon=True).start()
    threading.Thread(target=serve, args=(listener,), daemon=True).start()
    threading.Thread(target=serve, args=(jump_listener, True), daemon=True).start()
    binary = folder / 'probe'
    try:
        subprocess.run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-F', str(DAV_FRAMEWORKS), '-framework', 'IonDAV',
             '-Xlinker', '-rpath', '-Xlinker', str(DAV_FRAMEWORKS), '-parse-as-library',
                        '-module-cache-path', '/tmp/ion-vault-auth-modules', *[str(SSH / n) for n in names],
                        str(ROOT / 'test/macos/ssh-vault-auth-probe.swift'), '-o', str(binary)], check=True)
        result = subprocess.run([str(binary), str(folder), str(port), str(helper), str(jump_port)], capture_output=True, text=True,
                                timeout=60, env={**__import__('os').environ, 'ION_SFTP_DIRECTORY_FOLLOW': '0'})
        print(result.stdout, end='')
        if result.returncode: print(result.stderr)
        result.check_returncode()
        assert 'password' in events and 'publickey' in events and 'keyboard-interactive' in events, events
        assert jump_passwords and set(jump_passwords) == {'fixture-only-jump'}, 'Target password leaked to jump host'
        print('REAL_PASSWORD_AND_ENCRYPTED_KEY_AUTH_PASSED')
    finally:
        stop.set(); listener.close(); jump_listener.close()
        for transport in transports: transport.close()
