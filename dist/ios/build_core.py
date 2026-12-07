#!/usr/bin/env python3
"""Build Ion's Apple core with an isolated Zig 0.17.0 iOS compatibility fix."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
ZIG_VERSION = "0.17.0"
THREADED = Path("std/Io/Threaded.zig")
THREADED_SHA256 = "1a770001e309f24c8c58a9fdb3c095994c454cbfa9dba9d4f1dede2f134eeac7"
PROCESS = Path("std/process.zig")
PROCESS_SHA256 = "26f84fb6f6e0792335ea9e6204893eef57aaa1a6bd2d9e5b26688c4eae603b1e"
CAN_REPLACE = b"pub const can_replace = switch (native_os) {\n    .windows, .haiku, .wasi => false,"
IOS_NO_REPLACE = b"pub const can_replace = switch (native_os) {\n    .windows, .haiku, .wasi, .ios => false,"
NULL_FILE = b"pub const NullFile = switch (native_os) {"
UNSUPPORTED = b"    .wasi, .ios, .tvos, .visionos, .watchos => struct {"
IOS_COMPATIBLE = b"    .wasi, .tvos, .visionos, .watchos => struct {"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig", help="Executable from the Zig 0.17.0 distribution")
    parser.add_argument("--debug", action="store_true")
    parser.add_argument("--no-i18n", action="store_true")
    parser.add_argument("--no-docs", action="store_true")
    args = parser.parse_args()

    binary = shutil.which(args.zig)
    if not binary:
        parser.error(f"Zig executable not found: {args.zig}")
    zig = Path(binary).resolve()
    env = dict(os.environ)
    env.pop("ZIG_LIB_DIR", None)
    version = subprocess.check_output([zig, "version"], env=env, text=True).strip()
    if version != ZIG_VERSION:
        parser.error(f"expected Zig {ZIG_VERSION}, found {version}")

    lib = zig.parent / "lib"
    try:
        original = (lib / THREADED).read_bytes()
        process = (lib / PROCESS).read_bytes()
    except OSError as error:
        parser.error(f"use the unpacked Zig distribution with its adjacent lib directory: {error}")
    if hashlib.sha256(original).hexdigest() != THREADED_SHA256:
        parser.error(f"unexpected Zig standard library file: {lib / THREADED}")

    if hashlib.sha256(process).hexdigest() != PROCESS_SHA256:
        parser.error(f"unexpected Zig standard library file: {lib / PROCESS}")

    # The Darwin implementation of getDevNullFd reads this field when compiling
    # for iOS. Give iOS the existing POSIX storage and cleanup implementation.
    before, null_file = original.split(NULL_FILE, 1)
    patched = before + NULL_FILE + null_file.replace(UNSUPPORTED, IOS_COMPATIBLE, 1)

    optimize = "Debug" if args.debug else "ReleaseFast"
    command = [zig, "build", "-Demit-macos-app=false", "-Demit-xcframework=true",
               "-Dxcframework-target=apple", f"-Doptimize={optimize}"]
    if args.no_i18n:
        command.append("-Di18n=false")
    if args.no_docs:
        command.append("-Demit-docs=false")

    with tempfile.TemporaryDirectory(prefix="ion-ios-zig-") as directory:
        isolated_lib = Path(directory) / "lib"
        shutil.copytree(lib, isolated_lib)
        (isolated_lib / THREADED).write_bytes(patched)
        # iOS already disables child spawning. Disable process replacement too
        # so the I/O vtable cannot pull in Darwin's posix_spawn implementation.
        (isolated_lib / PROCESS).write_bytes(process.replace(CAN_REPLACE, IOS_NO_REPLACE, 1))
        env["ZIG_LIB_DIR"] = str(isolated_lib)
        subprocess.run(command, cwd=ROOT, env=env, check=True)


if __name__ == "__main__":
    main()
