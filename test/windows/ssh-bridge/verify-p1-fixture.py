#!/usr/bin/env python3
"""Check each formal P1 run's seven connections against independent server logs."""
import argparse
from collections import Counter
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('log', type=Path)
parser.add_argument('--first', type=int, required=True)
parser.add_argument('--runs', type=int, default=2)
parser.add_argument('--interleaved', action='store_true', help='Runs executed concurrently; validate their combined connections')
args = parser.parse_args()
events = [json.loads(line) for line in args.log.read_text().splitlines()]
summary = []
factor = args.runs if args.interleaved else 1
for run in range(1 if args.interleaved else args.runs):
    ids = range(args.first + 7 * factor * run, args.first + 7 * factor * (run + 1))
    group = []
    for identity in ids:
        rows = [row for row in events if row['id'] == identity]
        count = Counter(row['event'] for row in rows)
        for event in ['connection', 'authentication', 'shell', 'shell-exit', 'disconnected']:
            assert count[event] == 1, (identity, event, count)
        assert all(row['success'] for row in rows if row['event'] == 'authentication')
        code = next(row['code'] for row in rows if row['event'] == 'shell-exit')
        if count['sftp']:
            assert count['sftp'] == 4 and count['ctrl-c-byte'] == 1 and code == 7, rows
            assert any(row['event'] == 'resize' and row['cols'] == 120 and row['rows'] == 36 for row in rows), rows
        group.append(dict(connection=identity, successful_authentications=1,
                          sftp_channels=count['sftp'], exit_code=code, disconnected=True))
    assert sorted(row['exit_code'] for row in group if row['exit_code'] >= 0) == sorted([0, 0, 7] * factor), group
    assert sum(row['exit_code'] < 0 for row in group) == 4 * factor, group
    assert sum(row['sftp_channels'] for row in group) == 4 * factor, group
    summary.append(group)
print(json.dumps(dict(passed=True, runs=summary), indent=2))
