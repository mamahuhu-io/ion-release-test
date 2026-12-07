#!/usr/bin/env python3
"""Notarize and staple a local Ion macOS app bundle."""

from __future__ import annotations

import argparse
import os
import plistlib
import shutil
import subprocess
import tempfile
from pathlib import Path

from notary_service import submit_from_environment


def team_id() -> str:
    """Read the Apple Developer Team ID from the environment."""
    value = os.environ.get("ION_APPLE_TEAM_ID", "")
    if not value:
        raise ValueError("Set ION_APPLE_TEAM_ID to the Apple Developer Team ID")
    return value


def signed_entitlements(app: Path) -> bytes:
    """Preserve Xcode-expanded identity and Keychain permissions when re-signing."""
    result = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)],
                            check=True, capture_output=True)
    policy = plistlib.loads(result.stdout)
    bundle = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    expected = team_id() + "." + bundle["CFBundleIdentifier"]
    if bundle["CFBundleIdentifier"] != "io.mamahuhu.ion":
        raise ValueError("Notarization requires the Ion release bundle identifier")
    if policy.get("com.apple.application-identifier") != expected or policy.get("keychain-access-groups") != [expected]:
        raise ValueError("Release app has incorrect application identifier or Keychain access group")
    if policy.get("com.apple.security.get-task-allow") or policy.get("get-task-allow"):
        raise ValueError("Release app must not permit debugging")
    if b"$(" in plistlib.dumps(policy):
        raise ValueError("Release entitlements contain unexpanded build variables")
    return plistlib.dumps(policy)


def run(command: list[str]) -> subprocess.CompletedProcess[str]:
    print("[notarize] " + " ".join(command))
    return subprocess.run(command, check=True, text=True)


def sign(path: Path, identity: str, *, entitlements: Path | None = None) -> None:
    command = [
        "codesign",
        "--force",
        "--sign",
        identity,
        "--options",
        "runtime",
        "--timestamp",
    ]
    if os.environ.get("ION_SIGNING_KEYCHAIN"):
        command.extend(["--keychain", os.environ["ION_SIGNING_KEYCHAIN"]])
    if entitlements is not None:
        command.extend(["--entitlements", str(entitlements)])
    command.append(str(path))
    run(command)


def resign_for_notarization(app: Path, identity: str) -> None:
    entitlements = signed_entitlements(app)
    sparkle = app / "Contents" / "Frameworks" / "Sparkle.framework"
    sparkle_b = sparkle / "Versions" / "B"

    # Sign nested Sparkle executables before signing their containing bundles.
    nested = [
        sparkle_b / "XPCServices" / "Downloader.xpc",
        sparkle_b / "XPCServices" / "Installer.xpc",
        sparkle_b / "Updater.app",
        sparkle_b / "Autoupdate",
        sparkle_b / "Sparkle",
        sparkle,
        app / "Contents" / "PlugIns" / "DockTilePlugin.plugin",
    ]

    for path in nested:
        if path.exists():
            sign(path, identity)

    with tempfile.TemporaryDirectory(prefix="ion-release-entitlements-") as folder:
        expanded = Path(folder) / "release.plist"
        expanded.write_bytes(entitlements)
        sign(app, identity, entitlements=expanded)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to Ion.app")
    parser.add_argument(
        "--keychain-profile",
        default=os.environ.get("ION_KEYCHAIN_PROFILE", ""),
        help="notarytool keychain profile name (default: ION_KEYCHAIN_PROFILE)",
    )
    parser.add_argument(
        "--signing-identity",
        default=os.environ.get("ION_SIGNING_IDENTITY", ""),
        help="Developer ID Application identity used to re-sign the app before notarization "
        "(default: ION_SIGNING_IDENTITY)",
    )
    parser.add_argument(
        "--zip",
        type=Path,
        help="Optional path for the temporary zip submitted to Apple",
    )
    parser.add_argument(
        "--keep-zip",
        action="store_true",
        help="Keep the submitted zip file after notarization",
    )
    parser.add_argument("--notary-keychain", default=os.environ.get("ION_NOTARY_KEYCHAIN", ""), help="Explicit Keychain containing the notarytool credential profile")
    args = parser.parse_args()
    if not args.signing_identity:
        parser.error("--signing-identity or the ION_SIGNING_IDENTITY environment variable is required")
    if not args.keychain_profile:
        parser.error("--keychain-profile or the ION_KEYCHAIN_PROFILE environment variable is required")

    app = args.app.resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise SystemExit(f"expected an .app bundle directory, got {app}")

    run(["python3", "dist/macos/verify_release.py", "--preflight-signing"])
    run(["python3", "dist/macos/verify_release.py", str(app), "--allow-unnotarized"])
    resign_for_notarization(app, args.signing_identity)
    run(["python3", "dist/macos/verify_release.py", str(app), "--allow-unnotarized"])

    with tempfile.TemporaryDirectory(prefix="ion-notary-") as tmp:
        zip_path = args.zip.resolve() if args.zip else Path(tmp) / "Ion.zip"
        if zip_path.exists():
            zip_path.unlink()

        run(["ditto", "-c", "-k", "--keepParent", str(app), str(zip_path)])
        submit_from_environment(zip_path, args.keychain_profile, args.notary_keychain)
        run(["xcrun", "stapler", "staple", str(app)])
        run(["xcrun", "stapler", "validate", str(app)])
        run(["python3", "dist/macos/verify_release.py", str(app)])

        if args.keep_zip:
            if args.zip:
                print(f"[notarize] kept zip: {zip_path}")
            else:
                kept = app.parent / "Ion-notarized.zip"
                if kept.exists():
                    kept.unlink()
                shutil.copy2(zip_path, kept)
                print(f"[notarize] kept zip: {kept}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
