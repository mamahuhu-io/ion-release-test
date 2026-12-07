#!/usr/bin/env python3
"""Check an actual HTTPS WebDAV service in a newly created synthetic collection."""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor, TimeoutError as FutureTimeout
from contextlib import ExitStack
import getpass
import http.client
import json
import os
from pathlib import Path
import socket
import ssl
from urllib.parse import urlsplit
from uuid import uuid4


def status(stream):
    parts = stream.readline(8192).split(maxsplit=2)
    if len(parts) < 2 or not parts[0].startswith(b"HTTP/") or len(parts[1]) != 3 or not parts[1].isdigit():
        raise ValueError("Missing HTTP response status")
    return int(parts[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", help="Existing, dedicated HTTPS test directory")
    parser.add_argument("--username", required=True)
    parser.add_argument("--ca", help="CA for this test only. Default uses the system trust store.")
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    url = urlsplit(args.directory)
    if (url.scheme != "https" or not url.hostname or url.username or url.query or url.fragment
            or ":" in args.username or any(ord(c) <= 32 or ord(c) >= 127 for c in args.directory)):
        parser.error("Use a final HTTPS directory URL and a Basic-auth username")
    context = ssl.create_default_context(cafile=args.ca)
    password = os.environ.get("ION_P6_DAV_PASSWORD") or getpass.getpass("Test service password: ")
    auth = "Basic " + base64.b64encode(f"{args.username}:{password}".encode()).decode()
    port = url.port or 443
    collection = url.path.rstrip("/") + "/ion-p6-" + uuid4().hex + "/"
    path = collection + "synthetic.enc"
    report = {"checks": {}, "cleanup": "not-created", "result": "failed"}

    def request(method, target, body=None, **headers):
        connection = http.client.HTTPSConnection(url.hostname, port, context=context, timeout=10)
        try:
            connection.request(method, target, body, {"Authorization": auth, **headers})
            response = connection.getresponse()
            return response.status, response.getheader("ETag"), response.read(4096)
        finally:
            connection.close()

    def require(condition, detail):
        if not condition:
            raise ValueError(detail)

    def open_put(stack, tag, size):
        raw = stack.enter_context(socket.create_connection((url.hostname, port), timeout=10))
        tls = stack.enter_context(context.wrap_socket(raw, server_hostname=url.hostname))
        stream = stack.enter_context(tls.makefile("rb"))
        headers = {
            "Host": url.netloc, "Authorization": auth, "If-Match": tag,
            "Content-Length": str(size), "Expect": "100-continue", "Connection": "close",
        }
        fields = "".join(f"{key}: {value}\r\n" for key, value in headers.items())
        tls.sendall(f"PUT {path} HTTP/1.1\r\n{fields}\r\n".encode("ascii"))
        reply = status(stream)
        if reply == 100:
            while (line := stream.readline(8192)) != b"\r\n":
                if not line:
                    raise ValueError("Truncated interim response")
        return tls, stream, reply

    created = False
    try:
        require(request("MKCOL", collection)[0] == 201, "Could not create a disposable collection")
        created = True
        missing = collection + "missing.enc"
        missing_put = request("PUT", missing, b"missing", **{"If-Match": '"absent"'})[0]
        missing_get = request("GET", missing)[0]
        report["checks"]["missing_if_match"] = {"put": missing_put, "readback": missing_get}
        require(request("PUT", path, b"seed", **{"If-None-Match": "*"})[0] == 201, "Create failed")
        code, initial, data = request("GET", path)
        require(code == 200 and data == b"seed", "Create readback differed")
        require(initial and initial.startswith('"') and initial.endswith('"'), "Missing strong ETag")
        rejected = request("PUT", path, b"overwrite", **{"If-None-Match": "*"})[0]
        require(rejected in (409, 412) and request("GET", path)[2] == b"seed", "Create-only overwrite accepted")
        require(request("PUT", path, b"base", **{"If-Match": initial})[0] in (200, 204), "Valid If-Match rejected")
        _, tag, data = request("GET", path)
        require(data == b"base", "Replacement readback differed")
        require(tag and tag != initial, "Equal-length replacement retained the old ETag")
        stale = request("PUT", path, b"stale", **{"If-Match": initial})[0]
        require(stale in (409, 412) and request("GET", path)[2] == b"base", "Stale revision overwrote data")
        require(missing_put in (409, 412) and missing_get == 404,
                "If-Match created a missing resource")
        report["checks"]["sequential"] = "passed"

        # Stage both requests at the body boundary. Complete the first write
        # before sending the second body to test whether the server checks again.
        with ExitStack() as left_stack, ExitStack() as right_stack, ThreadPoolExecutor(1) as worker:
            left, left_reply, first = open_put(left_stack, tag, 4)
            require(first == 100, f"First write could not start: HTTP {first}")
            second_request = worker.submit(open_put, right_stack, tag, 4)
            try:
                second_request.result(timeout=1)
            except FutureTimeout:
                # A server can serialize the conditional check before it reads
                # the body. Let the first write finish so the second can reject.
                pass
            left.sendall(b"left")
            first = status(left_reply)
            first_readback = request("GET", path)[2] == b"left"
            right, right_reply, second = second_request.result()
            if second == 100:
                right.sendall(b"rght")
                second = status(right_reply)
        data = request("GET", path)[2]
        report["checks"]["concurrent"] = {
            "responses": [first, second],
            "first_readback_matches": first_readback,
            "final_body": {b"left": "first", b"rght": "second"}.get(data, "unexpected"),
        }
        require(first in (200, 204) and first_readback and second in (409, 412) and data == b"left",
                "Concurrent compare-and-save did not preserve the first committed write")
        report["result"] = "passed"
    except (OSError, http.client.HTTPException) as error:
        # A server's malformed response may contain arbitrary text.
        report["failure"] = type(error).__name__
    except ValueError as error:
        report["failure"] = str(error)
    finally:
        if created:
            report["cleanup"] = "failed"
            try:
                if request("DELETE", collection)[0] in (200, 204) and request("PROPFIND", collection, Depth="0")[0] == 404:
                    report["cleanup"] = "passed"
            except (OSError, http.client.HTTPException):
                pass
        args.report.write_text(json.dumps(report, indent=2) + "\n")
    return int(report["result"] != "passed" or report["cleanup"] != "passed")


if __name__ == "__main__":
    raise SystemExit(main())
