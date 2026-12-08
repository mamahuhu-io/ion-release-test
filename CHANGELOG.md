# Changelog

## 1.4.3

This release includes the latest Windows installer/update work, signed Android
release packaging and macOS DMG signing diagnostics. It is also an acceptance
candidate for updating the official GitHub 1.4.0 release directly to 1.4.3.

- Include Windows per-user installers, update progress and cached downloads.
- Include the signed Android APK release workflow and package verification.
- Retain macOS DMG signing diagnostics and retry bounded signing attempts.
- Set the default core, macOS, Android and Nix package versions to 1.4.3.
- Keep the existing repository update feeds and signing keys so the installed
  1.4.0 release can discover the newer stable release without intermediate installs.

Manual acceptance: install the official 1.4.0 release, check for updates, install
1.4.3 and restart. Verify the displayed version, existing settings and vault access,
then check for updates again. These are expected results to verify, not a claim
that an interactive installation has already been tested.

## 1.4.1

This release is an online-update acceptance candidate for upgrading the signed
GitHub 1.4.0 release to 1.4.1. It changes application version metadata and release
notes, without changing the vault format or adding new application features.

- Publish a newer macOS Sparkle build and signed Windows update manifests through
  the same GitHub repository and signing keys used by 1.4.0.
- Update the default core, macOS app and Nix package versions to 1.4.1.
- For manual acceptance, install the official 1.4.0 release, check for updates,
  install 1.4.1, restart and verify the displayed version and existing settings.
  Completing this manual upgrade remains a separate acceptance step.

## 1.4.0

The first signed test release includes notarized macOS Universal ZIP/DMG files,
Windows x64/ARM64 archives, signed update metadata and SHA-256 checksums.

### Source preparation

- English development, contribution, security and release-process documentation.
- Source dependency inventory and third-party attribution entry points.
- New Windows settings follow the system UI language with English fallback;
  existing explicit language choices and legacy implicit Chinese settings are retained.

### Before release

Record the selected version, date, commit, build, supported platforms, download
checksums, known limitations and actual candidate acceptance here or in the
corresponding published release notes. Follow the [release checklist](docs/release-checklist.md).
