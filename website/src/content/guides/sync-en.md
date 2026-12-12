---
title: "Sync and data management"
description: "Configure iCloud or WebDAV vault sync and learn how to join, switch, and recover."
locale: "en"
route: "docs/sync"
section: "docs"
order: 4
---

## Sync is optional

Vault sync is off by default. macOS, Windows, iPhone/iPad and Android can use your own HTTPS WebDAV service. iCloud sync on Apple platforms requires a build with CloudKit entitlements. When enabled, encrypted vault data is stored in your Apple Account's private CloudKit database and exchanged with devices joined to that vault.

## What is synchronized

| Data                                                          | Included?                                             |
| ------------------------------------------------------------- | ----------------------------------------------------- |
| Hosts and organization, such as groups                        | Yes                                                   |
| Login passwords and key passphrases                           | Only for connections with explicit credential sharing |
| Private key contents and local key paths                      | No                                                    |
| Server trust records, terminal appearance, recent connections | No                                                    |
| Local device unlock keys                                      | No                                                    |

## Turning sync off is not cloud deletion

Turning sync off leaves the cloud vault in place. Deleting a synchronized host may propagate to other devices. Uninstalling the app does not guarantee removal of Keychain data, iCloud data, device backups, or remote server logs.

Manage iCloud data and device backups through Apple's settings. [Contact support](/support) if you need help.

## Remove the vault from this Mac

The Remove from This Mac flow in Vault requires an encrypted backup before local removal. It does not delete the cloud vault or securely erase every historical copy. Preserve local-only key paths, credentials, and unsynchronized changes separately.

After rejoining a cloud vault, check your hosts, reselect local keys, and re-enable local authentication. See the [privacy policy](/privacy) for more details.

## Built-in WebDAV

On macOS, open Sync Destination in the SSH vault. On Windows, open WebDAV vault sync in the SSH vault. On iPhone and iPad, choose WebDAV under Settings → SSH Vault Sync. On Android, open Settings → SSH Vault Sync → Configure WebDAV.

1. Enter the final HTTPS address, an existing dedicated directory, the WebDAV username, and the service password. Test the connection. Devices need the same directory and sync namespace. Release builds use `production`.
2. If the target already has a vault, unlock it with its vault password or recovery key and review the merge before joining. The service password signs in to the WebDAV server. Enabling sync on an empty target creates the remote vault.
3. Before switching targets, turn off sync for the current target, save an encrypted backup, and verify the new target. The previous remote vault stays in place. For concurrent edits to the same item, review each conflict before retrying. After an interrupted upload, Ion checks whether the remote server already saved the previous write.

A service needs valid TLS, reliable conditional writes, and exclusive collection write locks that do not expire automatically. iOS sync runs mainly in the foreground or on demand. Android polls while in the foreground with retry backoff; an optional background SSH notification does not promise continuous background vault sync. Locking or backgrounding retains pending work. An interruption may leave a server lock in place. If reads work but writes remain blocked, ask the server administrator to verify that the original request has ended and check for a retained lock.

On macOS, you can also configure [custom sync providers](/docs/custom-extensions).

[macOS extensions](/docs/extensions) · [Downloads and release status](/download)
