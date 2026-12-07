#!/usr/bin/env python3
"""Run the captured ETag vectors against the shared Zig validator."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "ion-core/tests/webdav/etag-v1.json"

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, help="Optional local JSON evidence path")
    args = parser.parse_args()
    fixture = json.loads(FIXTURE.read_text())
    assert fixture["version"] == 1
    assert len({case["id"] for case in fixture["cases"]}) == len(fixture["cases"])
    with tempfile.TemporaryDirectory(prefix="ion-webdav-etag-") as temporary:
        directory = Path(temporary)
        subprocess.run([
            "zig", "test", str(ROOT / "ion-core/webdav_value_tests.zig"),
            "--cache-dir", str(directory / "zig-cache"),
        ], check=True, cwd=ROOT)
    files = [FIXTURE, ROOT / "ion-core/src/webdav/etag.zig",
             ROOT / "ion-core/webdav_value_tests.zig", Path(__file__).resolve()]
    report = {
        "scope": "ETag syntax and byte preservation only; no server capability proof",
        "cases": len(fixture["cases"]),
        "zig": "passed",
        "windows_runtime": "not-run", "network_or_device_acceptance": "not-run",
        "zig_version": subprocess.check_output(["zig", "version"], text=True).strip(),
        "sha256": {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in files},
    }
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({k: v for k, v in report.items() if not k.endswith("sha256")}, indent=2))


if __name__ == "__main__":
    main()
