#!/usr/bin/env python3
"""Check Ion product source and optionally generated resources or an app."""
import argparse
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "dist"))
from product_identity import app_errors, resource_errors, source_catalog_errors


def reject(errors, path, text, pattern, reason):
    for number, line in enumerate(text.splitlines(), 1):
        if re.search(pattern, line):
            errors.append(f"{path}:{number}: {reason}")


def governance_errors(root):
    errors = []
    # Check all supported locations so a higher-priority file cannot silently
    # restore inherited owners when the root file is clean.
    for name in ("CODEOWNERS", ".github/CODEOWNERS", "docs/CODEOWNERS"):
        path = root / name
        if not path.exists():
            continue
        text = path.read_text()
        reject(errors, name, text,
               r"(?i)@(?:ghostty-org|ghosty-org)(?:/|\b)|@mitchellh\b|"
               r"(?:the |Ultimately )Ghostty project|Ghostty follows|Ultimately Ghostty",
               "Ion governance must not assign upstream maintainers or governance")
        reject(errors, name, text, r"com\.mitchellh\.ghostty\.pot",
               "code ownership must not reference the obsolete translation template")
    return errors



def ios_product_errors(root):
    name = "macos/Ghostty.xcodeproj/project.pbxproj"
    text = (root / name).read_text()
    errors = []
    target = re.search(r'name = "Ghostty-iOS";\s+productName = ([^;]+);\s+'
                       r'productReference = ([A-F0-9]+)', text)
    if not target or target[1].strip('"') != "Ion":
        errors.append(f"{name}: iOS target product name must be Ion")
    if target:
        reference = re.search(re.escape(target[2]) + r' /\*[^*]+\*/ = \{([^\n]+)', text)
        if not reference or not re.search(r'path = "?Ion\.app"?;', reference[1]):
            errors.append(f"{name}: iOS product reference must be Ion.app")
    configurations = {}
    for settings, configuration in re.findall(
            r'isa = XCBuildConfiguration;\s+buildSettings = \{(.*?)\n\s*\};\s+name = ([^;]+);',
            text, re.S):
        if "PRODUCT_BUNDLE_IDENTIFIER = io.mamahuhu.ion.ios;" not in settings:
            continue
        configurations[configuration] = settings
        for key, expected in (("PRODUCT_NAME", "Ion"),
                              ("INFOPLIST_KEY_CFBundleDisplayName", "Ion"),
                              ("PRODUCT_MODULE_NAME", "Ghostty_iOS")):
            if not re.search(r'\b' + key + r' = "?' + expected + r'"?;', settings):
                errors.append(f"{name}: iOS {configuration} {key} must be {expected}")
    if set(configurations) != {"Debug", "Release", "ReleaseLocal"}:
        errors.append(f"{name}: missing expected Ion iOS configurations")
    return errors


def source_errors(root):
    errors = governance_errors(root)
    errors.extend(ios_product_errors(root))
    for name in ("CONTRIBUTING.md", "HACKING.md", ".github/ISSUE_TEMPLATE/config.yml"):
        text = (root / name).read_text()
        reject(errors, name, text, r"https://github\.com/ghostty-org/ghostty/(?:issues|discussions)",
               "Ion reports must not be sent to the upstream tracker")

    for folder in (".github/workflows", ".github/DISCUSSION_TEMPLATE"):
        for path in (root / folder).glob("*.yml"):
            reject(errors, path.relative_to(root), path.read_text(),
                   r"namespace-profile-ghostty|ghostty-org/ghostty|secrets\.VOUCH_|ghostty-deps",
                   "active Ion automation must not depend on Ghostty infrastructure")

    for path in (root / "src/cli").glob("*.zig"):
        if path.name == "boo.zig":  # Documentation describes the upstream animation.
            continue
        lines = path.read_text().splitlines()
        for number, line in enumerate(lines, 1):
            # CLI doc comments become generated help. Multiline literals become output.
            if line.lstrip().startswith(("///", "\\\\")) or ('"' in line and not line.lstrip().startswith("//")):
                if re.search(r"\bGhostty\b(?!\s+\d)|`ghostty(?:\s|`)", line):
                    errors.append(f"{path.relative_to(root)}:{number}: old CLI product name")

    errors.extend(source_catalog_errors(root / "po"))

    license_text = (root / "LICENSE").read_text()
    if "Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors" not in license_text:
        errors.append("LICENSE: upstream copyright notice is required")
    if not (root / "po/io.mamahuhu.ion.pot").exists():
        errors.append("po: Ion gettext template is missing")

    # These executable strings previously escaped CLI-only/doc-comment checks.
    for path in (root / "src").rglob("*.zig"):
        reject(errors, path.relative_to(root), path.read_text(),
               r'makeprg=ghostty\b|"ghostty version=',
               "Ion tooling and startup logs must use the Ion product name")
    sublime = (root / "src/extra/sublime.zig").read_text()
    if not re.search(r"(?m)^.*\\\\  - ion$", sublime):
        errors.append("src/extra/sublime.zig: missing .ion file extension")
    for path in (root / "src/shell-integration").rglob("*"):
        if path.is_file():
            visible = "\n".join(line for line in path.read_text().splitlines()
                                if not line.lstrip().startswith("#"))
            reject(errors, path.relative_to(root), visible,
                   r"\bGhostty\b",
                   "shell integration describes the Ion product")
    tests = root / "macos/Tests/Update/ReleaseNotesTests.swift"
    reject(errors, tests.relative_to(root), tests.read_text(),
           r"https://(?:ghostty\.org|github\.com/ghostty-org/ghostty)/",
           "Ion release note assertions must use Ion endpoints")
    reject(errors, "macos/Sources/Features/Update/UpdateViewModel.swift",
           (root / "macos/Sources/Features/Update/UpdateViewModel.swift").read_text(),
           r"View GitHub Commit", "release-note buttons must describe the Ion destination")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path)
    parser.add_argument("--prefix", type=Path)
    args = parser.parse_args()
    errors = source_errors(ROOT)
    if args.app:
        errors.extend(app_errors(args.app))
    if args.prefix:
        errors.extend(resource_errors(args.prefix / "share"))
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print("Ion product source, attribution and requested artifact checks: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
