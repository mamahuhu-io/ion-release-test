---
title: "Privacy policy"
description: "How Ion handles terminal content, credentials, and your data."
locale: "en"
route: "privacy"
section: "privacy"
order: 0
---

_Updated December 12, 2026 · Provided by Mamahuhu · Contact: [support@mamahuhu.io](mailto:support@mamahuhu.io)_

This policy covers macOS, Windows, iPhone/iPad and Android. The sections on system OpenSSH and macOS diagnostics packaging describe the Mac app; online updates cover both desktop platforms. Both mobile clients run commands on remote SSH servers.

## Our default

Ion is local-first. It does not automatically upload telemetry, crash reports, logs, diagnostics packages, terminal input or output, clipboard contents, environment variables, or credentials. Ion does not include advertising or usage analytics. Mamahuhu does not sell terminal content or credentials.

## Local data on macOS

Ion stores configuration, caches, local crash files and user-generated diagnostics
packages in its data directories. Application logs use macOS Unified Logging. Normal operation does not read or modify Ghostty user configuration, cache, state, or crash directories.

Ion does not automatically collect terminal screens, scrollback, command history, shell environment variables, clipboard content, keys, passwords, tokens, or cookies as telemetry or diagnostics.

## Local data on Windows

Ion stores settings, host trust records, and the encrypted SSH vault in its local application data directory. If you save your WebDAV service password, Ion protects it locally with DPAPI for your current Windows user. Application logs record lifecycle events, error types, and session performance. In normal operation, logs omit terminal input and output, shell profile arguments, and environment variables. You can review diagnostics before choosing whether to copy and share them.

## Android

The Android preview stores hosts, organization, recent connections and settings
in app-private storage. Without a vault, host metadata is local plaintext;
saved secrets and imported private-key material are protected locally using
Android Keystore-backed encryption. A configured vault and exported vault
backups are encrypted. Optional biometric/device authentication protects local
unlocking; Ion does not receive biometric templates or the device passcode.
Keep the vault password and recovery material independently of device unlock.

SSH sends authentication exchanges and terminal input only to the selected
server; commands execute there. Public-key authentication uses signatures and
does not send the private key. First-use fingerprint confirmation and changed-key
blocking protect host trust. Server operators control their logs and retention.

Optional WebDAV sends encrypted vault data only to the configured HTTPS server.
The service password is encrypted locally using Android Keystore and stays out
of the vault sync payload. Login passwords and key passphrases sync only with
explicit per-host credential sharing. Private keys, local trust records and
terminal history remain device-local. The provider can observe request metadata
such as IP addresses, times and sizes, and controls remote logs and backups.

Clipboard and file import/export are user-initiated. Optional background SSH
connections use a foreground service with a persistent notification; notification
permission, OEM power policies, network changes and process death may interrupt
them. This does not promise background vault sync. Android uses manual signed
APK upgrades and has no in-app update feed.

The app disables Android automatic backup and device transfer for its local
application data. User-exported files and remote copies are separate. Clearing
app data or uninstalling may destroy local keys and data; first export an
encrypted backup and retain its password/recovery material. Keep local-only
private keys separately. Disabling sync or removing the app does not delete
remote vaults, exported files or server logs. Ion cannot recover a lost vault
password or recovery key.

## SSH and the macOS vault

Authentication and host-key verification use system OpenSSH. Connection associations and parsed targets stay in process memory and are not persisted through window restoration or uploaded. Private temporary directories and control sockets are accessible only to the current user.

Supported command-line integration briefly stores the terminal device, requested alias, local script path, confirmation, and fixed status markers in a private handshake directory. It does not store command output or credentials. Requests are cleared on confirmation, cancellation, or timeout; directories are cleared on terminal or application exit. Abnormal termination may leave files behind. Remote escape sequences cannot register sessions through this channel.

An optional encrypted local vault stores managed connections, organization, and explicitly saved login passwords or private key passphrases. Private key file contents are not copied into this vault; one-time codes are not saved. Vault backups are encrypted. Optional local unlock keys are protected by user-presence authentication in device-specific Keychain storage and do not sync. Ion does not receive your Mac password or biometric information. Failed authentication does not fall back to legacy unlock entries.

Addresses, usernames, and key paths may briefly appear in restricted session configuration. Saved passwords and passphrases use a local authentication channel, not command arguments, shell history, or temporary configuration. Older plaintext files and independently saved backups are not automatically erased. You can explicitly clean up unchanged legacy Ion copies. Locking the vault does not disconnect established sessions. OpenSSH may update known_hosts or interact with your SSH Agent when you connect.

Ion requests cleanup of its master connections and temporary directories on exit. After a managed terminal command ends, new file work is blocked while accepted tasks finish or are cancelled. Pending replacement cannot be approved after terminal exit. Temporary exit markers and scripts follow session cleanup rules.

## SFTP, previews, and file transfers

File operations use the SSH connections and paths you select. File names, directory entries, and contents are not uploaded as telemetry or written into Ion application logs. Raw filename bytes are kept separately from display text; file operations do not construct shell commands from decoded display names.

Uploads and downloads first write unique temporary files in the destination directory and commit only after success. Existing destinations require confirmation. Batch conflict decisions apply only to that batch; retries check conflicts again. File picker authorization and Finder drop access are held only as needed by confirmation, scanning, queued work, transfers, and paused tasks; no persistent bookmarks are saved. A cancelled or failed operation attempts temporary-file cleanup, but lost connections may leave `.ion-upload-UUID.part` or `.ion-download-UUID.part` files.

Paths, queues, metadata, conflict snapshots, and terminal directory reports stay in memory. Supported remote Bash/Zsh connections install temporary session hooks without modifying the user's original startup files; forced interruption may leave temporary files. Hiding the panel does not stop tasks. Application exit cancels work. Ending a terminal connection blocks new work; accepted active tasks may finish or be cancelled, and paused items are cancelled.

Single-file pause retains the temporary destination and in-memory paths, attributes, SHA-256 hashes, and verified offsets. Start and resume read the source and verify destination prefixes; finalization verifies the temporary file. These operations may add reads and traffic over the selected SSH connection, not to other services. Unverifiable temporary files are left in place with a notice. Resume does not survive application exit.

Recursive transfers preserve directory structure and skip symbolic links by default. Cancelling does not roll back completed files. One-way sync builds an in-memory preview before confirmation. Optional hash comparison reads selected files without storing copies or hashes. Normal sync keeps destination-only entries; mirror deletion requires separate confirmation and is irreversible once completed. If a rename was committed but its reply was lost, refresh and verify the destination before retrying.

Text preview and local / remote comparison read at most 2 MiB per side. Text and hashes stay in memory, without preview cache files, logging, or execution of scripts or HTML. Closing the window releases content. Only an explicit Copy text action writes preview text to the clipboard. Downloading is a separate, authorized file operation. Name-conflict prompts read attributes rather than complete file contents.

## iPhone and iPad

Ion stores hosts, groups, tags, favorites, recent connections, and interface preferences locally. Imported private keys and local server trust records use the device Keychain; configured vault contents are encrypted. Passwords and passphrases are saved only when requested.

Mobile SSH uses an in-app library. Authentication data and terminal input travel over SSH to the server you choose, where commands execute. Server operators control their logs and retention. Public-key authentication uses signatures and does not send private key material to the server.

Local network access reaches your selected servers. File access is for application data and user-selected imports. Face ID or device authentication can protect local secrets; Ion does not receive biometric templates or device passcodes. Copy and paste use the system clipboard when you request them.

## Optional WebDAV sync

Ion for macOS, Windows, iPhone/iPad and Android can connect to an HTTPS WebDAV service you select. When sync is enabled, Ion writes the encrypted vault to the selected directory. The service operator manages server logs, backups, and retention. Turning sync off stops local data exchange and leaves the remote copy in place.

## Optional iCloud sync on Apple devices

Sync is off by default. When enabled, encrypted SSH vault data is stored in the private CloudKit database of your Apple Account and exchanged with devices joined to the same vault. It includes hosts and organization. Login passwords and key passphrases are included only for connections where you explicitly enable credential sharing.

Private key contents, local key paths, server trust records, terminal appearance, recent connections, and device-specific unlock keys are not part of the sync payload. Deleting synchronized hosts may propagate to connected devices. Turning sync off does not delete the cloud vault.

## Crashes, logs, and diagnostics

Crashes are local by default and may contain stacks, paths, commands, memory fragments, or runtime context. They are not automatically uploaded or included in diagnostics packages. Sending a crash report requires an explicit user decision. Crash analysis uses local files and privately retained symbol archives for manual symbolication.

macOS Unified Logging content is not automatically exported or uploaded. Any future export must be user-triggered, previewed, exclude terminal content, environment variables, clipboard and credentials by default, and redact sensitive paths, usernames, hostnames, and token-like fields.

Manually generated diagnostics use a fixed allowlist: product/build information, redacted paths, Ion data-directory metadata, crash filename listings, and allowlisted diagnostics-report output. They exclude configuration bodies, logs, crash contents, terminal content, environment variables, clipboard, and credentials. Packages are generated locally; sending information to support is a separate choice.

## Updates

Official direct-download macOS and Windows builds check and download updates from the Ion GitHub repository selected at build time, through GitHub and its download CDN. macOS uses Sparkle; Windows checks version metadata once after launch by default; this can be disabled in Settings. Downloading and restarting to install require confirmation. Requests expose standard network information, but do not upload terminal content, connections, passwords or vault data. Development builds without update configuration cannot update online. Ion does not use Ghostty's update service.

## Removal and your choices

You can delete local configuration, caches, crash files, and diagnostics packages. Deleting configuration resets settings. Ion retains no remote copies of local crashes or diagnostics unless you previously sent them to support.

Uninstalling the app does not guarantee removal of Keychain items, iCloud data, device backups, or remote server logs. Manage cloud data and backups through Apple's settings. Local vault removal is not secure erasure of all historical copies. See [sync and data management](/docs/sync) for the distinction.

## External services and support

Apple, your SSH server operators, and mail or browser applications handle data under their own rules. Apple may process platform diagnostics according to your settings. Information voluntarily sent to support is used to handle your request; do not send passwords or private keys. The in-app notice is available offline; opening the public website or contacting support is your choice. Material changes to data handling will be reflected in this policy.
