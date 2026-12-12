# Ion

Ion is a local-first engineering terminal for developers and teams. It is
built on top of the Ghostty terminal core and keeps Ghostty's fast, native,
standards-oriented terminal behavior while adding Ion-specific product
features around configuration, workspaces, release infrastructure, privacy,
diagnostics, and future AI-assisted engineering workflows.

## Availability

This checkout contains source and release tooling; it does not announce a stable
public binary release. See [release status](docs/release-status.md) for the
distinction between source milestones and verified distribution channels. Desktop and mobile feature sets differ;
see [platform support](docs/platform-support.md) for source status, minimum targets
and acceptance requirements.

| Platform                         | Status                                      | Build / packaging guide                             |
| -------------------------------- | ------------------------------------------- | --------------------------------------------------- |
| macOS 13+, Apple Silicon / Intel | Native app; candidate acceptance required   | [macOS release guide](docs/macos-release-script.md) |
| Windows 11, ARM64 / x64          | Preview                                     | [Windows guide](windows/README.md)                  |
| iOS / iPadOS 17+                 | Preview remote SSH client                   | [iOS archive guide](dist/ios/README.md)             |
| Linux / FreeBSD                  | GTK source; no validated Ion binary channel | [Development guide](HACKING.md)                     |
| Android 9+, ARM64 / x86_64       | Preview remote SSH client                   | [Android guide](android/README.md)                  |

Verified public downloads will be linked from [the Ion website](https://ion.mamahuhu.io).
See [documentation](docs/README.md), [changes](CHANGELOG.md),
[privacy](docs/privacy-policy.md), and the
[release checklist](docs/release-checklist.md). Product screenshots must come
from the real app using synthetic data; [capture guidance](website/SCREENSHOTS.md)
is available for preparing them.

## Features

Ion builds on the Ghostty terminal core and adds:

- Independent Ion product identity and configuration/data paths.
- Graphical settings backed by the shared Zig configuration model.
- macOS SSH Host Manager with per-terminal OpenSSH connection sharing.
- SFTP browsing, multi-file transfer queues, recursive folder transfer,
  resumable transfers, bounded text preview, and one-way directory
  synchronization.
- GitHub Releases online updates: Sparkle on macOS and signed ZIP updates on
  Windows. See [release setup and platform requirements](docs/github-release-updates.md).

For feature documentation, start with:

- [SSH Connection Sharing](docs/ssh-connection-sharing.md)
- [SSH Vault User Guide](docs/ssh-vault-user-guide.md)
- [SFTP Browser](docs/sftp-browser.md) and
  [SFTP File Services](docs/sftp-file-services.md)
- [SFTP Transfer Queue](docs/sftp-transfer-queue.md)
- [SFTP Conflict Resolution](docs/sftp-conflict-resolution.md)
- [Window Appearance Following](docs/window-appearance-following.md)

## Build

Use the toolchain for your target in [HACKING.md](HACKING.md). The terminal
core requires Zig 0.17.0+; macOS release tooling is validated with 0.17.1.

```sh
zig build
```

On macOS, if you do not need the app bundle, use:

```sh
zig build -Demit-macos-app=false
```

For native macOS app builds and local development, see [HACKING.md](HACKING.md).

## Test

Prefer targeted tests because the full suite is slow:

```sh
zig build test -Dtest-filter=<test name>
```

Run the full Zig test suite with:

```sh
zig build test
```

## Format

```sh
zig fmt .
swiftlint lint --strict --fix
prettier -w .
```

## Project Layout

- Shared Zig core: `src/`
- macOS and iOS app: `macos/`
- Windows app: `windows/`
- Android app: `android/`
- GTK app for Linux and FreeBSD: `src/apprt/gtk`
- Product, architecture, and user documentation: `docs/`
- Public website and guides: `website/`

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for Ion reports and contributions.
Ion-specific reports belong to this project. Report security issues privately
as described in [SECURITY.md](SECURITY.md), and follow
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) in all project spaces.

## Upstream

Ion is based on Ghostty and intentionally keeps the upstream terminal core
close to Ghostty to reduce synchronization risk. VT parsing, terminal state,
rendering, font handling, PTY behavior, shell integration basics, and
`libghostty` compatibility normally follow upstream.

Ion-specific work should live in the product layer, primarily around product
identity, data paths, release infrastructure, settings, workspaces,
diagnostics, privacy, remote environments, and AI-related workflow features.

See [Ion Product Boundaries](docs/product-boundaries.md) and
[Ghostty Upstream Synchronization](docs/upstream-sync.md).

## License

Ion preserves Ghostty's original MIT License and copyright notices. See
[LICENSE](LICENSE) for the full license text. Open source notices are tracked
in [Ion Open Source Notices](docs/open-source-notices.md).
