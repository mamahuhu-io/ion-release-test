#!/usr/bin/env python3
"""Regression checks for source membership drifting between Apple targets."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("ios_platform", ROOT / ".github/scripts/check-ios-platform.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class PlatformTests(unittest.TestCase):
    def test_current_membership(self):
        self.assertEqual(guard.platform_errors(ROOT), [])

    def test_new_macos_source_must_be_explicitly_excluded(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project = root / "macos/Ghostty.xcodeproj/project.pbxproj"
            project.parent.mkdir(parents=True)
            project.write_text((ROOT / project.relative_to(root)).read_text())
            source = root / "macos/Sources/Features/SSH/NewMacFeature.swift"
            source.parent.mkdir(parents=True)
            source.write_text("import AppKit\n")
            self.assertTrue(any("NewMacFeature.swift" in error for error in guard.platform_errors(root)))

    def test_unchanged_project_before_fix_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            project = root / "macos/Ghostty.xcodeproj/project.pbxproj"
            project.parent.mkdir(parents=True)
            project.write_text((ROOT / project.relative_to(root)).read_text().replace(
                '"Features/SSH/SSHAskpass.swift",', ""))
            source = root / "macos/Sources/Features/SSH/SSHAskpass.swift"
            source.parent.mkdir(parents=True)
            source.write_text("import AppKit\n")
            self.assertTrue(any("SSHAskpass.swift" in error for error in guard.platform_errors(root)))


if __name__ == "__main__":
    unittest.main()
