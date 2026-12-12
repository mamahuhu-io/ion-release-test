# Test Utilities

This directory contains maintained checks and fixtures outside the inline Zig,
Swift and C# test suites. A historical stage name in a filename does not make a
test obsolete: retained checks must exercise a current production interface or
provide required fixtures. Do not run every script indiscriminately; some start
local services, compile native hosts, or require interactive devices.

## Quick offline checks

From the repository root:

```sh
python3 test/public-source-checks.py
python3 test/public-source-checks-tests.py
python3 dist/source_inventory.py --check
python3 .github/scripts/check-product-identity.py
python3 test/product-identity-tests.py
python3 test/macos/release-signing-tests.py
python3 .github/scripts/check-ios-platform.py
python3 test/macos/ios-platform-tests.py
python3 test/macos/ios-cloud-configuration-tests.py
python3 test/macos/ios-remote-home-checks.py
```

These are source/model checks, not installer or real-device acceptance. The
release-signing suite uses mocked operations and never submits to Apple.
For a source directory without Git metadata, pass `--snapshot` to the public
source checker before generating any build output.

## Retained suites and their requirements

| Area                                 | Entry points / owner                                                                                                                      | Requirements and scope                                                                                       |
| ------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| Terminal core                        | Zig tests in `src/`; `zig build test -Dtest-filter=<name>`                                                                                | Matching Zig toolchain; use targeted filters                                                                 |
| Fuzzing                              | [libghostty fuzz tools](fuzz-libghostty/README.md)                                                                                        | Retain corpus and crash-replay samples; they are test inputs, not runtime logs                               |
| Terminal protocol / manual utilities | [escape tests](esctest/README.md), `clipboard-multipart.py`, `ucs-detect.sh`, `wasm-alloc.mjs`                                            | Test terminal/clipboard/WASM environment as appropriate                                                      |
| macOS SSH/SFTP                       | `macos/sftp-unit-tests.py`, `sftp-service-integration.py`, `ssh-session-integration.py`, `ssh-vault-cli-wait.py`                          | Swift/Xcode; dedicated local SSH fixtures for integration; optional UI host is part of the service runner    |
| Apple localization / iOS models      | `macos/apple-localization-checks.py` and the iOS model, private-key and interaction suites                                                | Swift/Xcode where required; synthetic data only                                                              |
| Apple vault / cloud / UI             | `macos/ssh-vault-acceptance.py`, `ios-cloud-sync-integration.py`, `ios-webdav-integration.py`, [native UI runbook](macos/p6-ui/README.md) | Explicitly selected signed test app, isolated data and test service/device; manual acceptance stays separate |
| Windows                              | [Windows test index](windows/README.md)                                                                                                   | Portable language checks plus production-linked native/desktop checks; see each entry                        |
| WebDAV                               | [WebDAV test index](webdav/README.md)                                                                                                     | Contract, shared runtime, actual platform adapters and isolated HTTPS fixtures                               |

Inline Swift tests remain in `macos/Tests/`; Windows production/model/desktop
checks remain in `windows/Ion.Tests/` and the application acceptance modes.
Product builds must not depend on this directory or a local archive.

## Data and device isolation

Use fresh, owned test directories and synthetic hosts/credentials. Keep reports,
logs, screenshots, temporary certificates and compiled outputs outside tracked
source. No production vault, private key, normal application profile or user file
may be used as a disposable test fixture.

`ios-cloud-sync-integration.py --device <UUID> --report <new-report-path>` runs
isolated sync checks. Real CloudKit mode additionally requires a correctly signed
`--live-cloud-app`; physical-device mode requires the device owner's explicit
consent. Do not substitute local transport results for cloud/device acceptance.
The script owns its temporary app and Development zone, not the normal app's data.

The macOS host for mobile model tests uses atomic temporary-file writes; iOS
Data Protection remains enabled in the iOS compile branch and requires separate
device acceptance. SSH repository fixtures explicitly select isolated OpenSSH
configuration rather than relying on the developer's real home directory.

See the [release checklist](../docs/release-checklist.md) for final platform,
installation, upgrade, language and security acceptance requirements.

For language rules and a complete-history secret scan, see the
[public source audit](../docs/public-source-audit.md). Keep audit reports private.
