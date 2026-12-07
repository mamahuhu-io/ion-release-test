#!/usr/bin/env python3
"""Independent evidence for sequential ARM64/x64 GUI then protocol runs."""
import argparse
from collections import Counter
import json
from pathlib import Path

p = argparse.ArgumentParser()
p.add_argument('server', type=Path)
p.add_argument('arm64_ui', type=Path)
p.add_argument('x64_ui', type=Path)
p.add_argument('--x64-first', type=int, default=12)
p.add_argument('--last-connection', type=int, default=36)
a = p.parse_args()
events = [json.loads(line) for line in a.server.read_text().splitlines()]
ids = sorted({r['id'] for r in events if r['event'] == 'connection'})
assert ids == list(range(1, a.last_connection + 1)), ids
result = []
for offset in [0, a.x64_first - 1]:
    for position in range(1, 12):
        identity = offset + position
        rows = [r for r in events if r['id'] == identity]
        c = Counter(r['event'] for r in rows)
        assert c['connection'] == c['disconnected'] == 1, (identity, c)
        if position in [6, 9]:
            assert c['authentication'] == c['shell'] == c['sftp'] == c['exec'] == 0, (identity, c)
        else:
            assert c['authentication'] == 1 and all(r['success'] for r in rows if r['event'] == 'authentication'), (identity, c)
        if position in [1, 2, 3, 4, 5, 8]:
            assert c['shell'] == c['shell-exit'] == c['child-reaped'] == 1, (identity, c)
        else:
            assert c['shell'] == c['child-reaped'] == 0, (identity, c)
        if position in [1, 2, 3, 4, 8]:
            assert c['sftp'] >= 1, (identity, c)
        if position == 7:
            assert c['forward'] == 1 and all(r['allowed'] for r in rows if r['event'] == 'forward'), (identity, c)
        if position in [10, 11]:
            assert c['exec'] == 1 and all(r['allowed'] for r in rows if r['event'] == 'exec'), (identity, c)
        if position in [3, 7, 8, 10, 11]:
            assert all(r.get('method') == 'publickey' for r in rows if r['event'] == 'authentication'), (identity, rows)
        result.append(dict(id=identity, position=position, counts=dict(c)))
ui = []
for path in [a.arm64_ui, a.x64_ui]:
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    for stage, checks in [('p2', 17), ('p3', 23)]:
        final = [r['data'] for r in rows if r['kind'] == stage + '-acceptance']
        assert len(final) == 1 and final[0]['passed'] and final[0]['checks'] == checks, final
        assert sum(r['kind'] == stage + '-check' for r in rows) == checks
        if stage == 'p3':
            assert final[0]['credentials'] == 3, final
        ui.append(final[0])
print(json.dumps(dict(passed=True, ui=ui, connections=result), indent=2))
