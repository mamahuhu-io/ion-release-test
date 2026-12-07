#!/usr/bin/env python3
"""Check Apple SSH source membership and terminal host boundaries."""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]


def platform_errors(root):
    project = (root / "macos/Ghostty.xcodeproj/project.pbxproj").read_text()
    exceptions = {}
    for members, target in re.findall(
            r'membershipExceptions = \((.*?)\);\s+target = [A-F0-9]+ /\* (.*?) \*/;',
            project, re.S):
        exceptions[target] = set(re.findall(r'"([^"]+)"|([^\s,]+)', members))
        exceptions[target] = {quoted or plain for quoted, plain in exceptions[target]}
    if not {"Ghostty", "Ghostty-iOS"} <= exceptions.keys():
        return ["missing macOS or iOS source membership exceptions"]
    sources = root / "macos/Sources"
    errors = []
    shared = {"SSHSharedModels.swift", "SSHVault.swift", "SSHVaultSync.swift",
              "SSHVaultCloudKit.swift", "SSHVaultLocalAuthentication.swift",
              "WebDAV/SharedDAVClient.swift", "WebDAV/SharedDAVHTTPS.swift"}
    for path in (sources / "Features/SSH").rglob("*.swift"):
        name = path.relative_to(sources).as_posix()
        if path.relative_to(sources / "Features/SSH").as_posix() in shared:
            if name in exceptions["Ghostty-iOS"]:
                errors.append(f"{name}: shared SSH core must be compiled on iOS")
        elif name not in exceptions["Ghostty-iOS"]:
            errors.append(f"{name}: macOS SSH source must be excluded from iOS")
        if name in exceptions["Ghostty"]:
            errors.append(f"{name}: macOS SSH source must remain in macOS")
    for name in ("App/iOS/iOSApp.swift", "App/iOS/Ghostty.App+iOS.swift",
                 "Ghostty/Surface View/SurfaceView_UIKit.swift"):
        if not (sources / name).is_file() or name in exceptions["Ghostty-iOS"]:
            errors.append(f"{name}: iOS host source must be compiled on iOS")
    if "Ghostty/Ghostty.App.swift" not in exceptions["Ghostty-iOS"]:
        errors.append("Ghostty/Ghostty.App.swift: AppKit host must be excluded from iOS")
    return errors


if __name__ == "__main__":
    errors = platform_errors(ROOT)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(1)
    print("Ion iOS source platform isolation: OK")
