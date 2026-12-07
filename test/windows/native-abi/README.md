# Native Windows ABI Regression Clients

These small clients call the current `include/ion/windows_core.h` exports
directly. They contain assertions, not a copy of the renderer, terminal core or
application. They preserve the useful surface/session regression logic from the
retired standalone projects; historical build wrappers and environment reports
are not required.

## Surface ABI

Build/publish `surface/SurfaceAbiChecks.csproj` with .NET 10 for the intended
Windows RID, then run on Windows:

```bat
SurfaceAbiChecks.exe C:\qa\arm64\ion-windows-core.dll C:\qa\x64\ion-windows-core.dll
```

The first DLL must match the test process architecture; the second must be the
opposite architecture. Keep DLLs separate from the managed program directory.
Checks cover missing/opposite-architecture DLL diagnostics, ABI version/pointer
width, surface lifecycle, split UTF-8 input, resize and bounded snapshots.

## Session / ConPTY ABI

Build/publish `session/SessionAbiChecks.csproj` for the matching Windows RID.
The independent console child `session/child.zig` uses the legacy Zig 0.15.2
standard-library APIs, so build this test oracle with the same legacy compiler
already required by Windows renderer/native dependencies. The production core
still uses Zig 0.17.x; do not rebuild it with the oracle's compiler.

From the repository root, for an ARM64 oracle (use `x86_64-windows-gnu` for x64):

```sh
"$ION_LEGACY_ZIG" build-exe test/windows/native-abi/session/child.zig   -target aarch64-windows-gnu -OReleaseSafe -femit-bin=/path/to/ion-session-child.exe
```

Place the current matching `ion-session-launcher.exe` next to the managed test
program. Run on Windows with explicit owned test binaries:

```bat
SessionAbiChecks.exe C:\qa\arm64\ion-windows-core.dll C:\qa\arm64\ion-session-child.exe
```

Checks cover Unicode/empty/quoted arguments, cwd/environment, exit codes 37/259,
non-blocking poll, cmd/PowerShell input and Ctrl+C, size reporting, sustained
output, startup failure, concurrent close and descendant cleanup. An optional
third argument `soak` runs 100 lifecycle cycles followed by a 30-minute two-session
resource check. Do not run soak implicitly in a quick source check.

Managed compilation on macOS/Linux only checks the C# project/source. It cannot
establish Windows loader, ConPTY or oracle acceptance. Run native ARM64,
emulated x64 and physical x64 separately. Keep outputs, temporary directories
and logs local; these clients do not use SSH accounts, vaults or user files.
