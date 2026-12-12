# Windows Tests

Current terminal, native bridge, ConPTY, SSH/SFTP and settings checks are owned by
`windows/Ion.Tests`, `windows/Ion.App` acceptance modes, and the Zig Windows test
targets. Follow [the Windows development guide](../../windows/README.md) for
supported builds. Superseded W0/W1 standalone renderer/core/session projects are
not part of the public test suite or production build graph.

## Retained supporting checks

| Path                                        | Purpose                                                                                                  | Environment                                                                                    |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| [Native ABI clients](native-abi/README.md)  | Direct current surface/ConPTY C ABI assertions and independent console oracle                            | .NET 10 and Windows; legacy Zig only for the oracle                                            |
| `settings-language/`                        | Runs production settings code for new defaults, legacy preferences and autosave/reload preservation      | .NET 10; portable, no WinUI or native DLLs                                                     |
| [save-picker](save-picker/README.md)        | Links the production picker and checks ABI layout, rejection, cancellation and destination preservation  | Windows desktop and .NET 10; use owned disposable files                                        |
| [SSH bridge fixtures](ssh-bridge/README.md) | Loopback SSH/SFTP server, independent production acceptance verifiers and shell-hook compatibility tests | Python fixture dependencies; Windows for real helper/UI runs                                   |
| `w3/`                                       | Pinned native SSH dependency smoke and Swift/Windows model/vault interoperability                        | Matching native outputs; see `windows/third-party/README.md`; local fixture only               |
| `w4/`                                       | SFTP server fixture used by current transfer checks                                                      | Dedicated loopback Python service                                                              |
| `w5/`                                       | WebDAV fixture and encrypted-vault interoperability samples                                              | Dedicated local HTTPS service; public synthetic payload                                        |
| `p6-ui/`                                    | Preparation and automation for production vault-sync UI acceptance                                       | Interactive Windows session and disposable fixture; [shared runbook](../macos/p6-ui/README.md) |
| `test_dll_init.c`                           | Upstream DLL CRT initialization regression                                                               | Windows and the matching libghostty DLL                                                        |

From the repository root, with a .NET 10 SDK, run:

```sh
python3 windows/tools/localization_inventory.py --check-catalogs
python3 test/windows/localization-inventory-tests.py
dotnet run --project windows/tools/LocalizationSource/LocalizationSource.csproj -- --self-test
dotnet run --project test/windows/settings-language/SettingsLanguage.csproj
```

Set `ION_DOTNET` for the source audit if `dotnet` is not on PATH. The SDK's C#
parser extracts literal messages, interpolation templates (including format and
alignment), and constant resource selectors. The audit compares source usage
with every resource catalog, so the same missing key in all languages fails.
Unresolved selectors require review rather than silently bypassing the check.

The portable runtime check loads all ten embedded catalogs, verifies format
syntax and argument preservation, exercises update/trust/count messages, and
checks saved-language continuity in fresh temporary directories. It does not
launch WinUI or access a normal user profile. Native Windows layout and long
translated strings remain separate acceptance checks.

## Upstream DLL initialization check

Build the matching core, compile `test_dll_init.c` for Windows, and run it next to
the resulting `ghostty-internal.dll`. It calls `ghostty_info` and `ghostty_init`
to check CRT initialization; it is not an Ion GUI launch or installer check.

```sh
zig build -Dapp-runtime=none -Demit-exe=false
zig cc test/windows/test_dll_init.c -o /path/to/test_dll_init.exe -target native-native-msvc
```

Run compiled Windows programs on Windows. Record native ARM64, emulated x64 and
physical x64 results separately. Generated `bin/`, `obj/`, `artifacts/` and result
files remain local; do not copy real settings, credentials or private keys into
these tests.
