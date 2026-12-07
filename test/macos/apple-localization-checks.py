#!/usr/bin/env python3
"""Validate Apple UI string tables and optional built app resources.

Run: python3 test/macos/apple-localization-checks.py [--macos-app PATH] [--ios-app PATH]
"""
import argparse
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
LANGUAGE_SOURCE = ROOT / 'macos/Sources/Helpers/L10n.swift'
LANGUAGES = tuple(re.findall(r'^    case \w+ = "([^"]+)"$', LANGUAGE_SOURCE.read_text(), re.M))
PAIR = re.compile(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*");')
FORMAT = re.compile(r'%(?:\d+\$)?[-+ #0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|ll|[hljztL])?[@diouxXfFeEgGcCsSp]')


def table(path):
    data = path.read_bytes()
    if data.startswith(b'bplist'):
        return plistlib.loads(data)
    pairs = [(json.loads(k), json.loads(v)) for k, v in PAIR.findall(data.decode('utf-16' if data.startswith((b'\xff\xfe', b'\xfe\xff')) else 'utf-8'))]
    if len(dict(pairs)) != len(pairs):
        raise AssertionError(f'duplicate localization keys: {path}')
    subprocess.run(['plutil', '-lint', str(path)], check=True, capture_output=True)
    return dict(pairs)


def formats(value):
    return sorted(FORMAT.findall(value.replace('%%', '')))


def validate_resources(resources):
    tables = {lang: table(resources / f'{lang}.lproj/Localizable.strings') for lang in LANGUAGES}
    for lang in LANGUAGES:
        assert tables['en'].keys() == tables[lang].keys(), f'{lang}: translation keys differ'
    for key in tables['en']:
        for lang in LANGUAGES:
            value = tables[lang][key]
            assert value, f'empty {lang} translation: {key}'
            assert formats(key) == formats(value), f'{lang} placeholder mismatch: {key!r}'
            assert 'ZXQ' not in value, f'{lang} unresolved translation marker: {key!r}'
            if lang not in ('en', 'zh-Hans'):
                for token in re.findall(r'`[^`]+`|\b(?:Ion|SSH|SFTP|iCloud|CloudKit|OpenSSH|Ed25519|RSA)\b', tables['en'][key]):
                    assert token in value, f'{lang} lost technical identifier {token!r}: {key!r}'
    permissions = {lang: table(resources / f'{lang}.lproj/InfoPlist.strings') for lang in LANGUAGES}
    for lang, entries in permissions.items():
        assert entries.keys() == permissions['en'].keys(), f'{lang}: permission keys differ'
        assert all(entries.values()), f'{lang}: empty permission explanation'
    return {'ui': tables, 'permissions': permissions}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--macos-app', type=Path)
    parser.add_argument('--ios-app', type=Path)
    parser.add_argument('--run-logic-tests', action='store_true')
    parser.add_argument('--list-languages', action='store_true')
    args = parser.parse_args()
    if args.list_languages:
        print('\n'.join(LANGUAGES))
        return
    source = ROOT / 'macos/Sources/Localization'
    validated = validate_resources(source)
    tables = validated['ui']
    assert len(set(LANGUAGES)) == len(LANGUAGES), 'duplicate registered language code'
    project = (ROOT / 'macos/Ghostty.xcodeproj/project.pbxproj').read_text()
    regions = re.search(r'knownRegions = \((.*?)\);', project, re.S).group(1)
    declared = {part.strip().strip('"') for part in regions.split(',')}
    assert set(LANGUAGES) <= declared, 'registered languages missing from Xcode knownRegions'
    # Static Swift UI labels must have resource keys; interpolated messages are checked
    # separately through their position-preserving runtime tests and table validation.
    for swift in (ROOT / 'macos/Sources').rglob('*.swift'):
        for literal in re.findall(r'L10n\.tr\(("(?:[^"\\]|\\.)*")\)', swift.read_text()):
            if r'\(' in literal:
                continue
            key = json.loads(literal)
            assert key in tables['en'], f'untranslated static UI key: {swift}: {key}'
    # Every static Interface Builder title has a translation, except the brand name.
    for nib in (ROOT / 'macos/Sources').rglob('*.xib'):
        for element in ET.parse(nib).getroot().iter():
            value = element.get('title')
            if value and re.search('[A-Za-z]', value) and value != 'Ion':
                assert value in tables['zh-Hans'], f'untranslated nib title: {nib}: {value}'
    # UI metadata originates in Zig, but is localized only at the Apple presentation boundary.
    metadata = (ROOT / 'src/config/settings.zig').read_text()
    for key in re.findall(r'\.(?:title|description) = "((?:[^"\\]|\\.)*)"', metadata):
        assert key in tables['zh-Hans'], f'untranslated settings metadata: {key}'
    for app, relative in [(args.macos_app, 'Contents/Resources'), (args.ios_app, '')]:
        if app:
            packaged = validate_resources(app / relative)
            assert packaged == validated, f'packaged translations or permissions differ: {app}'
    if args.ios_app:
        assert not list(args.ios_app.rglob('MainMenu.nib')), 'macOS menu shipped on iOS'
    if args.run_logic_tests:
        with tempfile.TemporaryDirectory(prefix='ion-language-tests-', dir='/tmp') as folder:
            folder = Path(folder)
            for language in LANGUAGES:
                shutil.copytree(source / f'{language}.lproj', folder / f'{language}.lproj')
            executable = folder / 'localization-tests'
            subprocess.run([
                'xcrun', 'swiftc', '-module-cache-path', str(folder / 'modules'),
                str(ROOT / 'macos/Sources/Helpers/L10n.swift'),
                str(ROOT / 'macos/Sources/Helpers/AppLanguagePreferences.swift'),
                str(ROOT / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'),
                str(ROOT / 'macos/Sources/App/iOS/MobileConnectionState.swift'),
                str(ROOT / 'macos/Tests/LocalizationExpectations.swift'),
                str(ROOT / 'test/macos/apple-localization-tests.swift'), '-o', str(executable)
            ], check=True)
            for language in LANGUAGES:
                subprocess.run([str(executable), language], check=True)
    print(f'PASS: {len(LANGUAGES)} languages, {len(tables["en"])} entries each, placeholders, nib titles, settings metadata and requested app bundles')


if __name__ == '__main__':
    try:
        main()
    except (AssertionError, OSError, subprocess.CalledProcessError) as error:
        print(f'FAIL: {error}', file=sys.stderr)
        sys.exit(1)
