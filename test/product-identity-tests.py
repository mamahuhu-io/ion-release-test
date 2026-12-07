#!/usr/bin/env python3
"""Regression checks for real product naming omissions and safe resource cleanup."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "dist"))
from product_identity import (COPYRIGHT, app_errors, compiled_catalog_errors,
                              resource_errors, source_catalog_errors)

spec = importlib.util.spec_from_file_location("source_identity", ROOT / ".github/scripts/check-product-identity.py")
source_identity = importlib.util.module_from_spec(spec)
spec.loader.exec_module(source_identity)


def write(root, name, text):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    return path


PO_HEADER = ('msgid ""\nmsgstr ""\n'
             '"Content-Type: text/plain; charset=UTF-8\\n"\n'
             '"Plural-Forms: nplurals=2; plural=(n != 1);\\n"\n\n')


def compile_catalog(directory, locale, body):
    source = write(directory, locale + ".po", PO_HEADER + body)
    output = directory / locale / "LC_MESSAGES/io.mamahuhu.ion.mo"
    output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["msgfmt", "--output-file=" + str(output), str(source)],
                   check=True, capture_output=True)
    return output


class ProductIdentityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        folder = tempfile.TemporaryDirectory()
        cls.addClassCleanup(folder.cleanup)
        path = compile_catalog(Path(folder.name), "ja", 'msgid "Open in Ion"\nmsgstr "Ionで開く"\n')
        cls.valid_mo = path.read_bytes()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = self.root / "Ion.app"
        self.resources = self.app / "Contents/Resources"
        info = {"CFBundleDisplayName": "Ion", "CFBundleExecutable": "ion",
                "CFBundleIdentifier": "io.mamahuhu.ion"}
        write(self.app, "Contents/Info.plist", plistlib.dumps(info).decode())
        for name in ("vim/vimfiles/compiler/ghostty.vim", "nvim/site/compiler/ghostty.vim"):
            write(self.resources, name, "let current_compiler = 'ghostty'\nCompilerSet makeprg=ion\\ +validate-config\\ --config-file=%:S\n")
        write(self.resources, "bat/syntaxes/ghostty.sublime-syntax",
              "name: Ion Config\nfile_extensions:\n  - ion\n  - ghostty\nscope: source.ghostty\n")
        write(self.resources, "ghostty/shell-integration/fish/vendor_conf.d/ion-shell-integration.fish",
              'function ssh --description "SSH wrapper with Ion integration"\n# xterm-ghostty\n')
        for section in (1, 5):
            write(self.resources, f"man/man{section}/ion.{section}", f'.TH "ION" "{section}"\n')
        write(self.resources, "OpenSourceLicenses.txt", COPYRIGHT)
        for source in (ROOT / "po").glob("*.po"):
            path = self.resources / "locale" / source.stem / "LC_MESSAGES/io.mamahuhu.ion.mo"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(self.valid_mo)

    def test_valid_bundle_retains_upstream_identifiers(self):
        self.assertEqual(app_errors(self.app), [])

    def test_debug_bundle_requires_its_own_display_name(self):
        path = self.app / "Contents/Info.plist"
        info = plistlib.loads(path.read_bytes())
        info["CFBundleIdentifier"] = "io.mamahuhu.ion.debug"
        path.write_bytes(plistlib.dumps(info))
        self.assertTrue(any("CFBundleDisplayName must be Ion Debug" in error for error in app_errors(self.app)))
        info["CFBundleDisplayName"] = "Ion Debug"
        path.write_bytes(plistlib.dumps(info))
        self.assertEqual(app_errors(self.app), [])

    def test_reject_obsolete_manuals(self):
        for name in ("man/man1/ghostty.1", "man/man5/ghostty.5.gz", "ghostty/doc/ghostty.1.html"):
            with self.subTest(name=name):
                path = write(self.resources, name, "obsolete")
                self.assertTrue(any("obsolete" in error for error in app_errors(self.app)))
                path.unlink()

    def test_reject_old_editor_command(self):
        write(self.resources, "vim/vimfiles/compiler/ghostty.vim", "CompilerSet makeprg=ghostty\\ +validate-config\n")
        self.assertTrue(any("invoke ion" in error for error in app_errors(self.app)))

    def test_reject_missing_ion_extension(self):
        write(self.resources, "bat/syntaxes/ghostty.sublime-syntax", "name: Ion Config\nfile_extensions:\n  - ghostty\nscope: source.ghostty\n")
        self.assertTrue(any(".ion file extension" in error for error in app_errors(self.app)))

    def test_reject_shell_brand_and_missing_notices(self):
        write(self.resources, "ghostty/shell-integration/fish/vendor_conf.d/ion-shell-integration.fish",
              'function ssh --description "SSH wrapper with Ghostty integration"\n')
        (self.resources / "OpenSourceLicenses.txt").unlink()
        errors = app_errors(self.app)
        self.assertTrue(any("SSH wrapper" in error for error in errors))
        self.assertTrue(any("copyright" in error for error in errors))

    def test_reject_missing_or_misbranded_manual(self):
        (self.resources / "man/man1/ion.1").unlink()
        write(self.resources, "man/man5/ion.5", '.TH "GHOSTTY" "5"\n')
        errors = resource_errors(self.resources)
        self.assertTrue(any("missing Ion resource" in error for error in errors))
        self.assertTrue(any("manual title" in error for error in errors))

    def test_cleanup_is_narrow_and_idempotent(self):
        prefix = self.root / "zig-out"
        old = write(prefix, "share/man/man1/ghostty.1", "old")
        retained = [write(prefix, name, "keep") for name in
                    ("share/man/man1/ion.1", "share/ghostty/doc/libghostty.md", "share/terminfo/x/xterm-ghostty")]
        command = [sys.executable, str(ROOT / "dist/macos/prepare_product_resources.py"), "--prefix", str(prefix)]
        subprocess.run(command, check=True, capture_output=True)
        subprocess.run(command, check=True, capture_output=True)
        self.assertFalse(old.exists())
        self.assertTrue(all(path.read_text() == "keep" for path in retained))
        result = subprocess.run(command[:-1] + [str(self.app)], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(app_errors(self.app), [])

    def test_cleanup_rejects_external_symlink(self):
        prefix = self.root / "zig-out"
        outside = write(self.root, "outside", "keep")
        link = prefix / "share/man/man1/ghostty.1"
        link.parent.mkdir(parents=True)
        link.symlink_to(outside)
        result = subprocess.run([sys.executable, str(ROOT / "dist/macos/prepare_product_resources.py"),
                                 "--prefix", str(prefix)], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(outside.read_text(), "keep")

    def test_cleanup_rejects_symlinked_resource_directory(self):
        prefix = self.root / "zig-out"
        prefix.mkdir()
        outside = self.root / "external-share"
        retained = write(outside, "man/man1/ghostty.1", "keep")
        (prefix / "share").symlink_to(outside, target_is_directory=True)
        result = subprocess.run([sys.executable, str(ROOT / "dist/macos/prepare_product_resources.py"),
                                 "--prefix", str(prefix)], capture_output=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(retained.read_text(), "keep")

    def test_release_verifier_rejects_stale_bundle_before_signing_checks(self):
        spec = importlib.util.spec_from_file_location("release_verifier", ROOT / "dist/macos/verify_release.py")
        verifier = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(verifier)
        write(self.resources, "man/man1/ghostty.1", "obsolete")
        with patch.object(sys, "argv", ["verify_release", str(self.app),
                                        "--expected-team-id", "ABCDE12345"]), \
                patch.object(verifier, "require_codesign", side_effect=AssertionError("naming gate was skipped")), \
                contextlib.redirect_stderr(io.StringIO()) as output, self.assertRaises(SystemExit) as result:
            verifier.main()
        self.assertEqual(result.exception.code, 1)
        self.assertIn("obsolete Ghostty product manual", output.getvalue())

    def test_governance_rejects_inherited_owners_in_all_locations(self):
        for name in ("CODEOWNERS", ".github/CODEOWNERS", "docs/CODEOWNERS"):
            for text in ("/macos/ @ghostty-org/macos", "/po/ @ghosty-org/localization/manager",
                         "# Contact @mitchellh on Discord", "# Ghostty follows a subsystem maintainer model"):
                with self.subTest(name=name, text=text):
                    path = write(self.root, name, text)
                    self.assertTrue(source_identity.governance_errors(self.root))
                    path.unlink()

    def test_governance_rejects_obsolete_template(self):
        write(self.root, "CODEOWNERS", "/po/com.mitchellh.ghostty.pot @ion-maintainer")
        errors = source_identity.governance_errors(self.root)
        self.assertTrue(any("obsolete translation template" in error for error in errors))

    def test_governance_accepts_unassigned_and_ion_owned_rules(self):
        write(self.root, "CODEOWNERS", "# Ion ownership is not configured yet.\n")
        self.assertEqual(source_identity.governance_errors(self.root), [])
        write(self.root, "CODEOWNERS", "/po/io.mamahuhu.ion.pot @ion-maintainer\n"
              "/include/ghostty.h @ion-maintainer\n# libghostty and GhosttyKit APIs retain their names.\n")
        write(self.root, "LICENSE", COPYRIGHT)
        self.assertEqual(source_identity.governance_errors(self.root), [])

    def test_ios_product_guards_accept_real_project(self):
        self.assertEqual(source_identity.ios_product_errors(ROOT), [])

    def test_ios_product_guards_reject_old_artifact_and_configuration_names(self):
        name = "macos/Ghostty.xcodeproj/project.pbxproj"
        project = (ROOT / name).read_text()
        regressions = (
            project.replace('productName = Ion;', 'productName = "Ghostty-iOS";'),
            project.replace('path = "Ion.app";', 'path = "Ghostty-iOS.app";'),
            project.replace('PRODUCT_NAME = Ion;', 'PRODUCT_NAME = "$(TARGET_NAME)";'),
            project.replace('PRODUCT_MODULE_NAME = Ghostty_iOS;', 'PRODUCT_MODULE_NAME = Ion;'),
            project.replace('PRODUCT_BUNDLE_IDENTIFIER = io.mamahuhu.ion.ios;',
                            'PRODUCT_BUNDLE_IDENTIFIER = obsolete.ios;'),
        )
        for text in regressions:
            with self.subTest(project=text[-100:]):
                write(self.root, name, text)
                self.assertTrue(source_identity.ios_product_errors(self.root))

    def test_source_guards_catch_runtime_editor_shell_and_test_regressions(self):
        root = self.root / "source"
        write(root, "macos/Ghostty.xcodeproj/project.pbxproj",
              (ROOT / "macos/Ghostty.xcodeproj/project.pbxproj").read_text())
        for name in ("CONTRIBUTING.md", "HACKING.md", ".github/ISSUE_TEMPLATE/config.yml"):
            write(root, name, "Ion")
        write(root, "LICENSE", COPYRIGHT)
        write(root, "po/io.mamahuhu.ion.pot", "")
        write(root, "src/extra/sublime.zig", "    \\\\  - ion\n")
        write(root, "src/extra/vim.zig", "CompilerSet makeprg=ion\\ +validate-config\n")
        write(root, "macos/Tests/Update/ReleaseNotesTests.swift", "https://ion.mamahuhu.io/docs/release-notes/1-2-3")
        write(root, "macos/Sources/Features/Update/UpdateViewModel.swift", "View Commit Details")
        self.assertEqual(source_identity.source_errors(root), [])
        regressions = {
            "CODEOWNERS": "/macos/ @ghostty-org/macos",
            ".github/CODEOWNERS": "/po/com.mitchellh.ghostty.pot @ion-maintainer",
            "src/global.zig": 'std.log.info("ghostty version={s}");',
            "src/extra/vim.zig": "CompilerSet makeprg=ghostty\\ +validate-config",
            "src/shell-integration/fish/ion.fish": 'description "SSH wrapper with Ghostty integration"',
            "macos/Tests/Update/ReleaseNotesTests.swift": 'https://ghostty.org/docs/install/release-notes/1-2-3',
            "macos/Sources/Features/Update/UpdateViewModel.swift": 'return "View GitHub Commit"',
            "src/cli/example.zig": 'try stdout.print("Run the Ghostty terminal emulator");',
        }
        for name, text in regressions.items():
            with self.subTest(name=name):
                path = write(root, name, text)
                self.assertTrue(source_identity.source_errors(root))
                path.write_text("Ion")


    def test_unicode_and_inflected_brands_rejected_in_po_and_mo(self):
        for translation in ("Ghosttyで開く", "Ghostty에서 열기", "פתח/י בGhostty", "Oscail i nGhostty", "Otvori u Ghosttyju"):
            with self.subTest(translation=translation):
                directory = self.root / "translations"
                body = 'msgid "Open in Ion"\nmsgstr ' + json.dumps(translation, ensure_ascii=False) + '\n'
                compile_catalog(directory, "xx", body)
                self.assertTrue(source_catalog_errors(directory))
                self.assertTrue(compiled_catalog_errors(directory, {"xx"}))

    def test_continuations_context_and_plural_translations(self):
        directory = self.root / "translations"
        body = ('msgctxt "GhosttyInternalMenu"\nmsgid "Open in Ion"\nmsgstr ""\n'
                '"Ghos"\n"ttyで開く"\n\n'
                'msgid "Ion window"\nmsgid_plural "Ion windows"\n'
                'msgstr[0] "Ion window"\nmsgstr[1] "Ghosttyju"\n')
        compile_catalog(directory, "xx", body)
        self.assertEqual(len(source_catalog_errors(directory)), 2)
        self.assertEqual(len(compiled_catalog_errors(directory, {"xx"})), 2)

    def test_catalog_checks_preserve_copyright_api_and_private_identifiers(self):
        directory = self.root / "translations"
        messages = [COPYRIGHT, "libghostty, GhosttyKit and xterm-ghostty", "GHOSTTY_QUICK_TERMINAL", "GhosttyCommit / GhosttyBuild"]
        body = "\n".join('msgid ' + json.dumps(text) + '\nmsgstr ' + json.dumps(text) + '\n'
                         for text in messages)
        body += '\nmsgctxt "GhosttyInternalMenu"\nmsgid "Open in Ion"\nmsgstr "Ionで開く"\n'
        compile_catalog(directory, "xx", body)
        self.assertEqual(source_catalog_errors(directory), [])
        self.assertEqual(compiled_catalog_errors(directory, {"xx"}), [])

    def test_missing_and_invalid_compiled_catalogs_fail_closed(self):
        directory = self.root / "translations"
        errors = compiled_catalog_errors(directory, {"ja"})
        self.assertTrue(any("missing compiled" in error for error in errors))
        write(directory, "ja/LC_MESSAGES/io.mamahuhu.ion.mo", "invalid")
        self.assertTrue(any("invalid compiled catalog" in error
                            for error in compiled_catalog_errors(directory, {"ja"})))

    def test_app_gate_checks_compiled_translations(self):
        compile_catalog(self.resources / "locale", "ja", 'msgid "Open in Ion"\nmsgstr "Ghosttyで開く"\n')
        self.assertTrue(any("old product name in compiled" in error for error in app_errors(self.app)))


if __name__ == "__main__":
    unittest.main()
