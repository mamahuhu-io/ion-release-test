#!/usr/bin/env python3
"""Point an isolated Apple UI test run at its fixture application."""
import argparse
from pathlib import Path
import plistlib

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("run", type=Path)
parser.add_argument("--app", help="Replacement app path relative to the xctestrun file")
parser.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
args = parser.parse_args()
document = plistlib.loads(args.run.read_bytes())
if "TestConfigurations" in document:
    targets = [target for config in document["TestConfigurations"] for target in config["TestTargets"]]
else:
    targets = [target for target in document.values() if target.get("IsUITestBundle")]
for target in targets:
    if not target.get("IsUITestBundle"):
        continue
    if args.app:
        old = target["UITargetAppPath"]
        new = "__TESTROOT__/" + args.app
        target["UITargetAppPath"] = new
        target["DependentProductPaths"] = [new if path == old else path for path in target["DependentProductPaths"]]
    for setting in args.set:
        key, value = setting.split("=", 1)
        if key not in {"ION_WEBDAV_FIXTURE", "ION_DAV_TEST_CA", "ION_P6_TEST_PASSWORD",
                       "ION_P6_TEST_REMOTE_HOST", "ION_P6_RECORD_DONE"}:
            parser.error(f"Unexpected fixture variable: {key}")
        for field in ("EnvironmentVariables", "TestingEnvironmentVariables"):
            target.setdefault(field, {})[key] = value
args.run.write_bytes(plistlib.dumps(document))
