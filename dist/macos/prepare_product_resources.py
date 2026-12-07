#!/usr/bin/env python3
"""Remove only obsolete generated product manuals before a fresh app build.

Never edit an existing signed app. API, protocol, license and other resource
files are intentionally outside this cleanup's scope.
"""
import argparse
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from product_identity import obsolete_manuals


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, required=True)
    args = parser.parse_args()
    prefix = args.prefix.resolve()
    if prefix.suffix == ".app" or "Contents" in prefix.parts or prefix == Path("/"):
        parser.error("expected a generated Zig install prefix, not an app bundle or filesystem root")
    resources = prefix / "share"
    if resources.is_symlink() or not resources.resolve().is_relative_to(prefix):
        raise ValueError(f"refusing external generated resource directory: {resources}")
    removed = 0
    for path in obsolete_manuals(resources):
        # Reject symlink escapes instead of following or deleting external data.
        if not path.resolve().is_relative_to(resources.resolve()) or not path.is_file():
            raise ValueError(f"refusing unexpected resource path: {path}")
        path.unlink()
        print(f"Removed obsolete generated manual: {path}")
        removed += 1
    print(f"Generated resource preparation complete: {removed} obsolete manuals removed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
