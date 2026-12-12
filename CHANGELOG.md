# Changelog

This file records Ion source changes. Version headings and source dates do not
establish public availability, signed artifact acceptance or successful upgrades.
Use verified platform links on the Ion website and the corresponding published
release notes for distribution dates, checksums and supported artifacts. See
[release status](docs/release-status.md) and the [release checklist](docs/release-checklist.md).

## 1.4.5 — Source candidate (2026-12-12)

- Set cross-platform source version metadata to 1.4.5.
- Retain pinned macOS build tools and retrying dependency downloads for repeatable releases.
- Retain the Windows updater, installer and signed Android APK release flow.

## 1.4.4 — Source candidate (2026-12-12)

- Require confirmation for unsafe iOS pastes and cancel pending approval when the app becomes inactive.
- Preserve Windows local panes in mixed SSH workspaces and protect unfinished vault operations when closing the last tab.
- Pause synchronization when restoring Apple or Android vault backups, preparing the complete restored state before replacement.
- Keep automatic mobile synchronization paused after failures that require user action until a manual retry succeeds.
- Align Android keyboard modifier handling and clear cancelled macOS preview-highlighting status in every language.


- Set cross-platform source version metadata to 1.4.4.
- Improve Windows UI translations and localized update messages.
- Standardize English documentation and contribution guidance.
- Replace local implementation reports with repeatable public validation guides.
- Clarify platform-specific configuration, localization, sync and privacy behavior.
- Add public-source language checks and reviewed history secret scanning.

## 1.4.3 — Source candidate (2026-12-08)

- Set default core, macOS, Android and Nix package versions to 1.4.3.
- Include Windows per-user installers, update progress and cached downloads.
- Include production-signed Android APK build and verification workflows.
- Retain macOS DMG signing diagnostics and bounded signing retries.
- Preserve existing update feed and key configuration for direct upgrades from
  compatible earlier builds; installed-client acceptance is a separate gate.

## 1.4.2 — Source candidate (2026-12-08)

- Set cross-platform source version metadata to 1.4.2.
- Include the Windows installer backup-timestamp correction and release-build
  dependency preparation fixes.
- Include the Android signing/verification workflow and Windows installer/update
  work present at this source milestone. Later candidates retain these changes.

## 1.4.1 — Source candidate (2026-12-08)

- Update default core, macOS and Nix package versions to 1.4.1.
- Prepare existing Sparkle and Windows signed-update flows for old-to-new
  installation acceptance, without changing the vault format.

## 1.4.0 — Source preparation (2026-12-01)

- Prepare macOS Universal ZIP/DMG packaging, Windows x64/ARM64 archives, signed
  update metadata and checksum generation.
- Add English development, contribution, security and release-process guides,
  source dependency inventory and third-party attribution entry points.
- Default new Windows settings to the system UI language with English fallback;
  preserve explicit choices and legacy implicit Chinese preferences.

Source dates identify repository milestones, not publication dates. Record actual
install/upgrade results against each exact candidate separately. An upstream
Ghostty tag is not an Ion binary release record.
