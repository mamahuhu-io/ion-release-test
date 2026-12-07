#!/usr/bin/env python3
"""Inspect or recover a retained Ion WebDAV lock after stopping all writers."""
import argparse
import base64
import getpass
import hashlib
import http.client
import json
import re
import ssl
import sys
from pathlib import Path
from urllib.parse import unquote, urlsplit
from xml.etree import ElementTree as ET

DAV = "{DAV:}"
DISCOVER = b'<propfind xmlns="DAV:"><prop><lockdiscovery/></prop></propfind>'
XML_LIMIT = 64 * 1024
VAULT_LIMIT = 32 * 1024 * 1024
TOKEN = re.compile(r"[A-Za-z][A-Za-z0-9+.\-]*:[A-Za-z0-9._~:/?#\[\]@!$&'*+,;=%-]+")


class Refused(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise Refused(message)


def one(parent, name):
    found = parent.findall(DAV + name)
    require(len(found) == 1, "Unexpected or ambiguous lock discovery response")
    return found[0]


def value(node):
    require(len(node) == 0, "Unexpected nested lock property")
    return (node.text or "").strip()


def lock_from_xml(body, path, url):
    require(b"<!" not in body and b"\0" not in body, "Unexpected XML declaration or encoding")
    root = ET.fromstring(body.decode("utf-8"))
    require(root.tag == DAV + "multistatus", "Expected a DAV multistatus")
    response = one(root, "response")
    require(value(one(response, "href")) in (path, url), "Lock discovery returned another collection")
    candidates = []
    for status in response.findall(DAV + "propstat"):
        props = one(status, "prop").findall(DAV + "lockdiscovery")
        if props:
            require(re.fullmatch(r"HTTP/\d+\.\d+ 200(?: .*)?", value(one(status, "status"))),
                    "Server did not disclose lock state")
            candidates.extend(props)
    require(len(candidates) == 1, "Missing or ambiguous lock state")
    discovery = candidates[0]
    if len(discovery) == 0:
        require(not (discovery.text or "").strip(), "Unexpected lock state")
        return None
    lock = one(discovery, "activelock")
    require(len(discovery) == 1, "Multiple locks or an unknown lock type")
    for name, tag in (("lockscope", "exclusive"), ("locktype", "write")):
        node = one(lock, name)
        require(len(node) == 1 and not value(one(node, tag)), "Expected a single exclusive write lock")
    require(value(one(lock, "depth")).lower() == "infinity" and
            value(one(lock, "timeout")).lower() == "infinite", "Not an infinite Ion-compatible collection lock")
    roots = lock.findall(DAV + "lockroot")
    require(len(roots) <= 1, "Ambiguous lock root")
    lockroot = value(one(roots[0], "href")) if roots else None
    token = value(one(one(lock, "locktoken"), "href"))
    require(len(token) <= 510 and TOKEN.fullmatch(token), "Server did not return a usable lock token")
    return token, lockroot


def digest(value):
    return hashlib.sha256(value).hexdigest()


class Recovery:
    def __init__(self, directory, namespace, username, password, context):
        url = urlsplit(directory)
        decoded = unquote(url.path, errors="strict")
        require(url.scheme == "https" and url.hostname and not url.username and
                not url.password and "@" not in url.netloc and not url.query and not url.fragment and
                url.port != 0 and len(directory) <= 24 * 1024 and directory.isascii() and
                all(32 < ord(c) < 127 for c in directory) and
                not any(c in directory for c in '<>"\\?#') and
                not re.search(r"%(?![\da-fA-F]{2})|%(?:2f|5c|25)", url.path, re.I) and
                "//" not in decoded and not any(part in (".", "..") for part in decoded.split("/")) and
                not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in decoded) and
                username and ":" not in username and not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in username),
                "Use the exact final HTTPS base directory and WebDAV username")
        require(namespace in ("development", "production"), "Invalid Ion namespace")
        self.host, self.port = url.hostname, url.port or 443
        self.path = url.path.rstrip("/") + "/IonVault/" + namespace + "/"
        self.origin = "https://" + url.netloc
        self.url = self.origin + self.path
        self.context = context
        self.target = digest(json.dumps([self.url, username], ensure_ascii=True).encode())
        self.auth = "Basic " + base64.b64encode((username + ":" + password).encode()).decode("ascii")

    def request(self, method, path, body=None, headers=None):
        connection = http.client.HTTPSConnection(self.host, self.port, timeout=15, context=self.context)
        try:
            connection.request(method, path, body, {
                "Authorization": self.auth, "Cache-Control": "no-store",
                "Accept-Encoding": "identity", **(headers or {}),
            })
            reply = connection.getresponse()
            if method == "PROPFIND" and reply.status == 207:
                content = reply.read(XML_LIMIT + 1)
                require(len(content) <= XML_LIMIT, "Lock discovery exceeded the response limit")
                return lock_from_xml(content, path, self.origin + path)
            if method == "GET" and reply.status == 404:
                return {"state": "absent"}
            if method == "GET" and reply.status == 200:
                tags = reply.headers.get_all("ETag", [])
                encoding = [item.lower() for item in reply.headers.get_all("Content-Encoding", [])]
                require(encoding in ([], ["identity"]) and len(tags) == 1 and
                        re.fullmatch(r'"[!#-~\x80-\xff]*"', tags[0]),
                        "Vault response is encoded or missing a single strong ETag")
                hashed, count = hashlib.sha256(), 0
                while chunk := reply.read(65536):
                    count += len(chunk)
                    require(count <= VAULT_LIMIT, "Vault exceeded Ion's ciphertext size limit")
                    hashed.update(chunk)
                require(count > 0, "Unexpected empty vault")
                return {"state": "present", "revision_sha256": digest(tags[0].encode("latin-1")),
                        "ciphertext_sha256": hashed.hexdigest()}
            if method == "UNLOCK" and reply.status == 204:
                return None
            raise Refused(f"{method} returned HTTP {reply.status}; stopped")
        finally:
            connection.close()

    def discover(self, path=None):
        return self.request("PROPFIND", path or self.path, DISCOVER,
                            {"Depth": "0", "Content-Type": "application/xml; charset=utf-8"})

    def inspect(self):
        lock = self.discover()
        vault = self.request("GET", self.path + "personal-vault.enc")
        require(self.discover() == lock, "Lock changed during diagnosis; retry")
        return {"version": 1, "target_sha256": self.target,
                "lock_sha256": digest(lock[0].encode("ascii")) if lock else None, "vault": vault}, lock

    def release(self, snapshot):
        current, lock = self.inspect()
        require(lock and current == snapshot, "Diagnosis no longer matches; no unlock was sent")
        token, lockroot = lock
        if lockroot is not None:
            require(lockroot in (self.path, self.url), "Lock is rooted at a different resource; no unlock was sent")
        else:
            # Some servers omit lockroot. UNLOCK may remove an inherited
            # lock too, so prove this token is absent from every ancestor.
            parent = self.path
            while parent != "/":
                parent = parent.rstrip("/").rsplit("/", 1)[0] + "/"
                ancestor = self.discover(parent)
                require(not ancestor or ancestor[0] != token, "Lock is inherited; no unlock was sent")
        require(self.discover() == lock, "Lock changed before recovery; no unlock was sent")
        try:
            self.request("UNLOCK", self.path, headers={"Lock-Token": "<" + token + ">"})
            final, remaining = self.inspect()
            require(remaining is None and final["vault"] == current["vault"],
                    "Lock or vault changed after UNLOCK")
        except (Refused, ET.ParseError, UnicodeError, OSError, http.client.HTTPException) as error:
            raise Refused("UNLOCK was attempted; outcome not verified. Diagnose again before retrying.") from error
        return final


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("diagnose", "unlock"))
    parser.add_argument("directory", help="Exact configured WebDAV base directory, including the user directory")
    parser.add_argument("--namespace", required=True, choices=("development", "production"))
    parser.add_argument("--username", required=True)
    parser.add_argument("--ca", help="Optional CA for this connection; does not change system trust")
    parser.add_argument("--snapshot", required=True, type=Path, help="Local diagnosis JSON path")
    parser.add_argument("--writers-stopped", action="store_true",
                        help="Confirm all clients are paused and the server has finished or aborted the original request")
    args = parser.parse_args()
    if args.action == "unlock" and not args.writers_stopped:
        parser.error("UNLOCK requires server-side confirmation via --writers-stopped")
    try:
        previous = None
        if args.action == "unlock":
            with args.snapshot.open("rb") as file:
                contents = file.read(8193)
            require(len(contents) <= 8192, "Diagnosis file exceeds the size limit")
            previous = json.loads(contents)
        client = Recovery(args.directory, args.namespace, args.username,
                          getpass.getpass("WebDAV service password: "), ssl.create_default_context(cafile=args.ca))
        if args.action == "diagnose":
            snapshot, token = client.inspect()
            with args.snapshot.open("x", encoding="utf-8") as file:
                json.dump(snapshot, file, indent=2)
                file.write("\n")
            print("Collection locked; no changes made." if token else "No collection lock; no changes made.")
        else:
            client.release(previous)
            print("Lock cleared; vault ciphertext and revision unchanged.")
        return 0
    except Refused as error:
        print(error, file=sys.stderr)
    except (ValueError, OSError, http.client.HTTPException, ET.ParseError) as error:
        # Never print server XML, headers, tokens, credentials or user paths.
        print("Recovery stopped: " + type(error).__name__, file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
