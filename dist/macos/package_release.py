#!/usr/bin/env python3
"""Package a notarized Ion.app and generate a Sparkle appcast."""

from __future__ import annotations

import argparse
from appcast import feed_url, allowed_artifact, REPOSITORY
import shutil
import subprocess
import tempfile
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[2]
CHANNELS = ("stable", "beta", "canary")


def run(command: list[str]) -> subprocess.CompletedProcess[str]:
    print("[package-release] " + " ".join(command))
    return subprocess.run(command, check=True, text=True)


def find_generate_appcast(explicit: str | None) -> str:
    if explicit:
        return explicit

    from_path = shutil.which("generate_appcast")
    if from_path:
        return from_path

    candidates = sorted(
        Path.home().glob(
            "Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/"
            "sparkle/Sparkle/bin/generate_appcast"
        ),
        key=lambda path: path.stat().st_mtime,
        reverse=True,
    )
    if candidates:
        return str(candidates[0])

    raise SystemExit("could not find Sparkle generate_appcast")


def read_info(app: Path) -> tuple[str, str]:
    import plistlib

    with (app / "Contents" / "Info.plist").open("rb") as file:
        plist = plistlib.load(file)
    version = plist.get("CFBundleShortVersionString")
    build = plist.get("CFBundleVersion")
    if not version or not build:
        raise SystemExit("Ion.app is missing version metadata")
    return str(version), str(build)


def prepare_feed(output_dir: Path, channel: str) -> Path:
    feed_root = output_dir / "appcasts"
    channel_dir = feed_root / channel
    if not channel_dir.exists():
        run(["python3", "dist/macos/appcast.py", "init", str(feed_root)])
    return channel_dir


def normalize_appcast(appcast: Path, channel: str, download_url_prefix: str) -> None:
    # Sparkle can generate local file names in some configurations. Keep the
    # generated signature, but ensure release URLs point at Ion's release domain.
    import xml.etree.ElementTree as ET

    tree = ET.parse(appcast)
    root = tree.getroot()
    channel_node = root.find("channel")
    if channel_node is None:
        raise SystemExit(f"{appcast}: missing channel")

    changed = False
    expected_link = feed_url(channel)
    link = channel_node.find("link")
    if link is None:
        link = ET.SubElement(channel_node, "link")
    if link.text != expected_link:
        link.text = expected_link
        changed = True

    for enclosure in channel_node.findall("item/enclosure"):
        url = enclosure.attrib.get("url", "")
        if url and not allowed_artifact(url):
            enclosure.attrib["url"] = f"{download_url_prefix.rstrip('/')}/{Path(url).name}"
            changed = True
    if changed:
        tree.write(appcast, encoding="utf-8", xml_declaration=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to notarized Ion.app")
    parser.add_argument(
        "--channel",
        choices=CHANNELS,
        default="stable",
        help="Release channel",
    )
    parser.add_argument(
        "--output-dir",
        type=Path,
        help="Output directory. Defaults to a temporary directory.",
    )
    parser.add_argument(
        "--sparkle-account",
        default="io.mamahuhu.ion",
        help="Keychain account containing the Sparkle EdDSA private key",
    )
    parser.add_argument(
        "--generate-appcast",
        help="Path to Sparkle generate_appcast. Auto-detected by default.",
    )
    parser.add_argument(
        "--download-url-prefix",
        default="https://ion.mamahuhu.io/downloads",
        help="Download URL prefix for generated appcast items",
    )
    parser.add_argument(
        "--keep-temp",
        action="store_true",
        help="Keep the temporary output directory when --output-dir is omitted",
    )
    parser.add_argument("--ed-key-file", type=Path, help="Protected Sparkle private key file for CI")
    args = parser.parse_args()

    app = args.app.resolve()
    if app.suffix != ".app" or not app.is_dir():
        raise SystemExit(f"expected an .app bundle directory, got {app}")

    import plistlib
    with (app / "Contents" / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    if REPOSITORY and (info.get("IONUpdateRepository") != REPOSITORY or args.channel != "stable"):
        raise SystemExit("App repository/channel does not match the GitHub stable feed")
    if not allowed_artifact(args.download_url_prefix.rstrip("/") + "/Ion.zip"):
        raise SystemExit("Download prefix is outside the configured update repository")
    run(["python3", "dist/macos/verify_release.py", str(app)])

    if args.output_dir:
        output_dir = args.output_dir.resolve()
        output_dir.mkdir(parents=True, exist_ok=True)
    else:
        output_dir = Path(tempfile.mkdtemp(prefix="ion-release-"))

    version, build = read_info(app)
    archive_name = f"Ion-{version}-{build}-{args.channel}.zip"
    archive = output_dir / archive_name
    if archive.exists():
        raise SystemExit("Refusing to overwrite an existing release archive")
    run(["ditto", "-c", "-k", "--keepParent", str(app), str(archive)])

    channel_dir = prepare_feed(output_dir, args.channel)
    staged_archive = channel_dir / archive.name
    if staged_archive.exists():
        raise SystemExit("Refusing to overwrite a staged release archive")
    shutil.copy2(archive, staged_archive)

    generate_appcast = find_generate_appcast(args.generate_appcast)
    run([
        generate_appcast,
        *(["--ed-key-file", str(args.ed_key_file)] if args.ed_key_file else ["--account", args.sparkle_account]),
        "--download-url-prefix",
        args.download_url_prefix.rstrip("/") + "/",
        "--link",
        "https://ion.mamahuhu.io",
        str(channel_dir),
    ])

    appcast = channel_dir / "appcast.xml"
    normalize_appcast(appcast, args.channel, args.download_url_prefix)
    run(["python3", "dist/macos/appcast.py", "validate", str(output_dir / "appcasts")])

    print(f"[package-release] archive: {archive}")
    print(f"[package-release] appcast: {appcast}")
    if not args.output_dir and args.keep_temp:
        print(f"[package-release] kept temporary directory: {output_dir}")
    elif not args.output_dir:
        shutil.rmtree(output_dir)
        print("[package-release] temporary output removed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
