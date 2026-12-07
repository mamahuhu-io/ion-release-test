#!/usr/bin/env python3
"""Exercise the recovery tool's refusal cases without sending any real writes."""
import importlib.util
from pathlib import Path
import ssl
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("recovery", ROOT / "ion-core/scripts/webdav-lock-recovery.py")
recovery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(recovery)

PATH = "/dav/IonVault/production/"
URL = "https://example.test" + PATH
TOKEN = "opaquelocktoken:test-only"
VAULT = {"state": "present", "revision_sha256": "e" * 64, "ciphertext_sha256": "f" * 64}


def discovery(properties):
    return f"""<multistatus xmlns="DAV:"><response><href>{PATH}</href><propstat>
      <prop><lockdiscovery>{properties}</lockdiscovery></prop>
      <status>HTTP/1.1 200 OK</status></propstat></response></multistatus>""".encode()


def lock(token=TOKEN, root=""):
    return f"""<activelock><lockscope><exclusive/></lockscope><locktype><write/></locktype>
      <depth>infinity</depth><timeout>Infinite</timeout><locktoken><href>{token}</href></locktoken>
      {root}</activelock>"""


class Fixture(recovery.Recovery):
    def __init__(self):
        super().__init__("https://example.test/dav/", "production", "user", "test-only", ssl.create_default_context())
        self.current = (TOKEN, None)
        self.parent = None
        self.vault = VAULT
        self.sent = []

    def discover(self, path=None):
        return self.current if path is None else self.parent

    def request(self, method, path, body=None, headers=None):
        if method == "GET":
            self.assert_vault_path(path)
            return self.vault
        if method != "UNLOCK":
            raise AssertionError("Unexpected method")
        self.sent.append((path, headers))
        self.current = None

    def assert_vault_path(self, path):
        if path != PATH + "personal-vault.enc":
            raise AssertionError("Unexpected vault path")


class LockRecovery(unittest.TestCase):
    def test_parse_valid_and_absent(self):
        self.assertEqual(recovery.lock_from_xml(discovery(lock()), PATH, URL), (TOKEN, None))
        self.assertIsNone(recovery.lock_from_xml(discovery(""), PATH, URL))

    def test_reject_unsafe_discovery(self):
        good = discovery(lock())
        for bad in (good.replace(PATH.encode(), b"/another/"), discovery(lock() * 2),
                    good.replace(b"exclusive", b"shared"), good.replace(b"Infinite", b"Second-60"),
                    good.replace(TOKEN.encode(), b"opaquelocktoken:x y"),
                    b"<!DOCTYPE multistatus [<!ENTITY x 'y'>]>" + good,
                    good.replace(b"200 OK", b"403 Forbidden")):
            with self.subTest(bad=bad):
                with self.assertRaises(recovery.Refused):
                    recovery.lock_from_xml(bad, PATH, URL)

    def test_snapshot_refuses_replacement_lock_vault_or_target(self):
        for changed in ("lock", "vault", "target"):
            with self.subTest(changed=changed):
                server = Fixture()
                snapshot, _ = server.inspect()
                if changed == "lock":
                    server.current = ("opaquelocktoken:another", None)
                elif changed == "vault":
                    server.vault = {"state": "absent"}
                else:
                    snapshot["target_sha256"] = "another"
                with self.assertRaises(recovery.Refused):
                    server.release(snapshot)
                self.assertEqual(server.sent, [])

    def test_refuse_inherited_lock_with_and_without_lockroot(self):
        for root in ("/dav/", None):
            server = Fixture()
            server.current = (TOKEN, root)
            server.parent = (TOKEN, None)
            snapshot, _ = server.inspect()
            with self.assertRaises(recovery.Refused):
                server.release(snapshot)
            self.assertEqual(server.sent, [])

    def test_only_exact_unlock_for_verified_snapshot(self):
        server = Fixture()
        snapshot, _ = server.inspect()
        self.assertEqual(server.release(snapshot)["vault"], VAULT)
        self.assertEqual(server.sent, [(PATH, {"Lock-Token": "<" + TOKEN + ">"})])


if __name__ == "__main__":
    unittest.main()
