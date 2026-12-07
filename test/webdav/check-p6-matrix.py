#!/usr/bin/env python3
"""Rotate actual native adapters through a disposable HTTPS Apache DAV directory."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import http.client
import importlib.util
import json
from pathlib import Path
import secrets
import shlex
import ssl
import subprocess
import threading
from urllib.parse import urlsplit
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("recovery", ROOT / "ion-core/scripts/webdav-lock-recovery.py")
recovery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(recovery)


def must(condition, name):
    if not condition:
        raise AssertionError(name)


class Faults:
    def __init__(self):
        self.mode = None
        self.entered = threading.Event()
        self.resume = threading.Event()
        self.guard = threading.Lock()
        self.completed = 0

    def arm(self, mode):
        with self.guard:
            must(self.mode is None, "previous fault still armed")
            self.mode = mode
            self.entered.clear()
            self.resume.clear()

    def take(self):
        with self.guard:
            mode, self.mode = self.mode, None
        return mode


def proxy(args, upstream, context, faults):
    base = upstream.path.rstrip("/") + "/"
    ancestors = {"/", *("/" + "/".join(base.strip("/").split("/")[:i]) + "/"
                         for i in range(1, len(base.strip("/").split("/"))))}

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def handle_request(self):
            if not self.path.startswith(base) and not (self.command == "PROPFIND" and self.path in ancestors):
                self.send_error(404)
                return
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 <= length <= recovery.VAULT_LIMIT or self.headers.get("Transfer-Encoding"):
                self.send_error(413)
                return
            body = self.rfile.read(length) if length else None
            mode = faults.take() if self.command == "PUT" and self.path.endswith("/personal-vault.enc") else None
            if mode == "hold":
                faults.entered.set()
                if not faults.resume.wait(18):
                    self.send_error(504)
                    return
            conn = http.client.HTTPSConnection(upstream.hostname, upstream.port, context=context, timeout=15)
            try:
                headers = {k: v for k, v in self.headers.items()
                           if k.lower() not in ("connection", "content-length", "expect", "transfer-encoding")}
                conn.request(self.command, self.path, body, headers)
                reply = conn.getresponse()
                result = reply.read(recovery.VAULT_LIMIT + 1)
                if len(result) > recovery.VAULT_LIMIT:
                    self.send_error(502)
                    return
                if mode == "drop" and reply.status in (200, 201, 204):
                    faults.completed += 1
                    # A response starts but cannot be read completely. The
                    # Apache write has already completed; do not replay it.
                    self.send_response(200)
                    self.send_header("Content-Length", "32")
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(b"x")
                    self.wfile.flush()
                    self.close_connection = True
                    return
                self.send_response(reply.status)
                for key, value in reply.getheaders():
                    if key.lower() not in ("connection", "content-length", "transfer-encoding", "server", "date"):
                        self.send_header(key, value)
                self.send_header("Content-Length", str(len(result)))
                self.end_headers()
                if result:
                    self.wfile.write(result)
            finally:
                conn.close()

        do_GET = do_PROPFIND = do_MKCOL = do_PUT = do_LOCK = do_UNLOCK = do_DELETE = do_MOVE = handle_request

    listener = ThreadingHTTPServer((args.listen, args.port), Handler)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(args.ca, args.key)
    listener.socket = tls.wrap_socket(listener.socket, server_side=True, do_handshake_on_connect=False)
    return listener


def drive(command, row):
    result = subprocess.run(command, input=json.dumps([row]), capture_output=True, text=True, timeout=45)
    if result.returncode:
        raise RuntimeError(f"Adapter failed: {row['id']} (exit {result.returncode}): {result.stderr[-1200:]}")
    response, = json.loads(result.stdout)
    must(response["id"] == row["id"], "adapter response belongs to a different operation")
    return response


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apache", required=True, help="Dedicated existing Apache test directory (HTTPS)")
    parser.add_argument("--listen", required=True, help="IPv4 of Mac accessible to iPhone and Windows")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--ca", required=True, type=Path, help="Ephemeral PEM cert with listen IP in SAN")
    parser.add_argument("--key", required=True, type=Path, help="Ephemeral PEM key")
    parser.add_argument("--client", action="append", required=True, metavar="NAME=COMMAND",
                        help="Adapter wrapper: takes one JSON request array on stdin and returns one array on stdout")
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    clients = [(name, shlex.split(command)) for name, command in (entry.split("=", 1) for entry in args.client)]
    must(len(clients) >= 3 and len(dict(clients)) == len(clients), "name at least three distinct adapters")
    upstream = urlsplit(args.apache)
    context = ssl.create_default_context(cafile=args.ca)
    faults = Faults()
    report = {"scope": "native WebDAV adapters; Apache HTTPS; synthetic opaque ciphertext", "checks": []}

    def record(name):
        report["checks"].append(name)
        print("PASS", name, flush=True)

    with proxy(args, upstream, context, faults) as listener:
        thread = threading.Thread(target=listener.serve_forever, daemon=True)
        thread.start()
        endpoint = f"https://{args.listen}:{listener.server_port}"
        run_id = uuid4().hex
        directory = endpoint + upstream.path.rstrip("/") + "/ion-matrix-" + run_id + "/"
        admin = recovery.Recovery(directory, "development", "user", "test-only", context)
        created = False
        try:
            conn = http.client.HTTPSConnection(admin.host, admin.port, context=context, timeout=15)
            try:
                conn.request("MKCOL", urlsplit(directory).path, headers={"Authorization": admin.auth})
                must(conn.getresponse().status == 201, "create isolated matrix base directory")
                created = True
            finally:
                conn.close()
            config = {"version": 1, "policy": "canonical-v1", "profile_id": "79dc087b-1fa9-4ebb-a903-8a91a74d9025", "directory": "/", "provider": "io.mamahuhu.ion.sync.webdav",
                      "endpoint": directory, "username": "user", "namespace": "development", "authentication": "password"}
            cursor = 0

            def action(client, kind, ciphertext=b"", revision=""):
                nonlocal cursor
                cursor += 1
                name, command = client
                row = {"id": f"{name}-{run_id[:8]}-{cursor}", "kind": kind, "target": config, "revision": revision}
                if kind == 3:
                    row["ciphertext"] = base64.b64encode(ciphertext).decode()
                return drive(command, row)

            def fetch(client, body, revision=None):
                response = action(client, 2)
                body_matches = base64.b64decode(response["body"]) == body
                revision_matches = revision is None or response["revision"] == revision
                must(not response["error"] and body_matches and revision_matches,
                     f"{client[0]} readback: {response['error']=}, {body_matches=}, {revision_matches=}")
                return response["revision"]

            revision = ""
            for i, writer in enumerate(clients):
                reader = clients[(i + 1) % len(clients)]
                body = secrets.token_bytes(1024)
                reply = action(writer, 3, body, revision)
                must(not reply["error"] and reply["revision"] and reply["revision"] != revision, "rotate conditional writer")
                revision = fetch(reader, body, reply["revision"])
                record(f"{writer[0]} write -> {reader[0]} read")

            for i, winner in enumerate(clients):
                contender = clients[(i + 1) % len(clients)]
                old = revision
                body = secrets.token_bytes(1024)
                faults.arm("hold")
                with ThreadPoolExecutor(max_workers=1) as pool:
                    waiting = pool.submit(action, winner, 3, body, old)
                    try:
                        must(faults.entered.wait(15), "winner did not reach vault PUT")
                        refused = action(contender, 3, b"contender", old)
                        must(refused["error"] == "write_locked" and not refused["flags"] & 18,
                             "contender was not blocked before vault write")
                    finally:
                        faults.resume.set()
                    won = waiting.result()
                must(not won["error"], "winner failed")
                revision = fetch(contender, body, won["revision"])
                stale = action(contender, 3, b"stale", old)
                must(stale["error"] == "remote_changed" and not stale["flags"] & 18, "stale writer was not rejected")
                fetch(contender, body, revision)
                record(f"{winner[0]} vs {contender[0]}: overlap and stale revision")

            for i, writer in enumerate(clients):
                reader = clients[(i + 1) % len(clients)]
                body = secrets.token_bytes(1024)
                before = faults.completed
                faults.arm("drop")
                interrupted = action(writer, 3, body, revision)
                must(interrupted["error"] and interrupted["flags"] & 18 == 18 and faults.completed == before + 1,
                     f"{writer[0]} response loss: error={interrupted['error']!r}, flags={interrupted['flags']}, "
                     f"server commits={faults.completed - before}")
                revision = fetch(reader, body)
                locked = action(reader, 3, b"blocked", revision)
                must(locked["error"] == "write_locked" and not locked["flags"] & 18, "retained lock did not block write")
                snapshot, token = admin.inspect()
                must(token and snapshot["vault"]["ciphertext_sha256"] == recovery.digest(body), "diagnosis mismatch")
                try:
                    admin.release({**snapshot, "lock_sha256": "0" * 64})
                except recovery.Refused:
                    must(admin.inspect()[0] == snapshot, "mismatched diagnosis changed remote state")
                else:
                    raise AssertionError("mismatched diagnosis allowed unlock")
                # The proxy knows it completed the only request and the writer
                # has returned. No other test client is running at this point.
                admin.release(snapshot)
                replacement = secrets.token_bytes(1024)
                after = action(reader, 3, replacement, revision)
                must(not after["error"], "writer cannot resume after recovery")
                revision = fetch(writer, replacement, after["revision"])
                record(f"{writer[0]} response loss -> {reader[0]} reads, diagnoses and resumes")
        finally:
            if created:
                conn = http.client.HTTPSConnection(admin.host, admin.port, context=context, timeout=15)
                try:
                    conn.request("DELETE", urlsplit(directory).path, headers={"Authorization": admin.auth})
                    report["cleanup_http"] = conn.getresponse().status
                finally:
                    conn.close()
            listener.shutdown()
            thread.join()
            args.report.write_text(json.dumps(report, indent=2) + "\n")
    must(report["cleanup_http"] == 204, "failed to clean up the isolated collection")


if __name__ == "__main__":
    main()
