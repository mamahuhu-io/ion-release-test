#!/usr/bin/env python3
"""Regression checks for omissions hidden by equal language catalog sizes."""
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('localization_inventory', Path(__file__).resolve().parents[2] / 'windows/tools/localization_inventory.py')
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class CatalogAuditTests(unittest.TestCase):
    def report(self, kind='literalPairs', key='legacy.Ready'):
        result = {'literalPairs': {}, 'formatPairs': {}, 'directKeys': {}}
        result[kind]['message'] = {'key': key, 'locations': [{'path': 'windows/Ion.App/Fixture.cs', 'line': 7}]}
        return result

    def test_equal_omissions_do_not_pass(self):
        failures = audit.catalog_failures(self.report(), {'en-US': {}, 'ja': {}})
        self.assertEqual(len(failures), 2)
        self.assertTrue(all('Fixture.cs:7' in failure for failure in failures))

    def test_dynamic_format_key_is_required(self):
        failures = audit.catalog_failures(self.report('formatPairs', 'format.{0} files'), {'en-US': {}, 'ja': {}})
        self.assertTrue(any('format.{0} files' in failure for failure in failures))

    def test_direct_key_is_required(self):
        self.assertTrue(audit.catalog_failures(self.report('directKeys', 'language.label'), {'en-US': {}}))

    def test_mismatched_placeholders_fail(self):
        catalogs = {'en-US': {'format.{0} files': '{0} files'}, 'ja': {'format.{0} files': 'ファイル'}}
        self.assertTrue(any('placeholders differ' in x for x in audit.catalog_failures(self.report('formatPairs', 'format.{0} files'), catalogs)))

    def test_valid_translations_pass(self):
        catalogs = {'en-US': {'format.{0} files': '{0} files'}, 'ja': {'format.{0} files': '{0} 個のファイル'}}
        self.assertEqual(audit.catalog_failures(self.report('formatPairs', 'format.{0} files'), catalogs), [])

    def test_unresolved_selector_is_not_silently_ignored(self):
        report = self.report()
        report['dynamicOrLanguageBranches'] = [{'path': 'fixture.cs', 'line': 3, 'call': 'Text'}]
        self.assertTrue(any('Unresolved resource selector' in x for x in audit.catalog_failures(report, {'en-US': {'legacy.Ready': 'Ready'}})))

    def test_apple_translation_candidates_are_still_discovered(self):
        self.assertEqual(audit.MAC_PAIR.findall('"Ready" = "Bereit";'), [('"Ready"', '"Bereit"')])

    def test_duplicate_resource_keys_fail(self):
        with self.assertRaises(ValueError):
            audit.unique_catalog([('key', 'first'), ('key', 'second')])


if __name__ == '__main__':
    unittest.main()
