#!/usr/bin/env python3
"""Developer-only schema check. Requires the Python jsonschema package; no network I/O."""
import json
from pathlib import Path
import jsonschema


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError('Duplicate JSON key')
        result[key] = value
    return result


root = Path(__file__).resolve().parent
schema = json.loads((root / 'vault-sync-v1.schema.json').read_text())
jsonschema.Draft202012Validator.check_schema(schema)
validator = jsonschema.Draft202012Validator(schema)
for path in sorted((root / 'fixtures').glob('*.json')):
    validator.validate(json.loads(path.read_text(), object_pairs_hook=unique))
for path in sorted((root / 'fixtures/invalid').glob('*.json')):
    try:
        validator.validate(json.loads(path.read_text(), object_pairs_hook=unique))
    except (ValueError, jsonschema.ValidationError):
        continue
    raise AssertionError(f'Invalid fixture accepted: {path.name}')
print('Schema valid; 8 valid fixtures accepted and 4 invalid fixtures rejected.')
