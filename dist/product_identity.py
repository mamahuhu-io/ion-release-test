#!/usr/bin/env python3
"""Read-only checks for Ion's generated resources and macOS app bundles."""
from __future__ import annotations

import argparse
import ast
import gettext
from pathlib import Path
import plistlib
import re
import struct

# Upstream library/resource names and terminal protocol identifiers deliberately
# remain compatible; obsolete product manuals are checked separately.
MANUAL_DIRECTORIES = ("ghostty/doc", "man/man1", "man/man5")
OLD_MANUAL = re.compile(r"ghostty\.[15](?:\.(?:md|html|gz|xz|bz2))?$")
COPYRIGHT = "Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors"
PO_DIRECTORY = Path(__file__).resolve().parents[1] / "po"
TECHNICAL_NAMES = re.compile(
    r"libghostty(?:-[a-z0-9]+)*|GhosttyKit|Ghostty(?:Commit|Build)|ghostty_[a-z0-9_]+|"
    r"xterm-ghostty|source\.ghostty|Ghostty contributors",
    re.IGNORECASE,
)


def has_old_product_name(text: str) -> bool:
    # Do not use word boundaries: Japanese/Korean suffixes, Hebrew prefixes,
    # Irish mutations and Croatian inflections can directly adjoin the brand.
    visible = TECHNICAL_NAMES.sub("", text.replace(COPYRIGHT, ""))
    return "ghostty" in visible.casefold()


def po_entries(path: Path) -> list[tuple[int, dict[str, str]]]:
    """Read complete PO messages, including continuations, contexts and plurals."""
    entries = []
    entry: dict[str, str] = {}
    field = None
    start = 1
    for number, line in enumerate(path.read_text().splitlines(), 1):
        line = line.strip()
        if not line:
            if entry:
                entries.append((start, entry))
            entry, field = {}, None
            continue
        if line.startswith("#"):
            continue
        match = re.fullmatch(r'(msgctxt|msgid_plural|msgid|msgstr(?:\[\d+\])?)\s+(".*")', line)
        if match:
            name, literal = match.groups()
            if name in ("msgctxt", "msgid") and any(key.startswith("msgstr") for key in entry):
                entries.append((start, entry))
                entry = {}
            if not entry:
                start = number
            field = name
            entry[field] = ast.literal_eval(literal)
        elif line.startswith('"') and field:
            entry[field] += ast.literal_eval(line)
        else:
            raise ValueError(f"line {number}: invalid PO message")
    if entry:
        entries.append((start, entry))
    return entries


def source_catalog_errors(directory: Path) -> list[str]:
    errors = []
    for path in sorted([*directory.glob("*.po"), *directory.glob("*.pot")]):
        try:
            entries = po_entries(path)
        except (OSError, UnicodeError, SyntaxError, ValueError) as error:
            errors.append(f"{path}: cannot read translation messages: {error}")
            continue
        for number, entry in entries:
            if not entry.get("msgid"):  # Metadata and original translator credits.
                continue
            for field, value in entry.items():
                if field != "msgctxt" and has_old_product_name(value):
                    errors.append(f"{path}:{number}: old product name in {field} for {entry['msgid']!r}")
    return errors


def compiled_catalog_errors(directory: Path, expected_locales: set[str] | None = None) -> list[str]:
    errors = []
    if expected_locales is None:
        expected_locales = {path.stem for path in PO_DIRECTORY.glob("*.po")}
    paths = sorted(directory.glob("*/LC_MESSAGES/io.mamahuhu.ion.mo"))
    found = {path.parts[-3] for path in paths}
    for locale in sorted(expected_locales - found):
        errors.append(f"{directory}/{locale}: missing compiled Ion translation catalog")
    if not paths:
        errors.append(f"{directory}: no compiled Ion translation catalogs")
    for path in paths:
        try:
            with path.open("rb") as file:
                catalog = gettext.GNUTranslations(file)
        except (OSError, EOFError, UnicodeError, ValueError, struct.error) as error:
            errors.append(f"{path}: invalid compiled catalog: {error}")
            continue
        for key, value in catalog._catalog.items():
            message = key[0] if isinstance(key, tuple) else key
            if not message:  # gettext metadata, including original attribution.
                continue
            message = message.rsplit("\x04", 1)[-1]  # Separate gettext context.
            if has_old_product_name(message) or has_old_product_name(value):
                errors.append(f"{path}: old product name in compiled message {message!r}")
    return errors


def obsolete_manuals(resources: Path) -> list[Path]:
    return [path for directory in MANUAL_DIRECTORIES
            for path in (resources / directory).glob("ghostty.*")
            if OLD_MANUAL.fullmatch(path.name)]


def resource_errors(resources: Path) -> list[str]:
    errors = [f"{path}: obsolete Ghostty product manual" for path in obsolete_manuals(resources)]
    errors.extend(compiled_catalog_errors(resources / "locale"))
    required = {
        "vim/vimfiles/compiler/ghostty.vim": "vim",
        "nvim/site/compiler/ghostty.vim": "vim",
        "bat/syntaxes/ghostty.sublime-syntax": "sublime",
        "ghostty/shell-integration/fish/vendor_conf.d/ion-shell-integration.fish": "fish",
        "man/man1/ion.1": "manual",
        "man/man5/ion.5": "manual",
    }
    for relative, kind in required.items():
        path = resources / relative
        if not path.is_file():
            errors.append(f"{path}: missing Ion resource")
            continue
        text = path.read_text()
        if kind == "vim" and not re.search(r"makeprg=ion\\\s+\+validate-config\b", text):
            errors.append(f"{path}: config validation must invoke ion")
        elif kind == "sublime":
            extensions = re.search(r"(?m)^file_extensions:\s*\n((?:[ \t]+[^\n]*\n)*)", text)
            if not extensions or not re.search(r"(?m)^\s*-\s+ion\s*$", extensions[1]):
                errors.append(f"{path}: missing .ion file extension")
            if "name: Ion Config" not in text:
                errors.append(f"{path}: wrong syntax display name")
        elif kind == "fish" and "SSH wrapper with Ghostty integration" in text:
            errors.append(f"{path}: old SSH wrapper product name")
        elif kind == "manual" and not re.search(r'(?m)^\.TH\s+"?ION"?\s', text):
            errors.append(f"{path}: wrong manual title")
    return errors


def app_errors(app: Path) -> list[str]:
    errors = []
    if app.name != "Ion.app":
        errors.append(f"{app}: expected Ion.app")
    try:
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    except (OSError, plistlib.InvalidFileException) as error:
        return errors + [f"{app}: cannot read bundle metadata: {error}"]
    names = {"io.mamahuhu.ion": "Ion", "io.mamahuhu.ion.debug": "Ion Debug"}
    bundle_id = info.get("CFBundleIdentifier")
    display_name = names.get(bundle_id) if isinstance(bundle_id, str) else None
    if display_name is None:
        errors.append(f"{app}: unexpected bundle identifier")
    elif info.get("CFBundleDisplayName") != display_name:
        errors.append(f"{app}: CFBundleDisplayName must be {display_name}")
    if info.get("CFBundleExecutable") != "ion":
        errors.append(f"{app}: CFBundleExecutable must be ion")
    resources = app / "Contents/Resources"
    errors.extend(resource_errors(resources))
    notices = resources / "OpenSourceLicenses.txt"
    if not notices.is_file() or COPYRIGHT not in notices.read_text():
        errors.append(f"{notices}: missing original upstream copyright")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument("--app", type=Path)
    target.add_argument("--prefix", type=Path, help="Zig install prefix containing share/")
    target.add_argument("--catalogs", type=Path, help="Compiled locale directory to check independently")
    args = parser.parse_args()
    if args.app:
        errors = app_errors(args.app)
    elif args.prefix:
        errors = resource_errors(args.prefix / "share")
    else:
        errors = compiled_catalog_errors(args.catalogs)
    if errors:
        print("\n".join(errors))
        return 1
    print("Ion generated resource and product identity checks: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
