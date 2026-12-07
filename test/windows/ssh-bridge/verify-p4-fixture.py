#!/usr/bin/env python3
"""Independent audit: two five-connection terminal runs, then two four-connection UI runs."""
import argparse
from collections import Counter
import json
from pathlib import Path

p = argparse.ArgumentParser()
p.add_argument('server', type=Path)
p.add_argument('arm64_terminal', type=Path)
p.add_argument('x64_terminal', type=Path)
p.add_argument('arm64_ui', type=Path)
p.add_argument('x64_ui', type=Path)
p.add_argument('--manual', action='store_true')
a = p.parse_args()
events = [json.loads(line) for line in a.server.read_text().splitlines()]
ids = sorted({r['id'] for r in events if r['event'] == 'connection'})
assert ids == list(range(1, 20 if a.manual else 19)), ids
summary = []
for identity in ids:
    rows = [r for r in events if r['id'] == identity]
    c = Counter(r['event'] for r in rows)
    for event in ['connection', 'authentication', 'shell', 'shell-exit', 'child-reaped', 'disconnected']:
        assert c[event] == 1, (identity, event, c)
    assert all(r['success'] for r in rows if r['event'] == 'authentication'), rows
    if identity in [1, 6]:
        assert c['ctrl-c-byte'] == 1 and any(r['event'] == 'resize' and r['cols'] == 97 and r['rows'] == 29 for r in rows), rows
    if identity in [3, 8]:
        assert c['sftp'] == 1 and any(r['event'] == 'resize' and r['cols'] == 101 and r['rows'] == 31 for r in rows), rows
    if identity in [4, 9]:
        assert c['fault-stall'] == 1, rows
    if identity in [12, 16]:
        assert c['fault-drop'] == 1 and c['sftp'] >= 3, rows
    if identity in [2, 7]:
        assert all(r.get('method') == 'publickey' for r in rows if r['event'] == 'authentication'), rows
    if 11 <= identity <= 18:
        assert c['sftp'] > 0, rows
    summary.append(dict(id=identity, counts=dict(c)))
for path in [a.arm64_terminal, a.x64_terminal]:
    lines = path.read_text().splitlines()
    assert lines[-1] == 'PASS P4c 23 checks', (path, lines[-1:])
    assert sum(line.startswith('PASS P4c ') for line in lines) == 24
for path in [a.arm64_ui, a.x64_ui]:
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    for kind, checks in [('p4', 13), ('p4-full', 9)]:
        final = [r['data'] for r in rows if r['kind'] == kind + '-acceptance']
        assert len(final) == 1 and final[0]['passed'] and final[0]['checks'] == checks, final
        assert sum(r['kind'] == kind + '-check' for r in rows) == checks
        if kind == 'p4': assert final[0]['credentials'] == 4, final
print(json.dumps(dict(passed=True, connections=summary), indent=2))
