#!/usr/bin/env python3
"""Verify a local Ion macOS release artifact.

This script is intentionally local-only: it does not upload, notarize, or
modify the app bundle. It checks the release artifact properties that can be
validated before publishing an appcast.
"""

from __future__ import annotations

import argparse
import datetime
import fnmatch
import hashlib
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from product_identity import app_errors


def run(command: list[str], *, check: bool = True, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        command,
        check=check,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    )


def info(message: str) -> None:
    print(f"[verify-release] {message}")


def fail(message: str) -> None:
    print(f"[verify-release] ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def read_plist(path: Path) -> dict:
    try:
        with path.open("rb") as file:
            return plistlib.load(file)
    except FileNotFoundError:
        fail(f"missing plist: {path}")
    except plistlib.InvalidFileException as err:
        fail(f"invalid plist {path}: {err}")


def bundle_info(app: Path) -> dict:
    return read_plist(app / "Contents" / "Info.plist")


def codesign_display(path: Path) -> str:
    result = run(["codesign", "-dv", "--verbose=4", str(path)], check=False)
    return result.stdout + result.stderr


def require_codesign(path: Path) -> None:
    info(f"checking codesign: {path}")
    try:
        run(["codesign", "--verify", "--strict", "--deep", str(path)])
    except subprocess.CalledProcessError as err:
        fail((err.stdout + err.stderr).strip() or f"codesign failed for {path}")


def require_team_id(path: Path, expected_team_id: str) -> None:
    display = codesign_display(path)
    needle = f"TeamIdentifier={expected_team_id}"
    if needle not in display:
        fail(f"{path} is not signed by TeamIdentifier {expected_team_id}")


def codesigning_identities() -> str:
    result = run(["security", "find-identity", "-v", "-p", "codesigning"], check=False)
    return result.stdout + result.stderr


def preflight_signing(expected_team_id: str) -> None:
    info("checking local codesigning identities")
    identities = codesigning_identities()
    if "0 valid identities found" in identities:
        fail(
            "no valid codesigning identities found in the current keychain. "
            "Install a trusted Apple Development or Developer ID Application "
            f"certificate for TeamIdentifier {expected_team_id} before verifying a release."
        )

    if expected_team_id not in identities:
        fail(f"no valid codesigning identity found for TeamIdentifier {expected_team_id}")

    if not any("Developer ID Application:" in line and f"({expected_team_id})" in line
               for line in identities.splitlines()):
        fail(f"no valid Developer ID Application identity found for team {expected_team_id}")


def profile_errors(profile: dict, bundle_id: str, team_id: str,
                   identities: str | None) -> list[str]:
    """Check a decoded Developer ID profile before allowing a release build."""
    errors = []
    entitlements = profile.get("Entitlements", {})
    expiry = profile.get("ExpirationDate")
    if not isinstance(expiry, datetime.datetime) or expiry.replace(tzinfo=datetime.timezone.utc) <= datetime.datetime.now(datetime.timezone.utc):
        errors.append("profile is expired or has no expiration date")
    if "OSX" not in profile.get("Platform", []):
        errors.append("profile is not for macOS")
    if team_id not in profile.get("TeamIdentifier", []):
        errors.append("profile belongs to a different team")
    if not profile.get("ProvisionsAllDevices") or profile.get("ProvisionedDevices"):
        errors.append("profile is not a Developer ID distribution profile")
    if entitlements.get("get-task-allow"):
        errors.append("profile permits debugging (development profile)")
    app_id = f"{team_id}.{bundle_id}"
    if entitlements.get("com.apple.application-identifier") != app_id:
        errors.append(f"profile must authorize the explicit app identifier {app_id}")
    if not any(fnmatch.fnmatchcase(app_id, group) for group in entitlements.get("keychain-access-groups", [])):
        errors.append("profile does not authorize the app's Keychain access group")
    if "iCloud.io.mamahuhu.ion" not in entitlements.get("com.apple.developer.icloud-container-identifiers", []):
        errors.append("profile does not authorize the Ion CloudKit container; regenerate it after enabling iCloud")
    services = entitlements.get("com.apple.developer.icloud-services", [])
    if not any(fnmatch.fnmatchcase("CloudKit", item) for item in ([services] if isinstance(services, str) else services)):
        errors.append("profile does not authorize CloudKit")
    environment = entitlements.get("com.apple.developer.icloud-container-environment", [])
    if "Production" not in ([environment] if isinstance(environment, str) else environment):
        errors.append("profile does not authorize the Production iCloud environment")
    certificate_hashes = {hashlib.sha1(cert).hexdigest().upper()
                          for cert in profile.get("DeveloperCertificates", [])}
    if identities is not None and not any("Developer ID Application:" in line and f"({team_id})" in line
               and any(value in line.upper() for value in certificate_hashes)
               for line in identities.splitlines()):
        errors.append("profile does not include an installed valid Developer ID signing identity")
    return errors


def require_release_policy(app: Path, bundle_id: str, team_id: str) -> None:
    display = codesign_display(app)
    if "Authority=Developer ID Application:" not in display:
        fail("release app must use a Developer ID Application signature")
    if "(runtime)" not in display or "Timestamp=" not in display:
        fail("release app requires Hardened Runtime and a secure timestamp")
    signature = run(["codesign", "-d", "--entitlements", "-", "--xml", str(app)])
    try:
        policy = plistlib.loads(signature.stdout.encode())
        decoded = run(["security", "cms", "-D", "-i", str(app / "Contents/embedded.provisionprofile")])
        profile = plistlib.loads(decoded.stdout.encode())
    except (plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        fail(f"release entitlements or embedded profile cannot be read: {error}")
    expected = f"{team_id}.{bundle_id}"
    if policy.get("com.apple.application-identifier") != expected or policy.get("keychain-access-groups") != [expected]:
        fail("release application identifier or Keychain access group does not match")
    if policy.get("com.apple.security.get-task-allow") or policy.get("get-task-allow") or b"$(" in plistlib.dumps(policy):
        fail("release app contains debugging permission or unexpanded build variables")
    if (policy.get("com.apple.developer.icloud-container-identifiers") != ["iCloud.io.mamahuhu.ion"]
            or policy.get("com.apple.developer.icloud-services") != ["CloudKit"]
            or policy.get("com.apple.developer.icloud-container-environment") != "Production"):
        fail("release app requires the Ion CloudKit container in the Production environment")
    errors = profile_errors(profile, bundle_id, team_id, None)
    if errors:
        fail("embedded profile is invalid: " + "; ".join(errors))
    with tempfile.TemporaryDirectory(prefix="ion-release-certificate-") as directory:
        prefix = str(Path(directory) / "signer")
        run(["codesign", "-d", f"--extract-certificates={prefix}", str(app)])
        certificate = Path(prefix + "0").read_bytes()
    if certificate not in profile.get("DeveloperCertificates", []):
        fail("release signing certificate is not authorized by the embedded profile")
    info("release identity, secure timestamp, Keychain permissions and embedded profile match")


def require_optimized_core(app: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="ion-release-version-") as directory:
        environment = dict(os.environ, LLVM_PROFILE_FILE=str(Path(directory) / "version-%p.profraw"))
        result = run([str(app / "Contents/MacOS/ion"), "--version"], env=environment)
    if not re.search(r"(?m)^\s*- build mode[ \t]*:[ \t]*\.(?:Release(?:Fast|Safe|Small)|fast|safe|small)[ \t]*$", result.stdout):
        fail("release app links a non-release Zig core; rebuild with -Doptimize=ReleaseFast before macos/build.nu")
    info("packaged Zig core uses release optimization")


def preflight_profile(specifier: str, bundle_id: str, team_id: str) -> None:
    roots = [Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
             Path.home() / "Library/MobileDevice/Provisioning Profiles"]
    identities = codesigning_identities()
    matches = []
    for root in roots:
        for path in sorted(root.glob("*.provisionprofile")):
            decoded = run(["security", "cms", "-D", "-i", str(path)], check=False)
            if decoded.returncode:
                continue
            try:
                profile = plistlib.loads(decoded.stdout.encode())
            except plistlib.InvalidFileException:
                continue
            if specifier not in (profile.get("Name"), profile.get("UUID")):
                continue
            matches.append(profile_errors(profile, bundle_id, team_id, identities))
    if not matches:
        fail(f"Developer ID profile '{specifier}' is not installed. "
             "Create/download the Ion profile from Apple Developer and pass --provisioning-profile.")
    if any(matches):
        fail("profile selection is ambiguous or invalid: " + "; ".join(sorted({error for errors in matches for error in errors})))
    info(f"Developer ID profile '{specifier}' authorizes {bundle_id} and its Keychain access group")


def assess_gatekeeper(app: Path, allow_unnotarized: bool) -> None:
    info("checking Gatekeeper assessment")
    result = run(
        ["spctl", "--assess", "--type", "execute", "--verbose", str(app)],
        check=False,
    )
    if result.returncode == 0:
        return

    details = (result.stdout + result.stderr).strip()
    if allow_unnotarized and "Unnotarized Developer ID" in details:
        info("Gatekeeper reports Unnotarized Developer ID; allowed for local P0 work")
        return

    fail(details or "Gatekeeper assessment failed")


def bundle_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    for root, dirs, files in os.walk(path):
        dirs.sort()
        files.sort()
        root_path = Path(root)
        for name in files:
            file_path = root_path / name
            relative = file_path.relative_to(path).as_posix()
            digest.update(relative.encode("utf-8"))
            digest.update(b"\0")

            if file_path.is_symlink():
                digest.update(b"symlink\0")
                digest.update(os.readlink(file_path).encode("utf-8"))
                digest.update(b"\0")
                continue

            digest.update(b"file\0")
            with file_path.open("rb") as file:
                for chunk in iter(lambda: file.read(1024 * 1024), b""):
                    digest.update(chunk)
            digest.update(b"\0")

    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, nargs="?", help="Path to Ion.app")
    parser.add_argument(
        "--expected-bundle-id",
        default="io.mamahuhu.ion",
        help="Expected CFBundleIdentifier for the app",
    )
    parser.add_argument(
        "--expected-team-id",
        default=os.environ.get("ION_APPLE_TEAM_ID", ""),
        help="Expected Apple Developer TeamIdentifier (default: ION_APPLE_TEAM_ID)",
    )
    parser.add_argument(
        "--allow-unnotarized",
        action="store_true",
        help="Allow the current local state where Gatekeeper reports Unnotarized Developer ID",
    )
    parser.add_argument(
        "--preflight-signing",
        action="store_true",
        help="Check local keychain signing identities before validating an app bundle",
    )
    parser.add_argument(
        "--provisioning-profile",
        help="Installed Developer ID profile name or UUID to check during signing preflight",
    )
    args = parser.parse_args()
    if args.provisioning_profile and not args.preflight_signing:
        parser.error("--provisioning-profile requires --preflight-signing")
    if not args.expected_team_id:
        parser.error("--expected-team-id or the ION_APPLE_TEAM_ID environment variable is required")

    if args.preflight_signing:
        preflight_signing(args.expected_team_id)
        if args.provisioning_profile:
            preflight_profile(args.provisioning_profile, args.expected_bundle_id, args.expected_team_id)
        if args.app is None:
            info("signing preflight complete")
            return 0

    if args.app is None:
        fail("missing app path")

    app = args.app.resolve()
    if app.suffix != ".app" or not app.is_dir():
        fail(f"expected an .app bundle directory, got {app}")

    plist = bundle_info(app)
    bundle_id = plist.get("CFBundleIdentifier")
    if bundle_id != args.expected_bundle_id:
        fail(f"expected bundle id {args.expected_bundle_id}, got {bundle_id}")

    display_name = plist.get("CFBundleDisplayName") or plist.get("CFBundleName")
    if display_name != "Ion":
        fail(f"expected display name Ion, got {display_name}")

    naming_errors = app_errors(app)
    if naming_errors:
        fail("\n".join(naming_errors))

    require_codesign(app)
    require_team_id(app, args.expected_team_id)
    require_release_policy(app, args.expected_bundle_id, args.expected_team_id)
    require_optimized_core(app)

    plugin = app / "Contents" / "PlugIns" / "DockTilePlugin.plugin"
    if plugin.exists():
        require_codesign(plugin)
        require_team_id(plugin, args.expected_team_id)
    else:
        info("DockTilePlugin.plugin not found; skipping plugin signature check")

    assess_gatekeeper(app, args.allow_unnotarized)

    info(f"bundle id: {bundle_id}")
    info(f"display name: {display_name}")
    info(f"version: {plist.get('CFBundleShortVersionString', '')}")
    info(f"build: {plist.get('CFBundleVersion', '')}")
    info(f"bundle tree sha256: {bundle_sha256(app)}")
    info("verification complete")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
