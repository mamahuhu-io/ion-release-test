#!/usr/bin/env python3
"""Exercise public-source guards against synthetic exported trees."""

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

CHECKER = Path(__file__).with_name("public-source-checks.py")
ENTRY_POINTS = (
    "README.md", "LICENSE", "CONTRIBUTING.md", "SECURITY.md", "CODE_OF_CONDUCT.md",
    "CHANGELOG.md", "HACKING.md", "PACKAGING.md", "docs/platform-support.md",
    "docs/release-checklist.md", "docs/release-supply-chain.md", "docs/signing-setup.md",
    "docs/open-source-notices.md", "docs/dependency-inventory.json", "docs/README.md",
    "test/README.md", "test/windows/README.md", "test/webdav/README.md",
    "docs/documentation-policy.md", "docs/public-source-audit.md",
    "docs/android-validation.md", "docs/windows-installation-and-updates.md",
)


class PublicSourceGuards(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="ion-public-source-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        for name in ENTRY_POINTS:
            self.write(name, "English documentation.\n")
        shutil.copy2(CHECKER, self.root / "test/public-source-checks.py")

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def check(self, success, expected=""):
        result = subprocess.run(
            [sys.executable, str(self.root / "test/public-source-checks.py"), "--snapshot"],
            capture_output=True, text=True, check=False,
        )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, success, output)
        self.assertIn(expected, output)

    def test_clean_export(self):
        self.check(True)

    def test_document_prose_has_original_line_number(self):
        self.write("docs/example.md", "# Guide\n\n中文说明\n")
        self.check(False, "Use English documentation prose: docs/example.md:3")

    def test_unicode_examples_and_translations(self):
        self.write("docs/example.md", "Use `中文.txt`.\n\n```text\n中文\n```\n~~~text\n中文\n~~~\n")
        self.write("website/src/content/guides/example-zh.md", "# 中文翻译\n")
        self.write("website/src/content/guides/example-en.md", "# English source\n")
        self.write("macos/Sources/Localization/zh-Hans.lproj/Localizable.strings", '"key" = "中文";\n')
        self.write("macos/Tests/Unicode.swift", '// A UTF-8 fixture follows.\nlet sample = "中文"\n')
        self.check(True)

    def test_translation_requires_english_source(self):
        self.write("website/src/content/guides/example-zh.md", "# 中文翻译\n")
        self.check(False, "Website translation needs an English source")

    def test_product_comment_requires_english(self):
        self.write("windows/Ion.App/Example.cs", "// 中文解释\n")
        self.check(False, "Use English explanatory comments: windows/Ion.App/Example.cs:1")

    def test_comment_may_describe_unicode_sample(self):
        self.write("macos/Sources/Example.swift", '// Measure "水" (U+6C34).\n')
        self.check(True)

    def test_private_archive_is_rejected(self):
        self.write("internal/report.md", "Private report.\n")
        self.check(False, "Local metadata or generated output in source snapshot: internal")

    def test_broken_link_is_rejected(self):
        self.write("docs/example.md", "[Missing guide](missing.md)\n")
        self.check(False, "Broken relative documentation link")


if __name__ == "__main__":
    unittest.main()
