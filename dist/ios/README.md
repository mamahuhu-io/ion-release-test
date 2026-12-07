# iOS Local App Store Archive

macOS continues to use the `dist/macos/` release pipeline. This directory does not upload, install, or deploy CloudKit.

First use an unpacked Zig 0.17.0 to build the shared core containing iOS device and simulator slices:

```sh
python3 dist/ios/build_core.py --zig /path/to/zig-0.17.0/zig
python3 dist/ios/archive.py --version 1.0 --build-number 1 --output /tmp/Ion-1.0-1.xcarchive
```

The core script checks the Zig version and the SHA-256 of the original standard library files, then fixes the iOS file descriptor fields in a temporary copy. The original toolchain is left unchanged. Use `--debug` for debug builds.

The archive script prepares the IonDAV XCFramework required by the built-in WebDAV. Use a non-existent output path; the version number is only a parameter for this build. Xcode, resolved
Swift packages, and locally available signing identities and provisioning profiles are required. By default the script does not allow Xcode to update accounts or provisioning profiles;
pass `--allow-provisioning-updates` explicitly when needed. `--unsigned` enables an unsigned compile audit, but the artifact is not distributable. Archive failures and verification failures both return non-zero; the script does not fall back to different signing or overwrite an existing archive.

```sh
python3 dist/ios/verify_app.py /tmp/Ion-1.0-1.xcarchive
```

To export an App Store IPA locally, set the following in `ExportOptions.plist`:

| Key | Value |
| --- | --- |
| `method` | `app-store-connect` |
| `destination` | `export` |
| `teamID` | `<your Apple Developer Team ID>` (also set `ION_APPLE_TEAM_ID`) |
| `signingStyle` | `manual` |
| `signingCertificate` | SHA-1 fingerprint of a valid Apple Distribution certificate on this Mac |
| `provisioningProfiles` | Dictionary mapping `io.mamahuhu.ion.ios` to the corresponding App Store provisioning profile name, such as `Ion iOS App Store Distribution` |
| `manageAppVersionAndBuildNumber` | Boolean `false` |

```sh
xcodebuild -exportArchive -archivePath /tmp/Ion-1.0-1.xcarchive \
  -exportPath /tmp/Ion-1.0-1-export -exportOptionsPlist /path/to/ExportOptions.plist
ditto -x -k /tmp/Ion-1.0-1-export/Ion.ipa /tmp/Ion-1.0-1-unpacked
python3 dist/ios/verify_app.py /tmp/Ion-1.0-1-unpacked/Payload/Ion.app --require-distribution
```

A normal archive check does not prove App Store distribution signing: an Xcode archive may use a Development identity,
and signing as Distribution only happens at export. The check covers Production CloudKit signing, the ten-language resources, the app privacy manifest, IonDAV embedding and copyright files,
the verification/local-run entry points, and local process import; it does not connect to a server or prove that Production cloud sync works.
Apple's upload validation, TestFlight, and review remain separate steps.

## Privacy Manifest Rationale

| Category / reason | Purpose in the app |
| --- | --- |
| UserDefaults / CA92.1 | AppLanguage, mobile terminal preferences, and recent connections; only accesses the app's own preferences |
| FileTimestamp / C617.1 | Shared Zig file operations and vault access read metadata of files in the app's own container |
| FileTimestamp / 3B52.1 | User-selected key files for import; accessed under picker authorization |
| SystemBootTime / 35F9.1 | Zig/runtime timing for in-app durations and timeouts; no device boot fingerprint is sent externally |

`PrivacyInfo.xcprivacy` declares that the app does not track, has no tracking domains, and collects no analytics data. Dependencies keep their own
manifests. This does not replace the App Store privacy questionnaire; review the questionnaire against the final binary, website, and support-channel data handling.

## Submission Materials and External Checks

1. Review `docs/ios-privacy-policy-en.md` alongside `docs/privacy-policy.md` and
   both website privacy translations. Publish the reviewed website policy at
   `https://ion.mamahuhu.io/privacy`; confirm it includes the mobile disclosures,
   requires no login, is readable on mobile, and shows the correct email.
   The in-app policy is readable offline; the public web page is not deployed automatically with the archive. Future changes must keep these texts in sync with
   `MobileAppInformation.swift` / the ten-language resources. See `docs/privacy-policy.md` for product privacy details.
2. Confirm the App Store Connect app record, developer entity, name availability, version, pricing, regions, age rating,
   support URL, and privacy labels. Describe the app as a remote SSH client; the store description must not promise a local iOS shell.
3. The encryption documentation covers SSH authentication and transport encryption in Citadel/NIOSSH, the algorithm implementations in Swift Crypto,
   shared vault AES-GCM and password derivation. Complete export declaration according to the current Apple questionnaire and distribution regions;
   do not fill it in as "only calls system HTTPS", and do not add `ITSAppUsesNonExemptEncryption=false` without confirmation.
4. In CloudKit Console, confirm the Production Schema of the actual Ion container; verify the first sync in both release environments, edits/deletes, conflicts, offline reconnects, account switching, explicit credential sharing, and disabling sync.
   Do not treat Development success or a Production entitlement as proof that Production works.
5. Use an isolated review SSH server, and provide a temporary review account with limited permissions and a verifiable host fingerprint, plus connection steps.
   Do not use a developer's personal server, private key, or real production credentials; keep the server reachable during review.
6. On real iPhone/iPad devices, check the keyboard, rotation, multi-window/layout, permission denial and recovery, connection failure and background recovery,
   language change on reopen, and the privacy page; produce real screenshots on both device types. Have the ten-language legal text reviewed by native speakers.
