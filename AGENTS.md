# Agent Development Guide

A file for [guiding coding agents](https://agents.md/).

## Commands

- **Build:** `zig build`
  - If you're on macOS and don't need to build the macOS app, use
    `-Demit-macos-app=false` to skip building the app bundle and speed up
    compilation.
- **Test (Zig):** `zig build test`
  - Prefer to run targeted tests with `-Dtest-filter` because the full
    test suite is slow to run.
- **Test filter (Zig)**: `zig build test -Dtest-filter=<test name>`
- **Formatting (Zig)**: `zig fmt .`
- **Formatting (Swift)**: `swiftlint lint --strict --fix`
- **Formatting (other)**: `prettier -w .`

## libghostty-vt

- Build: `zig build -Demit-lib-vt`
- Build WASM: `zig build -Demit-lib-vt -Dtarget=wasm32-freestanding -Doptimize=ReleaseSmall`
- Test: `zig build test-lib-vt -Dtest-filter=<filter>`
  - Prefer this when the change is in a libghostty-vt file
- Test on FreeBSD (in a QEMU VM): see `.github/scripts/freebsd-vm/vm.sh help`
- All C enums in `include/ghostty/vt/` must have a `_MAX_VALUE = GHOSTTY_ENUM_MAX_VALUE`
  sentinel as the last entry to force int enum sizing (pre-C23 portability).

## Directory Structure

- Cross-platform layout and prototype integration: [docs/cross-platform-directory-layout.md](docs/cross-platform-directory-layout.md). Create planned directories with their first real module, not as empty scaffolding. Production code must not depend on probe projects under `test/`.

- Shared Zig core: `src/`
- macOS app: `macos/`
- GTK (Linux and FreeBSD) app: `src/apprt/gtk`

## Language and Documentation

- Use English for documentation, explanatory comments, API descriptions, test
  names and maintainer-facing diagnostics.
- Preserve translations, multilingual/Unicode test data and original third-party
  notices. Do not translate user-provided content.
- Keep progress reports, local environment details and candidate evidence in
  ignored private archives. Public docs describe current behavior or repeatable
  procedures. See [documentation policy](docs/documentation-policy.md).

## Issue and PR Guidelines

Do not create issues or pull requests as part of routine development. Keep work
local unless the user explicitly authorizes publication. Describe changes and
verification results professionally.
