# Developing Ion

Ion is built on Ghostty. Read [CONTRIBUTING.md](CONTRIBUTING.md),
[product boundaries](docs/product-boundaries.md), and [AGENTS.md](AGENTS.md)
before making changes. Clone the Ion repository from the hosting service where
you obtained this source; do not clone Ghostty when developing Ion features.

## Toolchain and builds

The terminal core requires at least the Zig version declared in `build.zig.zon` (currently 0.17.0).

Use an installed Zig 0.17.x compiler for the terminal core (macOS releases have
been validated with 0.17.1). Native macOS commands also require Nushell (`nu`),
Xcode command-line tools, SDKs, the Metal Toolchain and resolved Swift packages.
The website is independent: see its Node.js/pnpm pins in
[website/README.md](website/README.md). Windows has both modern and legacy Zig
inputs plus a pinned .NET SDK; see [windows/README.md](windows/README.md).
The iOS core wrapper enforces an exact compiler baseline; see
[dist/ios/README.md](dist/ios/README.md).

```sh
zig build -Demit-macos-app=false
zig build test -Dtest-filter=<test-name>
```

On macOS, install and select Xcode with the macOS and iOS SDKs and Metal
Toolchain. Build the shared library first, then use the native build wrapper:

```sh
zig build -Demit-macos-app=false
macos/build.nu --configuration Debug --action build
macos/build.nu --action test
```

The app is written to `macos/build/<configuration>/Ion.app`. The Xcode project,
scheme and Swift module retain the internal name `Ghostty`; this does not change
the product name. See [macOS agent instructions](macos/AGENTS.md) and
[release build instructions](docs/macos-release-script.md).

On Linux, use `zig build` to build the GTK app. Its native GTK, libadwaita and
Blueprint dependencies are described in `nix/devShell.nix`. Linux UI validation
must run on Linux; a macOS core build does not verify the GTK app.

## Logs

Use `ION_LOG=stderr` to enable stderr logs, or `ION_LOG=stderr,macos` to also use
macOS unified logging. For macOS logs:

```sh
log stream --level debug --predicate 'subsystem=="io.mamahuhu.ion"'
```

On Linux, when launched through the installed systemd user service:

```sh
journalctl --user --unit app-io.mamahuhu.ion.service
```

## Formatting and checks

Use `zig fmt` on changed Zig files, `swiftlint lint --strict` for Swift, and
Prettier for supported documentation and resources. Prefer targeted Zig tests
with `-Dtest-filter`; include the relevant native tests when changing app behavior.
The Ion repository check runs on a standard GitHub runner without upstream
credentials. It is a repository check, not a substitute for native builds or
release candidate acceptance on the affected platforms.

For input changes, verify IME composition, keyboard layouts, modifiers, key
bindings, clipboard behavior and terminal encoding on the affected platform.
For renderer or font changes, check output and performance on the affected
backend. Preserve the upstream regression tests alongside any new coverage.

## Localization and upstream work

See [localization for contributors](po/README_CONTRIBUTORS.md) and
[localization for translators](po/README_TRANSLATORS.md). See
[upstream synchronization](docs/upstream-sync.md) for the separate process of
bringing Ghostty changes into Ion.

## Public source checks

```sh
python3 dist/source_inventory.py --check
python3 test/public-source-checks.py
python3 .github/scripts/check-product-identity.py
python3 test/product-identity-tests.py
python3 test/macos/release-signing-tests.py
cd test/windows/settings-language
dotnet run --project SettingsLanguage.csproj
```

The portable language checks use fresh temporary data and do not launch WinUI
or access an installed user's settings. They do not replace native Windows
selector/reopen acceptance. Full release gates are in the
[release checklist](docs/release-checklist.md).

For a manually prepared source tree without `.git`, use
`python3 test/public-source-checks.py --snapshot` in a clean directory before
building. See [test utilities](test/README.md) for retained automated, native and
manual checks, and [documentation](docs/README.md) for public guides and contracts.

For language rules and a complete-history secret scan, see the
[public source audit](docs/public-source-audit.md). Keep audit reports private.
