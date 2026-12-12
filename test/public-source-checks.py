#!/usr/bin/env python3
"""Offline public-tree hygiene checks. This does not scan or modify Git history."""

from pathlib import Path
import argparse
import re
import subprocess
from urllib.parse import unquote
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--snapshot", action="store_true", help="Inspect an exported source tree without Git metadata")
parser.add_argument("--without-docs", action="store_true", help="Validate a source export that intentionally excludes the root docs directory")
args = parser.parse_args()
if args.without_docs and (ROOT / "docs").exists():
    parser.error("--without-docs requires the root docs directory to be absent")
required = [
    "README.md", "LICENSE", "CONTRIBUTING.md", "SECURITY.md", "CODE_OF_CONDUCT.md",
    "CHANGELOG.md", "HACKING.md", "PACKAGING.md", "docs/platform-support.md",
    "docs/release-checklist.md", "docs/release-supply-chain.md", "docs/signing-setup.md",
    "docs/open-source-notices.md", "docs/dependency-inventory.json", "docs/README.md",
    "test/README.md", "test/windows/README.md", "test/webdav/README.md",
    "docs/documentation-policy.md", "docs/public-source-audit.md",
    "docs/android-validation.md", "docs/windows-installation-and-updates.md",
]
failures = [f"Missing public entry point: {name}" for name in required
            if not (args.without_docs and name.startswith("docs/")) and not (ROOT / name).is_file()]
if args.snapshot:
    entries = list(ROOT.rglob("*"))
    forbidden = {".git", "internal", "node_modules", ".zig-cache", "zig-cache", "zig-out",
                 "__pycache__", "DerivedData", "xcuserdata", "artifacts", "obj", "bin", ".build", ".astro"}
    for path in entries:
        if path.name in forbidden:
            failures.append(f"Local metadata or generated output in source snapshot: {path.relative_to(ROOT)}")
        if path.is_symlink():
            failures.append(f"Unreviewed symbolic link in source snapshot: {path.relative_to(ROOT)}")
    files = sorted(path for path in entries if path.is_file() and not path.is_symlink())
else:
    names = subprocess.check_output(
        ["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=ROOT
    ).decode().split("\0")
    files = sorted({ROOT / name for name in names if name and (ROOT / name).is_file()})
private_context = re.compile(
    r"/Users/[^/\s]+/data/work/|[\w.-]+@192\.168\.233\.133|codeup\.aliyun\.com"
)
credential = re.compile(
    r"\b(?:ghp_|gho_|github_pat_)[A-Za-z0-9_]{25,}|\bAKIA[A-Z0-9]{16}\b|"
    r"\bxox[baprs]-[A-Za-z0-9-]{20,}|\bsk_live_[A-Za-z0-9]{20,}|"
    r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----\r?\n[A-Za-z0-9+/]{40,}"
)
han = re.compile(r"[\u3400-\u9fff\U00020000-\U0002fa1f]")
comment_roots = ("macos/Sources/", "windows/Ion.App/", "windows/Ion.Platform/",
                 "windows/Ion.Core/", "ion-core/", "android/app/src/main/",
                 "android/platform/src/main/", "android/data/src/main/")

for path in files:
    relative = path.relative_to(ROOT)
    if relative.parts[0] == "internal":
        failures.append(f"Internal file is tracked: {relative}")
    if path.suffix.lower() in {".p12", ".pfx", ".mobileprovision", ".provisionprofile"}:
        failures.append(f"Signing material must not be tracked: {relative}")
    if path.stat().st_size > 25_000_000:
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeError:
        continue
    if "\0" in text:
        continue
    for label, pattern in (("private infrastructure context", private_context), ("credential pattern", credential)):
        for match in pattern.finditer(text):
            line = text.count("\n", 0, match.start()) + 1
            failures.append(f"Review {label}: {relative}:{line} (value withheld)")
    if path.suffix == ".md":
        translated = relative.as_posix().startswith("website/src/content/") and path.stem.endswith("-zh")
        if translated and not path.with_name(path.stem.removesuffix("-zh") + "-en.md").is_file():
            failures.append(f"Website translation needs an English source: {relative}")
        original_notice = relative.parts[0] in {"licenses", "vendor"} or "LICENSE" in path.name.upper()
        if not translated and not original_notice:
            # Retain newlines so diagnostics identify the original source line.
            prose_lines = []
            fence = None
            for line in text.splitlines():
                marker = re.match(r"^\s*(`{3,}|~{3,})", line)
                if marker:
                    run = marker.group(1)
                    if fence is None:
                        fence = run
                    elif run[0] == fence[0] and len(run) >= len(fence):
                        fence = None
                    prose_lines.append("")
                else:
                    prose_lines.append("" if fence else re.sub(r"`+[^`]*`+", "", line))
            for number, line in enumerate(prose_lines, 1):
                if han.search(line):
                    failures.append(f"Use English documentation prose: {relative}:{number}")
        # Ignore fenced examples; check ordinary relative Markdown file links.
        prose = re.sub(r"```[\s\S]*?```", "", text)
        for target in re.findall(r"(?<!!)\[[^\]]+\]\(([^\s)]+)\)", prose):
            target = unquote(target.split("#")[0])
            if not target or re.match(r"\w+:|/|\{", target):
                continue
            resolved = (path.parent / target).resolve()
            if args.without_docs and resolved.is_relative_to(ROOT / "docs"):
                continue
            if not resolved.exists():
                failures.append(f"Broken relative documentation link: {relative}: {target}")
    if relative.as_posix().startswith(comment_roots) and path.suffix in {".swift", ".kt", ".cs", ".zig", ".py", ".sh"}:
        for number, line in enumerate(text.splitlines(), 1):
            if not re.match(r"^\s*(?://|/\*|\*|#(?: |$))", line):
                continue
            # Quoted Unicode examples are necessary in terminal/input code.
            explanation = re.sub(r"`[^`]*`|\"[^\"]*\"|'[^']*'", "", line)
            if han.search(explanation):
                failures.append(f"Use English explanatory comments: {relative}:{number}")
    if path.suffix in {".csproj", ".props", ".targets"}:
        try:
            project = ET.fromstring(text)
        except ET.ParseError:
            failures.append(f"Invalid project XML: {relative}")
            continue
        for element in project.iter():
            tag = element.tag.rsplit("}", 1)[-1]
            reference = element.get("Project") if tag == "Import" else element.get("Include")
            if tag not in {"Import", "Compile", "ProjectReference", "EmbeddedResource", "None", "Content"}:
                continue
            if not reference or any(marker in reference for marker in ("$", "*", "?", ";", "@")):
                continue
            target = (path.parent / reference.replace("\\", "/")).resolve()
            if not target.exists():
                failures.append(f"Missing project source/reference: {relative}: {reference}")
            if target.is_relative_to(ROOT / "internal"):
                failures.append(f"Public project depends on a private archive: {relative}: {reference}")

if failures:
    raise SystemExit("\n".join(failures))
print(f"Public source entry points, English prose/comments, relative documentation links and common secret/context patterns: OK ({len(files)} files)")
print("History, arbitrary secret formats, images and release artifacts require separate review.")
