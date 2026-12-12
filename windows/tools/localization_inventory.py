#!/usr/bin/env python3
"""Audit Windows UI resource references using the SDK's C# syntax parser.

Set ION_DOTNET to a .NET 10 SDK executable when dotnet is not on PATH.
Apple resource matches are review candidates, never implicit translations.
Nonliteral resource selectors remain explicit manual-review sites.
"""
import argparse
import json
import os
import pathlib
import re
import shutil
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[2]
STRING = r'"(?:\\.|[^"\\])*"'
MAC_PAIR = re.compile('(' + STRING + r')\s*=\s*(' + STRING + r')\s*;')
LANGUAGES = {'zh-CN': 'zh-Hans', 'en-US': 'en', 'ja': 'ja', 'zh-Hant': 'zh-Hant', 'de': 'de', 'fr': 'fr', 'es': 'es', 'pt-BR': 'pt-BR', 'ko': 'ko', 'ru': 'ru'}


def inventory():
    dotnet = os.environ.get('ION_DOTNET') or shutil.which('dotnet')
    if not dotnet:
        raise SystemExit('A .NET 10 SDK is required; install the SDK from windows/global.json or set ION_DOTNET.')
    environment = dict(os.environ, DOTNET_NOLOGO='1', DOTNET_CLI_TELEMETRY_OPTOUT='1')
    result = subprocess.run(
        [dotnet, 'run', '--verbosity', 'quiet', '--project', str(ROOT / 'windows/tools/LocalizationSource/LocalizationSource.csproj'), '--', str(ROOT)],
        cwd=ROOT, env=environment, capture_output=True, text=True, check=False,
    )
    if result.returncode:
        raise SystemExit(result.stdout + result.stderr)
    # Build diagnostics may precede the single JSON result.
    sources = json.loads(result.stdout.splitlines()[-1])
    rows, formats, direct, dynamic = {}, {}, {}, []
    for source in sources:
        dynamic.extend(source['dynamic'])
        for entry in source['rows']:
            target = rows if entry['kind'] == 'legacy' else formats if entry['kind'] == 'format' else direct
            identity = entry['english'] if entry['kind'] != 'key' else entry['key']
            row = target.setdefault(identity, {'key': entry['key'], 'chinese': entry['chinese'], 'locations': []})
            if entry['chinese'] != row['chinese']:
                row.setdefault('chineseAlternatives', []).append(entry['chinese'])
            row['locations'].append({'path': entry['path'], 'line': entry['line']})
    mac = {}
    for language, folder in LANGUAGES.items():
        path = ROOT / 'macos/Sources/Localization' / (folder + '.lproj') / 'Localizable.strings'
        mac[language] = {json.loads(a): json.loads(b) for a, b in MAC_PAIR.findall(path.read_text())}
    for english, row in rows.items():
        row['exactMacTranslations'] = {language: catalog[english] for language, catalog in mac.items() if english in catalog}
    return {'schema': 2, 'languages': list(LANGUAGES), 'literalPairs': rows,
            'formatPairs': formats, 'directKeys': direct, 'dynamicOrLanguageBranches': dynamic}


def unique_catalog(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Duplicate localization resource key: ' + key)
        result[key] = value
    return result


def catalog_failures(report, catalogs):
    """Check source usage as well as catalog equality; equal omissions must fail."""
    failures = [f"Unresolved resource selector: {site['path']}:{site['line']} ({site['call']})"
                for site in report.get('dynamicOrLanguageBranches', [])]
    english = catalogs['en-US']
    groups = [report['literalPairs'], report['formatPairs'], report['directKeys']]
    required = {row['key']: row for group in groups for row in group.values()}
    for language, catalog in catalogs.items():
        for key in sorted(required.keys() - catalog.keys()):
            location = required[key]['locations'][0]
            failures.append(f"{language}: missing {key!r} ({location['path']}:{location['line']})")
        if catalog.keys() != english.keys():
            failures.append(f'{language}: catalog keys differ from en-US')
        for key, value in catalog.items():
            if not isinstance(value, str) or not value.strip():
                failures.append(f'{language}: empty or invalid value for {key!r}')
            elif key.startswith('format.') and key in english:
                indices = lambda text: sorted(re.findall(r'(?<!\{)\{(\d+)(?:[^{}]*)\}(?!\})', text))
                if indices(value) != indices(english[key]):
                    failures.append(f'{language}: format placeholders differ for {key!r}')
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=pathlib.Path)
    parser.add_argument('--check-catalogs', action='store_true', help='Check source keys, interpolated format keys, catalog parity and placeholders')
    args = parser.parse_args()
    report = inventory()
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    if args.check_catalogs:
        catalogs = {language: json.loads((ROOT / 'windows/Ion.Platform/Resources/Localization' / (language + '.json')).read_text(), object_pairs_hook=unique_catalog) for language in LANGUAGES}
        failures = catalog_failures(report, catalogs)
        if failures:
            raise SystemExit('\n'.join(failures))
    print(json.dumps({'literalPairs': len(report['literalPairs']), 'formatPairs': len(report['formatPairs']),
                      'directKeys': len(report['directKeys']), 'dynamicReviewSites': len(report['dynamicOrLanguageBranches']),
                      'catalogsChecked': args.check_catalogs}))


if __name__ == '__main__':
    main()
