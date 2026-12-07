#!/usr/bin/env python3
"""Independent server/UI evidence check for the sequential P2 acceptance runs."""
import argparse
from collections import Counter
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('server', type=Path)
parser.add_argument('arm64_ui', type=Path)
parser.add_argument('x64_ui', type=Path)
args = parser.parse_args()
events = [json.loads(line) for line in args.server.read_text().splitlines()]
identities = sorted({row['id'] for row in events if row['event'] == 'connection'})
assert identities == list(range(1, 19)), identities
connections = []
for identity in identities:
    rows = [row for row in events if row['id'] == identity]
    count = Counter(row['event'] for row in rows)
    for event in ['connection', 'authentication', 'shell', 'shell-exit', 'child-reaped', 'disconnected']:
        assert count[event] == 1, (identity, event, count)
    assert all(row['success'] for row in rows if row['event'] == 'authentication')
    if identity <= 4:
        assert count['sftp'] > 0, rows
    connections.append(dict(id=identity, authentications=1, shells=1, sftp_channels=count['sftp'], reaped=True))
for first in [1, 3]:
    codes = [row['code'] for row in events if row['event'] == 'shell-exit' and row['id'] in [first, first + 1]]
    assert len(codes) == 2 and sum(code < 0 for code in codes) == 1 and 0 in codes, codes
ui = []
for path in [args.arm64_ui, args.x64_ui]:
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    final = [row['data'] for row in rows if row['kind'] == 'p2-acceptance']
    assert len(final) == 1 and final[0]['passed'] and final[0]['checks'] == 17, final
    assert final[0]['keyCount'] == 1 and final[0]['credentialCount'] == 2, final
    assert sum(row['kind'] == 'p2-check' for row in rows) == 17
    ui.append(final[0])
print(json.dumps(dict(passed=True, ui=ui, connections=connections), indent=2))
