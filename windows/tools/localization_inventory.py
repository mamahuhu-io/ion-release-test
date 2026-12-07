#!/usr/bin/env python3
"""Inventory authored bilingual Windows UI without executing or uploading text.

Exact macOS resource matches are review candidates, never implicit translations.
Interpolated strings and direct-language branches remain separate audit items.
"""
import argparse
import json
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
STRING = r'"(?:\\.|[^"\\])*"'
PAIR = re.compile(r'\b(?:L|T|Local|Legacy)\(\s*(' + STRING + r')\s*,\s*(' + STRING + r')')
MAC_PAIR = re.compile('(' + STRING + r')\s*=\s*(' + STRING + r')\s*;')
LANGUAGES = {'zh-CN': 'zh-Hans', 'en-US': 'en', 'ja': 'ja', 'zh-Hant': 'zh-Hant', 'de': 'de', 'fr': 'fr', 'es': 'es', 'pt-BR': 'pt-BR', 'ko': 'ko', 'ru': 'ru'}


def inventory():
    rows = {}
    dynamic = []
    for path in sorted((ROOT / 'windows').rglob('*.cs')):
        if any(part in path.parts for part in ('artifacts', 'bin', 'obj', 'Ion.Tests')) or 'Acceptance' in path.name:
            continue
        text = path.read_text()
        relative = str(path.relative_to(ROOT))
        for match in PAIR.finditer(text):
            try:
                chinese, english = map(json.loads, match.groups())
            except json.JSONDecodeError:
                # C#-specific escaping needs a C# parser, never guess its meaning.
                continue
            row = rows.setdefault(english, {'chinese': chinese, 'locations': []})
            if row['chinese'] != chinese:
                row.setdefault('chineseAlternatives', []).append(chinese)
            row['locations'].append({'path': relative, 'line': text.count('\n', 0, match.start()) + 1})
        for match in re.finditer(r'\b(?:L|T|Local|Legacy)\(\s*\$"|\bChinese\s*\?|\bLanguage\s*==\s*"zh-CN"', text):
            dynamic.append({'path': relative, 'line': text.count('\n', 0, match.start()) + 1})
    mac = {}
    for language, folder in LANGUAGES.items():
        path = ROOT / 'macos/Sources/Localization' / (folder + '.lproj') / 'Localizable.strings'
        mac[language] = {json.loads(a): json.loads(b) for a, b in MAC_PAIR.findall(path.read_text())}
    for english, row in rows.items():
        row['exactMacTranslations'] = {language: catalog[english] for language, catalog in mac.items() if english in catalog}
    return {'schema': 1, 'languages': list(LANGUAGES), 'literalPairs': rows, 'dynamicOrLanguageBranches': dynamic}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=pathlib.Path)
    parser.add_argument('--check-catalogs', action='store_true', help='Fail unless every inventoried static call has all ten resource keys; dynamic calls still require separate review')
    args = parser.parse_args()
    report = inventory()
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    exact = sum(all(language in row['exactMacTranslations'] for language in LANGUAGES) for row in report['literalPairs'].values())
    if args.check_catalogs:
        catalogs = {language: json.loads((ROOT / 'windows/Ion.Platform/Resources/Localization' / (language + '.json')).read_text()) for language in LANGUAGES}
        missing = {language: sum('legacy.' + text not in catalog for text in report['literalPairs']) for language, catalog in catalogs.items()}
        print(json.dumps({'missingStaticKeys': missing, 'dynamicReviewSites': len(report['dynamicOrLanguageBranches'])}))
        if any(missing.values()):
            raise SystemExit(1)
    print(json.dumps({'literalPairs': len(report['literalPairs']), 'allTenExactMacMatches': exact, 'dynamicOrLanguageBranches': len(report['dynamicOrLanguageBranches'])}))


if __name__ == '__main__':
    main()
