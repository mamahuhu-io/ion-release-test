#!/usr/bin/env python3
"""Exercise the actual CLI and v1 wire, including all 33 languages and watchdog."""
import json
import hashlib
import os
import tempfile
from pathlib import Path
import subprocess
import sys
import time
import unittest
import zipfile

BINARY = Path(sys.argv.pop(1)).resolve()
CASES = json.loads(Path(__file__).with_name('cases.json').read_text(encoding='utf-8'))
ROLES = {'keyword', 'string', 'number', 'comment', 'property', 'function', 'type', 'tag'}
RUN_ENV = None
if os.name == 'nt':
    system_root = os.environ['SystemRoot']
    RUN_ENV = {'SystemRoot': system_root, 'PATH': str(Path(system_root) / 'System32')}


def raw(data, *args):
    return subprocess.run([str(BINARY), *(args or ['--ion-highlighter-request'])], input=data,
                          cwd=BINARY.parent, env=RUN_ENV, capture_output=True, timeout=3)


def request(language='auto', filename='sample.py', text='', budget=500):
    return dict(protocol=1, id='cli-fixture', operation='highlight', language=language,
                filename=filename, text=text, budget_ms=budget)


def highlight(value):
    output = raw(json.dumps(value).encode())
    assert output.returncode == 0 and not output.stderr, (output.returncode, output.stderr)
    response = json.loads(output.stdout)
    assert set(response) == {'protocol', 'id', 'status', 'language', 'spans'}
    assert response['protocol'] == 1 and response['id'] == value['id']
    assert response['status'] in ['ok', 'unsupported_language', 'budget_exceeded', 'error', 'too_large']
    previous = 0
    source = value['text'].encode()
    assert len(response['spans']) <= 40000 and len(output.stdout) <= 8388608
    for span in response['spans']:
        assert set(span) == {'start', 'end', 'role'}
        assert type(span['start']) is int and type(span['end']) is int
        assert previous <= span['start'] < span['end'] <= len(source) and span['role'] in ROLES
        source[:span['start']].decode()
        source[span['start']:span['end']].decode()
        previous = span['end']
    if response['status'] != 'ok':
        assert not response['spans']
    return response


class CLITests(unittest.TestCase):
    def test_info_is_strict_and_matches_33_real_cases(self):
        result = raw(b'', '--ion-highlighter-info')
        self.assertEqual(result.returncode, 0)
        self.assertFalse(result.stderr)
        info = json.loads(result.stdout)
        self.assertEqual({l['id'] for l in info['languages']}, set(CASES))
        self.assertEqual(len(info['languages']), 33)
        self.assertEqual(info['extension_id'], 'io.mamahuhu.ion.text-highlighter')
        self.assertEqual(info['name'], 'Ion Text Highlighter')
        self.assertEqual(set(info['roles']), ROLES)

    def test_all_languages_real_semantics_and_automatic_detection(self):
        for language, case in CASES.items():
            with self.subTest(language=language):
                for selection in [language, 'auto']:
                    response = highlight(request(selection, case['filename'], case['text']))
                    self.assertEqual(response['status'], 'ok')
                    self.assertEqual(response['language'], language)
                    self.assertTrue(response['spans'])
                    if 'expected' in case:
                        text, role = case['expected']
                        self.assertTrue(any(case['text'].encode()[s['start']:s['end']].decode() == text and s['role'] == role
                                            for s in response['spans']), (language, response))

    def test_multiline_strings_nested_comments_and_incomplete_syntax(self):
        for language, source in [('rust', '/* 中文😀 /* nested */ */\nlet s=r##"first\nsecond😀"##;'),
                                  ('python', 'message=f"""中文😀 e\u0301\n{len("nested")}\n"""'),
                                  ('java', '/* 中文😀 */ class X { String s="""\nhello\n"""; }'),
                                  ('typescript', 'function incomplete( { "unfinished'),
                                  ('shell', 'cat <<EOF\n中文😀\nEOF\n')]:
            self.assertEqual(highlight(request(language, 'file', source))['status'], 'ok')

    def test_html_json_and_unknown_mime_are_not_misclassified(self):
        source = '<script type="application/ld+json">{"count":42}</script><script type="text/template">const secret=73;</script>'
        result = highlight(request('html', 'x.html', source))
        self.assertEqual(result['status'], 'ok')
        numbers = [source.encode()[s['start']:s['end']].decode() for s in result['spans'] if s['role']=='number']
        self.assertIn('42', numbers)
        self.assertNotIn('73', numbers)

    def test_empty_file_and_no_trailing_newline(self):
        for language, case in CASES.items():
            self.assertEqual(highlight(request(language, 'file', ''))['status'], 'ok')
            self.assertEqual(highlight(request(language, case['filename'], case['text'].rstrip('\n')))['status'], 'ok')

    def test_unsupported_never_claims_success(self):
        result = highlight(request('unknown', 'file', 'private body'))
        self.assertEqual(result['status'], 'unsupported_language')
        self.assertIsNone(result['language'])
        self.assertFalse(result['spans'])

    def test_watchdog_is_bounded_and_never_emits_partial_or_two_json_documents(self):
        # One enormous line exercises the CLI deadline while upstream code is still running.
        source = 'const a=' + '[' * 200000 + '0' + ']' * 200000
        start = time.monotonic()
        result = highlight(request('javascript', 'x.js', source, 1))
        self.assertEqual(result['status'], 'budget_exceeded')
        self.assertLess(time.monotonic() - start, 1.5)
        for _ in range(10):
            result = highlight(request('typescript', 'x.ts', 'const n=42;\n' * 2000, 1))
            self.assertIn(result['status'], ['ok', 'budget_exceeded'])

    def test_wire_limits_and_malformed_private_input(self):
        base = json.dumps(request())
        for data in [b'PRIVATE_NOT_JSON', base.encode() + base.encode(),
                     base.replace('"protocol": 1', '"protocol": 1, "protocol": 1').encode(),
                     base.replace('"protocol": 1', '"protocol": true').encode(),
                     base.replace('"protocol": 1', '"protocol": 1.0').encode(),
                     json.dumps(request(text='x' * 524289)).encode(), b' ' * 4194305]:
            result = raw(data)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(result.stdout)
            self.assertNotIn(b'PRIVATE_NOT_JSON', result.stderr)

    def test_versioned_zip_roundtrip_preserves_executable_and_capabilities(self):
        archive = BINARY.parent.with_name(BINARY.parent.name + '.zip')
        self.assertTrue(archive.is_file(), 'Check a built distribution, including its versioned archive')
        with tempfile.TemporaryDirectory(prefix='ion-text-package-check-') as tmp:
            if os.name == 'nt':
                with zipfile.ZipFile(archive) as package:
                    package.extractall(tmp)
            else:
                subprocess.run(['/usr/bin/ditto', '-x', '-k', str(archive), tmp], check=True)
            folder = Path(tmp) / BINARY.parent.name
            binary = folder / BINARY.name
            self.assertEqual(hashlib.sha256(binary.read_bytes()).digest(), hashlib.sha256(BINARY.read_bytes()).digest())
            if os.name != 'nt':
                subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(binary)], check=True, capture_output=True)
            info = json.loads(subprocess.check_output([str(binary), '--ion-highlighter-info'],
                                                      cwd=folder, env=RUN_ENV, timeout=5))
            self.assertEqual(len(info['languages']), 33)
            self.assertEqual(info['extension_id'], 'io.mamahuhu.ion.text-highlighter')
            self.assertEqual(info['name'], 'Ion Text Highlighter')
            manifest = json.loads((folder/'manifest.json').read_text())
            for name, digest in manifest['sha256'].items():
                self.assertEqual(hashlib.sha256((folder/name).read_bytes()).hexdigest(), digest)

    def test_cli_accepts_only_two_fixed_commands(self):
        for args in [[], ['--wrong'], ['--ion-highlighter-info', 'extra']]:
            result = subprocess.run([str(BINARY), *args], cwd=BINARY.parent, env=RUN_ENV,
                                    capture_output=True, timeout=3)
            self.assertEqual(result.returncode, 2)
            self.assertFalse(result.stdout)


unittest.main()
