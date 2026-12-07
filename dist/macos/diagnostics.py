#!/usr/bin/env python3
"""Create or purge local Ion diagnostics bundles.

The bundle uses a strict allowlist. It does not include terminal contents,
command history, environment variables, clipboard contents, configuration file
contents, log bodies, crash report bodies, SSH credentials, tokens, or keys.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import subprocess
import zipfile
from datetime import datetime, timezone
from pathlib import Path


BUNDLE_ID = "io.mamahuhu.ion"
APP_SUPPORT = Path.home() / "Library" / "Application Support" / BUNDLE_ID
CACHE_DIR = Path.home() / "Library" / "Caches" / BUNDLE_ID
DIAGNOSTICS_DIR = CACHE_DIR / "diagnostics"
SENTRY_CACHE_DIR = CACHE_DIR / "sentry"
XDG_STATE_HOME = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state"))
CRASH_DIR = XDG_STATE_HOME / "ion" / "crash"


PRIVACY_NOTICE = """Ion diagnostics bundle

This bundle is generated from an allowlist and is intended for support and
debugging. It does not include terminal contents, command history, clipboard
contents, environment variables, configuration file contents, log bodies, crash
report bodies, SSH credentials, tokens, private keys, or passwords.

Included data:
- product and build metadata
- sanitized Ion data paths
- existence and size metadata for selected Ion data directories
- crash report file names, sizes, and modified times
- the privacy-safe output of `ion +diagnostics-report` when available

Review the bundle before sharing it.
"""


def redacted(path: Path) -> str:
    home = Path.home().resolve()
    allowed_home_prefixes = (
        Path("Library") / "Application Support" / BUNDLE_ID,
        Path("Library") / "Caches" / BUNDLE_ID,
        Path(".local") / "state" / "ion",
        Path(".config") / "ion",
    )
    try:
        resolved = path.expanduser().resolve(strict=False)
        if resolved == home:
            return "~"
        relative = resolved.relative_to(home)
        if any(relative == prefix or prefix in relative.parents for prefix in allowed_home_prefixes):
            return f"~/{relative}"
        return f"~/<redacted>/{path.name}"
    except (OSError, RuntimeError, ValueError):
        return f"<redacted>/{path.name}"


def info_plist(app: Path) -> dict:
    plist_path = app / "Contents" / "Info.plist"
    if not plist_path.exists():
        return {}
    with plist_path.open("rb") as file:
        return plistlib.load(file)


def file_listing(path: Path) -> list[dict]:
    if not path.exists() or not path.is_dir():
        return []
    result: list[dict] = []
    for child in sorted(path.iterdir(), key=lambda p: p.name):
        if not child.is_file():
            continue
        stat = child.stat()
        result.append({
            "name": child.name,
            "size_bytes": stat.st_size,
            "mtime_utc": datetime.fromtimestamp(stat.st_mtime, timezone.utc).isoformat(),
        })
    return result


def dir_summary(path: Path) -> dict:
    if not path.exists():
        return {"path": redacted(path), "exists": False}
    file_count = 0
    total_bytes = 0
    if path.is_dir():
        for root, _, files in os.walk(path):
            for name in files:
                file_count += 1
                try:
                    total_bytes += (Path(root) / name).stat().st_size
                except OSError:
                    pass
    return {
        "path": redacted(path),
        "exists": True,
        "is_dir": path.is_dir(),
        "file_count": file_count,
        "total_bytes": total_bytes,
    }


def run_diagnostics_report(app: Path) -> str:
    exe = app / "Contents" / "MacOS" / "ion"
    if not exe.exists():
        return "diagnostics-report unavailable: Ion executable not found\n"

    try:
        completed = subprocess.run(
            [str(exe), "+diagnostics-report"],
            check=True,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
            env={
                "HOME": str(Path.home()),
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            },
        )
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired) as err:
        return f"diagnostics-report unavailable: {err}\n"
    return completed.stdout


def manifest(app: Path) -> dict:
    plist = info_plist(app)
    return {
        "format": 1,
        "generated_at_utc": datetime.now(timezone.utc).isoformat(),
        "privacy": "allowlisted metadata only",
        "product": {
            "name": plist.get("CFBundleDisplayName") or plist.get("CFBundleName") or "Ion",
            "bundle_id": plist.get("CFBundleIdentifier"),
            "version": plist.get("CFBundleShortVersionString"),
            "build": plist.get("CFBundleVersion"),
        },
        "paths": {
            "app": redacted(app),
            "config": redacted(APP_SUPPORT / "config"),
            "gui_config": redacted(APP_SUPPORT / "config.gui"),
            "cache": redacted(CACHE_DIR),
            "sentry_cache": redacted(SENTRY_CACHE_DIR),
            "crash": redacted(CRASH_DIR),
            "diagnostics_exports": redacted(DIAGNOSTICS_DIR),
        },
        "path_summaries": {
            "app_support": dir_summary(APP_SUPPORT),
            "cache": dir_summary(CACHE_DIR),
            "sentry_cache": dir_summary(SENTRY_CACHE_DIR),
            "crash": dir_summary(CRASH_DIR),
        },
        "crash_reports": file_listing(CRASH_DIR),
    }


def default_output(app: Path) -> Path:
    plist = info_plist(app)
    version = plist.get("CFBundleShortVersionString", "unknown")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    DIAGNOSTICS_DIR.mkdir(parents=True, exist_ok=True)
    return DIAGNOSTICS_DIR / f"Ion-diagnostics-{version}-{stamp}.zip"


def create_bundle(app: Path, output: Path | None) -> Path:
    app = app.resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise SystemExit(f"expected an .app bundle directory, got {app}")

    out = output.resolve() if output else default_output(app)
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()

    data = manifest(app)
    report = run_diagnostics_report(app)

    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("PRIVACY.txt", PRIVACY_NOTICE)
        archive.writestr("manifest.json", json.dumps(data, indent=2, sort_keys=True) + "\n")
        archive.writestr("diagnostics-report.txt", report)

    return out


def preview_bundle(path: Path) -> None:
    with zipfile.ZipFile(path, "r") as archive:
        for item in archive.infolist():
            print(f"{item.filename}\t{item.file_size} bytes")


def purge_local() -> int:
    if not DIAGNOSTICS_DIR.exists():
        return 0
    count = 0
    for child in DIAGNOSTICS_DIR.iterdir():
        if child.is_file() and child.name.startswith("Ion-diagnostics-") and child.suffix == ".zip":
            child.unlink()
            count += 1
    return count


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    create = subparsers.add_parser("create", help="Create a diagnostics bundle")
    create.add_argument("app", type=Path, help="Path to Ion.app")
    create.add_argument("--output", type=Path, help="Output zip path")
    create.add_argument("--preview", action="store_true", help="Print bundle contents after creating")

    preview = subparsers.add_parser("preview", help="Preview a diagnostics bundle")
    preview.add_argument("bundle", type=Path, help="Path to diagnostics zip")

    subparsers.add_parser("purge", help="Delete locally generated diagnostics bundles")

    args = parser.parse_args()
    if args.command == "create":
        out = create_bundle(args.app, args.output)
        print(f"[diagnostics] bundle: {out}")
        if args.preview:
            preview_bundle(out)
    elif args.command == "preview":
        preview_bundle(args.bundle)
    elif args.command == "purge":
        count = purge_local()
        print(f"[diagnostics] removed {count} local diagnostics bundle(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
