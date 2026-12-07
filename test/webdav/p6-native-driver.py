#!/usr/bin/env python3
"""Adapt the native runner or installed disposable iPhone app to the P6 matrix."""
import argparse
import base64
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit

BUNDLE = "io.mamahuhu.ion.ios.cloud-validation"


def run(*args, **kwargs):
    return subprocess.run([str(arg) for arg in args], timeout=15, capture_output=True, **kwargs)


def checked(result):
    if result.returncode:
        sys.stderr.buffer.write(result.stderr)
        raise RuntimeError("Native runner failed")
    return result.stdout


def mac(args, data, temporary):
    sample = temporary / "request.json"
    sample.write_bytes(data)
    env = dict(os.environ, ION_DAV_TEST_CA=str(args.cert), ION_DAV_TEST_HOST=args.host)
    return checked(run(args.binary, sample, env=env))


def windows(args, data):
    # The guest runner and matching DLL have already been copied to this
    # dedicated test directory. Send input on stdin, not in the command line.
    script = r"""
$root = Join-Path $env:TEMP 'ion-p6-recovery'
$env:ION_DAV_TEST_CA = Join-Path $root 'cert.der'
$file = Join-Path $root ([guid]::NewGuid().ToString() + '.json')
try {
    [System.IO.File]::WriteAllBytes($file, [Convert]::FromBase64String([Console]::ReadLine()))
    & (Join-Path $root 'ARCH\NetworkChecks.exe') $file
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
""".replace("ARCH", args.arch)
    encoded = base64.b64encode(script.encode("utf-16-le")).decode()
    return checked(run("ssh", "-S", args.socket, "-o", "BatchMode=yes", args.guest,
                       "powershell", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded,
                       input=base64.b64encode(data) + b"\n"))


def iphone(args, data, temporary):
    row, = json.loads(data)
    identity = row["id"]
    if not re.fullmatch("[a-zA-Z0-9-]{1,64}", identity):
        raise ValueError("Invalid test operation id")
    phase = "webdav-matrix-" + identity
    url = urlsplit(row["target"]["endpoint"])
    endpoint = f"{url.scheme}://{url.netloc}"
    prefix = ("xcrun", "devicectl", "device")
    domain = ("--device", args.device, "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE)
    sample = temporary / "request.json"
    reply = temporary / "reply.json"
    sample.write_bytes(data)
    checked(run(*prefix, "copy", "to", *domain, "--source", sample,
                "--destination", f"Documents/{phase}-input.json"))
    env = json.dumps({"ION_CLOUD_PHASE": phase, "ION_WEBDAV_FIXTURE": endpoint})
    checked(run(*prefix, "process", "launch", "--device", args.device, "--terminate-existing",
                "--environment-variables", env, BUNDLE))
    end = time.monotonic() + 12
    while time.monotonic() < end:
        output = run(*prefix, "copy", "from", *domain, "--source", f"Documents/{phase}-reply.json",
                     "--destination", reply)
        if output.returncode == 0:
            return reply.read_bytes()
        time.sleep(.2)
    error = run(*prefix, "copy", "from", *domain, "--source", "Documents/cloud-error.txt",
                "--destination", reply)
    if error.returncode == 0:
        sys.stderr.buffer.write(reply.read_bytes())
    raise RuntimeError("iPhone did not produce the requested reply")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="mode", required=True)
    m = modes.add_parser("mac")
    m.add_argument("--host", required=True)
    m.add_argument("--cert", required=True, type=Path)
    m.add_argument("binary", type=Path)
    w = modes.add_parser("windows")
    w.add_argument("--socket", required=True)
    w.add_argument("--guest", required=True)
    w.add_argument("arch", choices=("arm64", "x64"))
    p = modes.add_parser("iphone")
    p.add_argument("--device", required=True)
    args = parser.parse_args()
    data = sys.stdin.buffer.read()
    with tempfile.TemporaryDirectory(prefix="ion-dav-driver-") as folder:
        temporary = Path(folder)
        result = {"mac": lambda: mac(args, data, temporary), "windows": lambda: windows(args, data),
                  "iphone": lambda: iphone(args, data, temporary)}[args.mode]()
    sys.stdout.buffer.write(result)


if __name__ == "__main__":
    main()
