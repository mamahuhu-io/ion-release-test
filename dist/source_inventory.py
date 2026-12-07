#!/usr/bin/env python3
"""Record pinned source inputs and verify retained license snapshots, without network access.

This inventory includes optional/build-only dependencies and is not an artifact SBOM.
Run from any directory. --check compares the checked-in inventory without writing it.
"""

import argparse
import ast
import hashlib
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "docs/dependency-inventory.json"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inventory():
    manifests = {}
    components = []

    def read(path):
        manifests[path.relative_to(ROOT).as_posix()] = digest(path)
        return path.read_text(encoding="utf-8")

    remote = re.compile(
        r'\.(\w+)\s*=\s*\.\{\s*(?://[^\n]*\n\s*)*'
        r'\.url\s*=\s*"([^"]+)"\s*,\s*\.hash\s*=\s*"([^"]+)"'
    )
    local = re.compile(r'\.(\w+)\s*=\s*\.\{\s*\.path\s*=\s*"([^"]+)"')
    for path in [ROOT / "build.zig.zon", *sorted((ROOT / "pkg").glob("*/build.zig.zon"))]:
        text = read(path)
        manifest = path.relative_to(ROOT).as_posix()
        for name, url, zig_hash in remote.findall(text):
            components.append(dict(ecosystem="zig", name=name, manifest=manifest,
                                   url=url, zig_package_hash=zig_hash))
        for name, relative in local.findall(text):
            target = (path.parent / relative).resolve()
            if not target.is_relative_to(ROOT) or not target.is_dir():
                raise ValueError(f"Invalid local dependency: {manifest}: {relative}")
            components.append(dict(ecosystem="zig-local", name=name, manifest=manifest,
                                   path=target.relative_to(ROOT).as_posix()))

    path = ROOT / "macos/Ghostty.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    for pin in json.loads(read(path))["pins"]:
        components.append(dict(ecosystem="swift", name=pin["identity"],
                               manifest=path.relative_to(ROOT).as_posix(), url=pin["location"], **pin["state"]))

    path = ROOT / "windows/third-party/ssh-dependencies.json"
    native = json.loads(read(path))
    for name in ("libssh2", "openssl"):
        components.append(dict(ecosystem="native-ssh", name=name,
                               manifest=path.relative_to(ROOT).as_posix(), **native[name]))
    for patch in native["patches"]:
        patch_path = ROOT / "windows" / patch["file"]
        if digest(patch_path) != patch["sha256"]:
            raise ValueError(f"SSH patch hash mismatch: {patch_path.relative_to(ROOT)}")

    path = ROOT / "ion-core/scripts/build-webdav.py"
    constants = {}
    for node in ast.parse(read(path)).body:
        if isinstance(node, ast.Assign) and isinstance(node.value, ast.Constant):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    constants[target.id] = node.value.value
    components.append(dict(ecosystem="native-webdav", name="libxml2",
                           manifest=path.relative_to(ROOT).as_posix(), version=constants["XML_VERSION"],
                           sha256=constants["XML_HASH"]))

    path = ROOT / "extensions/text-highlighter/upstream.lock.json"
    components.append(dict(ecosystem="optional-highlighter", name="SwiftHighlight",
                           manifest=path.relative_to(ROOT).as_posix(), **json.loads(read(path))))

    # Preserve complete RID-specific resolution data in the owning lockfiles.
    for path in sorted((ROOT / "windows").glob("*/packages.*.lock.json")):
        data = json.loads(read(path))
        for target, packages in data["dependencies"].items():
            for name, package in packages.items():
                if package.get("type") != "Project":
                    components.append(dict(ecosystem="nuget", name=name, target=target,
                                           manifest=path.relative_to(ROOT).as_posix(), **package))

    for relative in ("website/package.json", "website/pnpm-lock.yaml", "flake.lock"):
        read(ROOT / relative)

    path = ROOT / "licenses/provenance.json"
    provenance = json.loads(read(path))
    for notice in provenance["files"]:
        if digest(ROOT / notice["path"]) != notice["sha256"]:
            raise ValueError(f"License snapshot changed: {notice['path']}")
        source = notice["source"]
        if "zig_hash" in source and not any(
            c.get("manifest") == source["manifest"] and c.get("name") == source["dependency"]
            and c.get("zig_package_hash") == source["zig_hash"] for c in components
        ):
            raise ValueError(f"License snapshot no longer matches dependency: {notice['path']}")
        if notice["component"] == "sparkle" and not any(
            c.get("name") == "sparkle" and c.get("revision") == source["revision"] for c in components
        ):
            raise ValueError("Sparkle license revision needs review")
        if notice["component"] == "libxml2" and source["version"] != constants["XML_VERSION"]:
            raise ValueError("libxml2 license version needs review")

    return dict(format="ion-source-dependency-inventory", version=1,
                scope="Pinned source/build inputs, including optional dependencies; not an artifact SBOM or complete license audit.",
                manifests=manifests, components=components, license_snapshots=provenance["files"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if inventory or license provenance has drifted")
    parser.add_argument("--verify-inputs", action="store_true", help="Verify pinned inputs and license snapshots without reading or writing the docs inventory")
    args = parser.parse_args()
    if args.check and args.verify_inputs:
        parser.error("--check and --verify-inputs are mutually exclusive")
    expected = json.dumps(inventory(), indent=2, ensure_ascii=False) + "\n"
    if args.verify_inputs:
        print("Pinned source inputs and license snapshots: OK (docs inventory comparison not requested)")
    elif args.check:
        if not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != expected:
            raise SystemExit("Source inventory is stale; run python3 dist/source_inventory.py and review the diff")
        print("Source inventory and pinned license snapshots: OK")
    else:
        OUTPUT.write_text(expected, encoding="utf-8")
        print("Updated docs/dependency-inventory.json")


if __name__ == "__main__":
    main()
