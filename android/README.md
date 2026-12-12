# Ion Android

Native Kotlin / Jetpack Compose client for 64-bit Android 9 (API 28) and later. Uses the
actual Ghostty VT C ABI, Ion shared sync rules and shared WebDAV runtime, with
Android-specific SSH, cryptography, storage, lifecycle and input adapters.

## Implemented scope

- Host editing, groups, tags, favorites, recent connections, search and JSON host
  import/export; password and local private-key SSH authentication.
- Up to eight application-owned SSH sessions; native ANSI/Unicode terminal,
  scrollback, hardware keyboard, IME composition, auxiliary keys, search,
  selection/copy and confirmed multiline/control-character paste.
- Host-key first-use confirmation, changed-key blocking and local trust management.
- Apple-compatible Ion v1 encrypted vault: raw UTF-8 PBKDF2, AES-GCM, recovery key,
  password change, encrypted import/export and retained encrypted recovery archives.
- Android Keystore device secrets and opt-in strong biometric/system authentication.
  Biometric enrollment is a local convenience; preserve the vault password/recovery key.
- HTTPS WebDAV test/setup, explicit empty-target initialization, remote-vault join
  preview, encrypted shared projection, conditional writes/locks, automatic foreground
  sync, bounded retries, cancellation, record conflicts and password-header conflicts.
- System/light/dark appearance, three terminal palettes, font size, cursor style/blink,
  English/Simplified Chinese, offline privacy notice and bundled open-source notices.
- Default disconnect and vault lock when leaving the app; optional foreground service
  with a private persistent notification and disconnect action. System process death,
  OEM power policies and network changes can still terminate sessions.

Private keys, device trust and terminal history never enter WebDAV projection.
Password/key-passphrase sharing requires explicit per-host authorization. Without a
vault, host metadata is app-private plaintext and saved secrets are Keystore-encrypted.
The application disables Android automatic backup/device transfer of this local data.

This mobile implementation does not add a local Linux shell, ProxyCommand,
agent forwarding, jump-host execution or SFTP browser. Imported unsupported connection
configuration is retained and connection is blocked with an explanation.

## Interface and navigation

The Android UI follows the iOS client's page hierarchy: Terminal Sessions is home,
with toolbar entries for SSH Hosts and Settings. Hosts use grouped lists; Settings
contains language, cross-device sync, local terminal appearance, SSH security and
About. Settings → SSH Vault Sync → Configure WebDAV opens a full-page form. Host
editing, trust, privacy and backup management use independent pages. Android back,
Material input/switch/menu controls, IME, SAF and biometric prompts remain native.
The fixed Ion blue and grouped neutral surfaces are shared across light/dark modes.
An explicitly saved appearance preference is retained; the default is dark, as on iOS.

## Reproducible builds

Requirements: JDK 17, Python 3, Zig **0.17.1**, Android SDK platform **36**,
build tools **35.0.0**, NDK **28.2.13676358**, CMake **3.22.1**. SDK components and
licenses must already be installed. Set `ANDROID_HOME` and `JAVA_HOME` for your host.
The wrapper pins Gradle 8.13 and its official distribution SHA-256; AGP is 8.12.1.

From the repository root:

```sh
python3 android/scripts/build-native.py
android/gradlew -p android :data:testDebugUnitTest :app:lintRelease
android/gradlew -p android :app:assembleQa :app:assembleRelease :app:bundleRelease
```

The native build pins the matching NDK and downloads checksum-verified libxml2 through
`ion-core/scripts/build-webdav.py`. Production modules never load a `test/` project.
`app/build.gradle.kts` generates native Android string resources, runtime dependency
inventory and embedded licenses; font/license assets come from their owning sources.
Kotlin formatting: `android/gradlew -p android formatKotlin`.

ABIs: `arm64-v8a` and `x86_64`; `-PionAbis=arm64-v8a` selects one ABI for developer
builds (build the corresponding native library first). Native ELF and APK alignment
are checked for 16 KiB pages; actual 16 KiB devices still require acceptance.

## Candidate signing and artifacts

- `app/build/outputs/apk/qa/app-qa.apk`: optimized, non-debuggable candidate, signed
  using the local Android development key; separate ID `io.mamahuhu.ion.android.qa`.
- `app/build/outputs/apk/release/app-release-unsigned.apk`: unsigned production APK.
- `app/build/outputs/bundle/release/app-release.aab`: unsigned production app bundle.

The QA certificate is not the future production identity. Production signing reads
`ION_ANDROID_KEYSTORE`, `ION_ANDROID_STORE_PASSWORD`, `ION_ANDROID_KEY_ALIAS`, and
`ION_ANDROID_KEY_PASSWORD` from the local environment. Never commit or send these
values in chat. No production keystore is created automatically.

Install the candidate on a connected test device with `adb install -r <candidate.apk>`.
Package already-built unsigned outputs into a **new** destination:

```sh
python3 dist/android/package-candidate.py --output /absolute/new/output-directory
```

This collects APK/AAB, private debugging mappings, a validation procedure, build
metadata and SHA-256 sums. Keep this developer candidate bundle private; publish
only the reviewed APK and public metadata produced by the release workflow.
It does not upload, publish, sign a production release or modify user application data.

## Isolated integration tests

Use an isolated AVD/test device. The test APK generates synthetic state only in its
own QA app sandbox. It imports the canonical Apple v1 crypto vector and test-only TLS
certificate/client key; those files are excluded from production assets.

```sh
python3 -m venv .build/android/qa-venv
.build/android/qa-venv/bin/pip install -r test/android/requirements.txt
.build/android/qa-venv/bin/python test/android/services.py
# In a separate terminal, with a running AVD:
android/gradlew -p android :app:connectedQaAndroidTest -PionTestBuildType=qa
```

The fixture binds SSH 28222 and HTTPS DAV 28443 to host loopback, accessible from the
Android emulator at `10.0.2.2`. No real SSH server, user key or WebDAV account is used.
The fixture generates short-lived self-signed TLS material and synthetic SSH keys under
`.build/android/qa-services`; restart it and rebuild the test APK if the cert expires.
Test TLS trust is explicitly injected; a separate test verifies production trust rejects
that self-signed certificate. Stop the fixture after the run.

See [Android validation](../docs/android-validation.md) for repeatable checks and
real-device/store-release requirements. Record results for each exact candidate;
this guide does not certify acceptance. A successful build is not store publication.

## Local production signing

`dist/android/build-release.py` reads a complete `ION_ANDROID_*` environment
configuration or reuses the publisher's private local signing configuration outside
the checkout. Keep the signing directory at mode 0700 and files at 0600, and back
up the identity securely to preserve upgrade continuity. The script refuses to
replace a missing or orphaned identity. The explicit `--create-signing` flag is
for first setup of a new publisher identity only; it must not replace an existing
Ion identity. Official builds must match `release-certificate.sha256`.

```sh
python3 dist/android/build-release.py
```

This produces `app-release.apk` and a signed AAB. QA remains separately development-signed.

## GitHub Actions APK releases

**Build Android APK** (`.github/workflows/android-release.yml`) builds a production-signed universal APK independently. The unified release workflow also calls it and includes the `.apk` in GitHub Release assets after signature/identity/native-payload validation. No Apple/Windows credentials are needed for the independent workflow.

Configure the existing Android production keystore and its three credentials in the GitHub `release` environment; see [Actions setup](../docs/android-github-actions.md). Never generate a new signing identity for each workflow run. The existing certificate fingerprint is public and pinned in `release-certificate.sha256`.

CI passes `-PionVersionName=X.Y.Z`, `-PionVersionCode=BUILD` and `-PionRequireReleaseSigning=true`. Independent builds default BUILD to the first-parent commit count, or accept an explicit increasing code. Universal APKs contain ARM64 and x86_64 and support Android 9+. End users download the APK asset from Releases; Actions artifact ZIPs are for build retrieval/testing. The workflow does not install to connected phones or publish to Google Play.

## Brand icons

Launcher foregrounds are generated from the same canonical
`images/Ghostty.icon/Assets/ion-logo.svg` used by the Apple Icon Composer project.
Android adaptive icons use its green symbol over black, with mask-safe margins and
an Android 13 monochrome layer. Notifications use a separate white alpha-only symbol.
`generateIonIcons` is a `preBuild` dependency; no hand-drawn placeholder icon remains.
