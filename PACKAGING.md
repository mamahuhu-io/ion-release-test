# Packaging Ion for distribution

Use the source and build instructions for the Ion revision being packaged.
Ion is based on Ghostty, but upstream Ghostty release archives, signatures,
update feeds and signing keys do not authenticate or distribute Ion releases.

## Source archives

`zig build dist` produces `zig-out/dist/ion-<version>.tar.gz` with an
`ion-<version>/` top-level directory. It archives `HEAD`, so commit the intended
release contents before generating a distributable source archive. The build
also includes generated resources required by the source distribution.

Public Ion source download URLs and archive-signing keys have not been
configured here. Record the source commit and checksums in each Ion release;
see [release supply chain](docs/release-supply-chain.md). Do not substitute an
upstream release URL or key.

## Toolchain

Use the Zig version declared by `minimum_zig_version` in `build.zig.zon`
(minimum 0.17.0; macOS release tooling is validated with 0.17.1). Other platform dependencies are described in
[HACKING.md](HACKING.md) and `nix/devShell.nix`.

## Linux packages

The following example stages a system package under `/tmp/ion`:

```sh
ZIG_GLOBAL_CACHE_DIR=/tmp/ion-offline-cache ./nix/build-support/fetch-zig-cache.sh
DESTDIR=/tmp/ion zig build \
  --prefix /usr \
  --system /tmp/ion-offline-cache/p \
  -Doptimize=ReleaseFast \
  -Dcpu=baseline
```

The executable is `/tmp/ion/usr/bin/ion`. Validate the GTK app and desktop
integration on Linux before distributing a package. Nix package names and flake outputs use `ion`, `ion-debug`,
`ion-releasesafe` and `ion-releasefast`. Nix, Flatpak and Snap definitions are
not validated Ion release channels. Upstream publication workflows have been removed; no Ion publication jobs are configured for these channels.

Important build options (`zig build --help` lists all options):

- `--prefix`: installation prefix; combine with `DESTDIR` for package staging.
- `--system`: offline dependency cache; dependencies link dynamically by default.
- `-Doptimize=ReleaseFast`: optimized distribution build. Other modes include
  `Debug`, `ReleaseSafe` and `ReleaseSmall`.
- `-Dcpu=baseline`: avoid instructions unavailable on older target CPUs.
- `-Dtarget=<arch-os-abi>`: select the target architecture and operating system.

## macOS releases

Use [the macOS release script](docs/macos-release-script.md) and
[signing setup](docs/signing-setup.md). The distributed app is `Ion.app`.
A core build does not establish signing, notarization or release acceptance.

## Attribution and retained identifiers

Distribute [LICENSE](LICENSE), the applicable third-party notices, fonts and
other dependency licenses. See [open source notices](docs/open-source-notices.md).
Preserve Ghostty's original copyright and source attribution.

`libghostty`, `GhosttyKit`, `ghostty_*`, `xterm-ghostty`, configuration enum
values and internal resource paths retain their upstream-compatible names.
The internal `share/ghostty` resource directory and editor syntax identifiers
are intentional; executable names, application branding and installed man page
names use Ion. See [retained identifiers](docs/upstream-identifiers.md).
