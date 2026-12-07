#!/usr/bin/env python3
"""Ion DAV fixture v1, Python stdlib ThreadingHTTPServer; loopback, synthetic bytes only.
No system trust changes. Self-signed TLS exists solely to assert production rejection.
"""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import hashlib
from pathlib import Path
import ssl
import signal
import subprocess
import tempfile
import threading
import time
from uuid import uuid4
from urllib.parse import unquote, urlsplit
from xml.sax.saxutils import escape

lock = threading.RLock()
files = {}
directories = set()
write_locks = {}
dropped_writes = set()
armed = set()
counter = 0
methods = []
AUTH = 'Basic ' + base64.b64encode(b'fixture:synthetic-password').decode()


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def reply(self, code, body=b'', headers=None):
        self.send_response(code)
        self.send_header('Content-Length', str(len(body)))
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def dispatch(self):
        global counter
        path = unquote(self.path)
        mode = path.strip('/').split('/')[0]
        body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        if self.headers.get('Authorization') != AUTH:
            self.reply(401)
            return
        with lock:
            methods.append((self.command, path))
        if mode == 'delay':
            time.sleep(2)
        if mode == 'drop':
            self.close_connection = True
            self.connection.close()
            return
        if mode == 'redirect':
            self.reply(302, headers={'Location': 'https://elsewhere.invalid/secret'})
            return
        status = {'forbidden': 403, 'unauthorized': 401, 'quota': 507,
                  'limited': 429, 'unavailable': 503}.get(mode)
        if status:
            self.reply(status, headers={'Retry-After': '7'})
            return
        with lock:
            root = '/' + mode + '/'
            directories.add(root)
            if mode.endswith('-after-create'):
                mode = mode.removesuffix('-after-create') if root in armed else 'nutstore'
                if self.command == 'REPORT': armed.add(root)

            if self.command == 'LOCK':
                if path not in directories:
                    self.reply(404)
                    return
                if path in write_locks:
                    self.reply(423)
                    return
                if self.headers.get('Depth') != 'infinity' or self.headers.get('Timeout') != 'Infinite':
                    self.reply(400)
                    return
                token = 'opaquelocktoken:' + uuid4().hex
                write_locks[path] = token
                xml = ('<prop xmlns="DAV:"><lockdiscovery><activelock><lockscope><exclusive/></lockscope>'
                       '<locktype><write/></locktype><depth>infinity</depth><timeout>Infinite</timeout>'
                       f'<locktoken><href>{token}</href></locktoken></activelock></lockdiscovery></prop>')
                self.reply(200, xml.encode(), {'Lock-Token': f'<{token}>'})
                return
            if self.command == 'UNLOCK':
                token = write_locks.get(path)
                if token and self.headers.get('Lock-Token') == f'<{token}>':
                    del write_locks[path]
                    self.reply(204)
                else:
                    self.reply(409)
                return
            if self.command == 'IONTESTUNLOCK':
                # Simulates an administrator inspecting and clearing a retained
                # lock after the lost-response fixture closes its connection.
                self.reply(204 if write_locks.pop(path, None) else 404)
                return
            if self.command in ('PUT', 'MOVE', 'DELETE'):
                for folder, token in write_locks.items():
                    if path.startswith(folder) and f'(<{token}>)' not in self.headers.get('If', ''):
                        self.reply(423)
                        return
            if self.command == 'PROPFIND':
                if mode == 'missing-root':
                    self.reply(404)
                    return
                if mode == 'not-collection':
                    self.reply(207, b'<d:multistatus xmlns:d="DAV:"><d:response/></d:multistatus>')
                    return
                if path.rstrip('/') + '/' not in directories:
                    self.reply(404)
                    return
                href = path if mode != 'wrong-href' else '/other/'
                xml = ('<d:multistatus xmlns:d="DAV:"><d:response><d:href>' + escape(href) +
                       '</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>' +
                       '<d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response></d:multistatus>')
                self.reply(207, xml.encode())
            elif self.command == 'MKCOL':
                if mode == 'mkcol-failure':
                    self.reply(409)
                    return
                normalized = path.rstrip('/') + '/'
                existing = normalized in directories
                directories.add(normalized)
                self.reply(405 if existing else 201)
            elif self.command == 'GET':
                if mode == 'probe-collision' and '.ion-probe-' in path:
                    files.setdefault(path, (b'preexisting object', '"preexisting"'))
                if path not in files:
                    self.reply(404)
                    return
                data, tag = files[path]
                if mode == 'weak':
                    tag = 'W/' + tag
                if mode == 'no-etag':
                    self.reply(200, data)
                elif mode in ['changed-readback', 'raw-changed-readback'] or (mode == 'nutstore-move-bad-readback' and 'move-target-' in path):
                    self.reply(200, data + b'changed', {'ETag': tag})
                else:
                    self.reply(200, data, {'ETag': tag})
            elif self.command == 'PUT':
                current = files.get(path)
                if mode == 'probe-create-conflict' and self.headers.get('If-None-Match') == '*':
                    files[path] = (b'concurrent creator', '"concurrent"')
                    self.reply(409)
                    return
                raw_validator = mode in ['raw-validator', 'raw-constant', 'raw-changed-readback'] or mode.startswith('nutstore')
                if mode == 'false-existing-conflict' and current and self.headers.get('If-Match') and current[1] != self.headers.get('If-Match'):
                    files[path] = (body, '"false-replaced"')
                    self.reply(409)
                    return
                if mode == 'false-missing-conflict' and self.headers.get('If-Match') and not current:
                    files[path] = (body, '"false-created"')
                    self.reply(409)
                    return
                if mode == 'conflict-then-ignore' and self.headers.get('If-Match') and not current:
                    self.reply(409)
                    return
                if mode not in ['ignore-conditions', 'conflict-then-ignore']:
                    if self.headers.get('If-None-Match') == '*' and current and not mode.startswith('nutstore'):
                        self.reply(409 if raw_validator else 412)
                        return
                    match = self.headers.get('If-Match')
                    if match and raw_validator:
                        match = match.strip('"')
                    if match and (not current or current[1] != match) and not (mode == 'match-missing' and not current) and not (mode == 'nutstore-ignore-existing-match' and current):
                        self.reply(409 if (mode == 'missing-conflict' and not current) or raw_validator else 412)
                        return
                counter += 1
                tag = '"%s"' % counter if mode != 'constant-etag' else '"constant"'
                if raw_validator:
                    tag = base64.urlsafe_b64encode(hashlib.sha256(b'constant' if mode == 'raw-constant' else body).digest()[:16]).decode().rstrip('=')
                files[path] = (body, tag)
                if mode == 'drop-after-save' and path.endswith('personal-vault.enc') and path not in dropped_writes:
                    dropped_writes.add(path)
                    self.close_connection = True
                    self.connection.close()
                    return
                self.reply(204 if current else 201, headers={} if raw_validator or mode == 'headerless-put' else {'ETag': tag if mode != 'weak' else 'W/' + tag})
            elif self.command == 'MOVE':
                if not mode.startswith('nutstore') or mode == 'nutstore-no-move':
                    self.reply(405)
                    return
                destination = urlsplit(self.headers.get('Destination', ''))
                target_path = unquote(destination.path)
                if destination.hostname != '127.0.0.1' or destination.port != self.server.server_port or not target_path.startswith(root):
                    self.reply(403)
                    return
                if path not in files:
                    self.reply(404)
                    return
                existed = target_path in files
                if existed and self.headers.get('Overwrite') == 'F' and mode != 'nutstore-overwrites':
                    if mode == 'nutstore-move-loses-source':
                        del files[path]
                    self.reply(409)
                    return
                files[target_path] = files.pop(path)
                if mode == 'nutstore-move-drop-response' and target_path.endswith('personal-vault.enc'):
                    self.close_connection = True
                    self.connection.close()
                    return
                self.reply(204 if existed else 201)
            elif self.command == 'DELETE':
                current = files.get(path)
                if not current:
                    self.reply(404)
                elif self.headers.get('If-Match') != current[1]:
                    self.reply(412)
                else:
                    del files[path]
                    self.reply(204)
            elif self.command == 'REPORT':  # test-only observability, not implemented in provider
                self.reply(200, json.dumps({'files': list(files), 'methods': methods}).encode())
            else:
                self.reply(405)

    do_GET = do_PUT = do_PROPFIND = do_MKCOL = do_DELETE = do_REPORT = do_MOVE = dispatch
    do_LOCK = do_UNLOCK = do_IONTESTUNLOCK = dispatch


def main():
    with tempfile.TemporaryDirectory(prefix='ion-dav-fixture-') as folder:
        root = Path(folder)
        subprocess.run(['/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes',
                        '-keyout', str(root / 'key.pem'), '-out', str(root / 'cert.pem'), '-days', '1',
                        '-subj', '/CN=localhost'], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        plain = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        tls = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(root / 'cert.pem', root / 'key.pem')
        tls.socket = context.wrap_socket(tls.socket, server_side=True)
        threading.Thread(target=plain.serve_forever, daemon=True).start()
        threading.Thread(target=tls.serve_forever, daemon=True).start()
        print(json.dumps({'http': plain.server_port, 'https': tls.server_port}), flush=True)
        try:
            while True:
                time.sleep(60)
        finally:
            plain.server_close()
            tls.server_close()


if __name__ == '__main__':
    def stop(_signal, _frame):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, stop)
    main()
