#!/usr/bin/env python3
"""Fresh-process end-to-end measurement; same 11 inputs for both engines.

OS file caches are not purged. This measures JSON, process startup, configuration,
parsing and output, not isolated tokenizer throughput or Ion UI/cache behavior.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import resource
import statistics
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('executable', type=Path)
parser.add_argument('--engine', choices=['swift', 'tree-sitter'], required=True)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).parent
common = json.loads((root / 'comparison-cases.json').read_text())
cases = common.copy()
if args.engine == 'swift':
    for language, case in json.loads((root / 'cases.json').read_text()).items():
        cases.setdefault(language, case)
report = dict(architecture=platform.machine(), engine=args.engine, binary_bytes=args.executable.stat().st_size,
              binary_sha256=hashlib.sha256(args.executable.read_bytes()).hexdigest(),
              measurement=__doc__, samples=[])
for language, case in cases.items():
    sample = case['text']
    text = sample * 500
    if language == 'json':
        text = '[' + ','.join([sample.strip()] * 500) + ']'
    elif language == 'go':
        text = 'package main\n' + sample.replace('package main\n', '') * 500
    selected = 'bash' if args.engine == 'tree-sitter' and language == 'shell' else language
    request = dict(protocol=1, id='measure-1', operation='highlight', language=selected,
                   filename=case['filename'], text=text, budget_ms=500)
    times = []
    for _ in range(5):
        start = time.perf_counter()
        result = subprocess.run([str(args.executable.resolve()), '--ion-highlighter-request'],
                                input=json.dumps(request).encode(), capture_output=True, check=True, timeout=3)
        times.append((time.perf_counter() - start) * 1000)
        response = json.loads(result.stdout)
        assert not result.stderr and response['id'] == request['id']
        assert response['status'] == 'ok' and response['language'] == selected, (language,response['status'])
        raw, previous = text.encode(), 0
        for span in response['spans']:
            assert previous <= span['start'] < span['end'] <= len(raw)
            raw[:span['start']].decode(); raw[span['start']:span['end']].decode()
            previous = span['end']
    report['samples'].append(dict(language=language, shared_input=language in common,
                                   text_bytes=len(text.encode()), spans=len(response['spans']), runs=5,
                                   min_ms=round(min(times),3), median_ms=round(statistics.median(times),3),
                                   max_ms=round(max(times),3)))
report['peak_child_rss_bytes'] = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss * (1 if platform.system() == 'Darwin' else 1024)
report['memory_note'] = 'Peak across helper child processes in this run; not Ion memory'
args.output.write_text(json.dumps(report, indent=2)+'\n')
print(args.engine, 'measured', len(report['samples']), 'languages; report:', args.output)
