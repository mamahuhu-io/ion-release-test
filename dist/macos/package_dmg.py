#!/usr/bin/env python3
"""Package a notarized Ion.app into a local DMG."""

from __future__ import annotations

import argparse
import hashlib
import os
import plistlib
import subprocess
import tempfile
import time
from pathlib import Path

from notary_service import submit_from_environment


def run(command: list[str], *, check: bool = True) -> subprocess.CompletedProcess[str]:
    print("[package-dmg] " + " ".join(command), flush=True)
    result = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode:
        print(result.stdout, end="", flush=True)
        print(result.stderr, end="", flush=True)
    if check:
        result.check_returncode()
    return result


def sign_disk_image(command: list[str]) -> None:
    # Repeating --force with the same identity is safe. A timestamp service or
    # signing-service interruption must not discard an already notarized app.
    # Every attempt still requires the timestamp; permanent failures stay fatal.
    for attempt in range(1, 4):
        result = run(command, check=False)
        if result.returncode == 0:
            return
        if attempt == 3:
            result.check_returncode()
        print(f"[package-dmg] Signing attempt {attempt}/3 failed; retrying", flush=True)
        time.sleep(5 * attempt)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def app_version(app: Path) -> str:
    with (app / "Contents" / "Info.plist").open("rb") as file:
        plist = plistlib.load(file)
    version = plist.get("CFBundleShortVersionString")
    if not version:
        raise SystemExit("Ion.app is missing CFBundleShortVersionString")
    return str(version)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to notarized Ion.app")
    parser.add_argument(
        "--output",
        type=Path,
        help="Output DMG path. Defaults to /tmp/Ion-<version>.dmg",
    )
    parser.add_argument(
        "--volume-name",
        default="Ion",
        help="DMG volume name",
    )
    parser.add_argument(
        "--signing-identity",
        default=os.environ.get("ION_SIGNING_IDENTITY", ""),
        help="Developer ID Application identity used to sign the DMG "
        "(default: ION_SIGNING_IDENTITY)",
    )
    parser.add_argument(
        "--no-sign",
        action="store_true",
        help="Do not sign the generated DMG",
    )
    parser.add_argument(
        "--notarize",
        action="store_true",
        help="Submit the generated DMG to Apple notarization and staple the ticket",
    )
    parser.add_argument(
        "--keychain-profile",
        default=os.environ.get("ION_KEYCHAIN_PROFILE", ""),
        help="notarytool keychain profile name (default: ION_KEYCHAIN_PROFILE)",
    )
    parser.add_argument("--notary-keychain", default=os.environ.get("ION_NOTARY_KEYCHAIN", ""), help="Explicit Keychain containing the notarytool credential profile")
    args = parser.parse_args()
    if not args.no_sign and not args.signing_identity:
        parser.error("--signing-identity or the ION_SIGNING_IDENTITY environment variable is required")
    if args.notarize and not args.keychain_profile:
        parser.error("--keychain-profile or the ION_KEYCHAIN_PROFILE environment variable is required")

    app = args.app.resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise SystemExit(f"expected an .app bundle directory, got {app}")

    run(["python3", "dist/macos/verify_release.py", str(app)])

    version = app_version(app)
    output = args.output.resolve() if args.output else Path(f"/tmp/Ion-{version}.dmg")
    output.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="ion-dmg-") as tmp:
        staging = Path(tmp)
        staged_app = staging / "Ion.app"
        run(["ditto", str(app), str(staged_app)])
        # Preserve the already validated signature, expanded entitlements and
        # stapled ticket. Re-signing a copy would invalidate notarization.
        run(["python3", "dist/macos/verify_release.py", str(staged_app)])
        (staging / "Applications").symlink_to("/Applications")

        if output.exists():
            output.unlink()

        run([
            "hdiutil",
            "create",
            "-volname",
            args.volume_name,
            "-srcfolder",
            str(staging),
            "-ov",
            "-format",
            "UDZO",
            str(output),
        ])

    if not args.no_sign:
        keychain = ["--keychain", os.environ["ION_SIGNING_KEYCHAIN"]] if os.environ.get("ION_SIGNING_KEYCHAIN") else []
        sign_disk_image(["codesign", "--force", "--sign", args.signing_identity, "--timestamp", *keychain, str(output)])

    if args.notarize:
        submit_from_environment(output, args.keychain_profile, args.notary_keychain)
        run(["xcrun", "stapler", "staple", str(output)])
        run(["xcrun", "stapler", "validate", str(output)])

    run(["hdiutil", "verify", str(output)])
    assessment = run([
        "spctl",
        "--assess",
        "--type",
        "open",
        "--context",
        "context:primary-signature",
        "--verbose",
        str(output),
    ], check=False)
    if assessment.returncode != 0:
        details = (assessment.stdout + assessment.stderr).strip()
        if args.no_sign or (not args.notarize and "Unnotarized Developer ID" in details):
            print(f"[package-dmg] spctl warning: {details}")
        else:
            raise SystemExit(f"spctl assessment failed: {details}")

    print(f"[package-dmg] dmg: {output}")
    print(f"[package-dmg] sha256: {sha256(output)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
