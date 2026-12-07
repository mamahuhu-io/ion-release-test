---
title: "SSH and the local vault"
description: "Manage hosts, protect credentials, and keep a recovery path."
locale: "en"
route: "docs/ssh-vault"
section: "docs"
order: 2
---

## Create a vault

Create a vault in SSH Host Manager on macOS, in the vault or connection manager on Windows, or in SSH vault settings on iPhone and iPad. Set a vault password of at least 12 characters, then follow the creation and migration steps. Store the recovery key somewhere safe before confirming that you have saved it.

**A recovery key is not a configuration backup.** Export an encrypted backup separately. If both your password and recovery key are lost, Ion cannot decrypt the vault for you.

## Three different passwords

| Password           | Purpose                                              |
| ------------------ | ---------------------------------------------------- |
| Vault password     | Unlock the vault and restore backups                 |
| SSH login password | Authenticate to a remote server                      |
| Mac login password | Verify your identity only in the macOS system dialog |

Saving a remote password requires selecting Save login password in vault. A private key passphrase is different from the server login password. External OpenSSH entries are read-only; preview and import them as Ion-managed entries before editing managed authentication settings.

## Device authentication on macOS

Unlock the vault, then enable Enable Local Authentication in Vault. The system determines whether Touch ID or a permitted Mac password method is available. Ion does not receive fingerprints or the system password. The local unlock key stays in protected, device-specific Keychain storage, outside cloud sync and exported backups.

Locking the vault does not disconnect existing SSH/SFTP sessions. Ongoing transfers do not keep the vault unlocked indefinitely.

## Connect from the macOS terminal

With Ion shell integration enabled, open a new local terminal and run:

```sh
ssh studio
```

Replace `studio` with your managed alias. Supported single-alias calls can request an unlock and continue. Complex arguments, `command ssh`, explicit `/usr/bin/ssh`, and nested remote SSH do not carry the same guarantee. Cancellation or timeout does not fall back to old plaintext configuration.

## Back up and restore

Use Export Encrypted Backup… to save a backup. To restore, choose Restore Encrypted Backup…, run Validate Backup, then confirm replacement. An older backup keeps its original password even after the current vault password changes.

On a new Mac or after restoring another vault, re-enable device authentication and rebind local private key paths as needed.
