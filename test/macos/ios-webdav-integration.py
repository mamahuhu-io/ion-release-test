#!/usr/bin/env python3
"""Run iOS WebDAV against an isolated HTTPS fixture on a simulator or paired iPhone."""
import argparse
from http.server import ThreadingHTTPServer
import importlib.util
import ipaddress
import json
import os
from pathlib import Path
import ssl
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
BUNDLE = "io.mamahuhu.ion.ios.cloud-validation"


def run(*command, **kwargs):
    return subprocess.run([str(arg) for arg in command], text=True, check=True, timeout=600, **kwargs)


def fixture(root, address):
    spec = importlib.util.spec_from_file_location("dav_fixture", ROOT / "test/webdav/fixtures/server.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    class Handler(module.Handler):
        def dispatch(self):
            if self.command == "GET" and self.path.startswith("/background/") and self.path.endswith("personal-vault.enc"):
                time.sleep(4)
            super().dispatch()

        do_GET = dispatch

    configuration = root / "openssl.cnf"
    configuration.write_text(f"""[req]
distinguished_name = dn
x509_extensions = extensions
prompt = no
[dn]
CN = Ion disposable simulator fixture
[extensions]
basicConstraints = critical, CA:TRUE
keyUsage = critical, digitalSignature, keyEncipherment, keyCertSign
extendedKeyUsage = serverAuth
subjectAltName = IP:{address}
""")
    cert, key = root / "cert.pem", root / "key.pem"
    run("/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
        "-config", configuration, "-keyout", key, "-out", cert, capture_output=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    server = ThreadingHTTPServer((address, 0), Handler)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    return server, cert


def collect(run_phase, retrieve, report, runtime):
    phases = {}
    for phase in ("webdav-one", "webdav-two"):
        run_phase(phase)
        deadline = time.monotonic() + 90
        while (result := retrieve(f"cloud-{phase}-results.json")) is None:
            if error := retrieve("cloud-error.txt"):
                raise RuntimeError(error.decode())
            if time.monotonic() > deadline:
                raise TimeoutError(phase)
            time.sleep(.5)
        phases[phase] = json.loads(result)
    report.write_text(json.dumps({"phases": phases, "runtime": runtime}, indent=2) + "\n")
    print(f"Passed {sum(map(len, phases.values()))} iOS WebDAV checks")


def simulator(args, app, cert, endpoint):
    device = args.disposable_device or run(
        "xcrun", "simctl", "create", "Ion DAV disposable", args.device_type,
        args.runtime, capture_output=True).stdout.strip()
    try:
        if args.disposable_device is None:
            run("xcrun", "simctl", "boot", device)
            run("xcrun", "simctl", "bootstatus", device, "-b")
        else:
            # The explicitly disposable device may contain an earlier fixture run.
            subprocess.run(["xcrun", "simctl", "uninstall", device, BUNDLE], capture_output=True)
        run("xcrun", "simctl", "keychain", device, "add-root-cert", cert)
        run("xcrun", "simctl", "install", device, app)
        data = Path(run("xcrun", "simctl", "get_app_container", device, BUNDLE, "data",
                        capture_output=True).stdout.strip()) / "Documents"

        def launch(phase):
            env = dict(os.environ, SIMCTL_CHILD_ION_CLOUD_PHASE=phase,
                       SIMCTL_CHILD_ION_WEBDAV_FIXTURE=endpoint)
            run("xcrun", "simctl", "launch", "--terminate-running-process", device, BUNDLE, env=env)

        def retrieve(name):
            path = data / name
            return path.read_bytes() if path.is_file() else None

        collect(launch, retrieve, args.report, args.runtime)
    finally:
        if args.disposable_device is None:
            subprocess.run(["xcrun", "simctl", "shutdown", device], check=False)
            run("xcrun", "simctl", "delete", device)


def iphone(args, app, cert, endpoint, root):
    device = args.physical_device
    prefix = ("xcrun", "devicectl", "device")
    installed = run(*prefix, "info", "apps", "--device", device, capture_output=True).stdout
    if BUNDLE in installed:
        raise RuntimeError(f"Remove the existing {BUNDLE} validation app before this disposable run.")
    anchor = root / "ion-webdav-test-root.der"
    run("/usr/bin/openssl", "x509", "-in", cert, "-outform", "DER", "-out", anchor)
    domain = ("--device", device, "--domain-type", "appDataContainer", "--domain-identifier", BUNDLE)
    run(*prefix, "install", "app", "--device", device, app)
    try:
        run(*prefix, "copy", "to", *domain, "--source", anchor,
            "--destination", "Documents/ion-webdav-test-root.der")

        def launch(phase):
            env = json.dumps({"ION_CLOUD_PHASE": phase, "ION_WEBDAV_FIXTURE": endpoint})
            run(*prefix, "process", "launch", "--device", device, "--terminate-existing",
                "--environment-variables", env, BUNDLE)

        def retrieve(name):
            local = root / name
            result = subprocess.run([*prefix, "copy", "from", *domain, "--source", f"Documents/{name}",
                                     "--destination", str(local)], capture_output=True, timeout=15)
            return local.read_bytes() if result.returncode == 0 else None

        try:
            collect(launch, retrieve, args.report, "physical iPhone; per-origin fixture CA")
        except (RuntimeError, TimeoutError):
            if details := retrieve("ion-webdav-test-network.txt"):
                print("Fixture network path:", details.decode(), flush=True)
            raise
    finally:
        run(*prefix, "uninstall", "app", "--device", device, BUNDLE)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", default="com.apple.CoreSimulator.SimRuntime.iOS-26-5")
    parser.add_argument("--device-type", default="com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro")
    devices = parser.add_mutually_exclusive_group()
    devices.add_argument("--disposable-device",
                         help="Reuse a booted test-only simulator; installs a disposable TLS root")
    devices.add_argument("--physical-device", help="Paired iPhone UDID; installs an isolated validation app")
    parser.add_argument("--fixture-address", help="Mac private IPv4 address accessible to the iPhone")
    parser.add_argument("--report", type=Path, default=Path("/tmp/ion-ios-webdav.json"))
    args = parser.parse_args()
    physical = args.physical_device is not None
    address = ipaddress.ip_address(args.fixture_address or "127.0.0.1")
    if address.version != 4 or not address.is_private or physical == address.is_loopback:
        parser.error("Use a private, non-loopback IPv4 --fixture-address for iPhone; simulator uses loopback")
    args.report.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="ion-ios-webdav-", dir="/tmp") as folder:
        root = Path(folder)
        dav = ROOT / "macos/build/WebDAV/IonDAV.xcframework"
        if not dav.exists():
            run("bash", ROOT / "macos/scripts/build-webdav.sh")
        sdk = "iphoneos" if physical else "iphonesimulator"
        signing = [] if physical else ["CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-"]
        flags = "OTHER_SWIFT_FLAGS=$(inherited) -DION_CLOUD_VALIDATION"
        if physical:
            flags += " -DION_DAV_TESTING"
        with args.report.with_suffix(".build.log").open("w") as log:
            run("xcodebuild", "-project", ROOT / "macos/Ghostty.xcodeproj", "-target", "Ghostty-iOS",
                "-configuration", "Debug", "-sdk", sdk, "-skipPackageUpdates",
                "-onlyUsePackageVersionsFromResolvedFile", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=YES",
                "COMPILER_INDEX_STORE_ENABLE=NO", f"PRODUCT_BUNDLE_IDENTIFIER={BUNDLE}", flags,
                "INFOPLIST_KEY_CFBundleDisplayName=Ion WebDAV Test",
                f"CODE_SIGN_ENTITLEMENTS={ROOT / 'macos/IonIOSLocal.entitlements'}", *signing,
                f"OBJROOT={root / 'obj'}", f"SYMROOT={root / 'products'}", "build",
                stdout=log, stderr=subprocess.STDOUT)
        app = root / f"products/Debug-{sdk}/Ion.app"
        run("codesign", "--verify", "--deep", "--strict", app)
        server, cert = fixture(root, str(address))
        with server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            endpoint = f"https://{address}:{server.server_port}"
            try:
                if physical:
                    iphone(args, app, cert, endpoint, root)
                else:
                    simulator(args, app, cert, endpoint)
            finally:
                server.shutdown()


if __name__ == "__main__":
    main()
