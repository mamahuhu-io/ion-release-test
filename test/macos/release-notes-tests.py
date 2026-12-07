#!/usr/bin/env python3
"""Run the actual release-note implementation and tests without GUI dependencies."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
source = (ROOT / "macos/Sources/Features/Update/UpdateViewModel.swift").read_text()
start = source.index("    enum ReleaseNotes {")
end = source.index("\n    struct Error {", start)
implementation = "import Foundation\nstruct UpdateState {\n" + source[start:end] + "\n}\n"

with tempfile.TemporaryDirectory(prefix="ion-release-notes-", dir="/tmp") as folder:
    root = Path(folder)
    (root / "Sources/Ghostty").mkdir(parents=True)
    (root / "Tests/GhosttyTests").mkdir(parents=True)
    (root / "Package.swift").write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "IonReleaseNotesValidation", platforms: [.macOS(.v13)],
    targets: [.target(name: "Ghostty"), .testTarget(name: "GhosttyTests", dependencies: ["Ghostty"])])
''')
    (root / "Sources/Ghostty/ReleaseNotes.swift").write_text(implementation)
    (root / "Sources/Ghostty/L10n.swift").write_bytes(
        (ROOT / "macos/Sources/Helpers/L10n.swift").read_bytes())
    (root / "Tests/GhosttyTests/ReleaseNotesTests.swift").write_bytes(
        (ROOT / "macos/Tests/Update/ReleaseNotesTests.swift").read_bytes())
    env = os.environ.copy()
    env.pop("SDKROOT", None)
    subprocess.run(["swift", "test", "--package-path", str(root)], env=env, check=True)
