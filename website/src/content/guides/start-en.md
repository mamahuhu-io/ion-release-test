---
title: "Getting started with Ion"
description: "Choose your platform, set up your terminal, and open your first SSH connection."
locale: "en"
route: "docs/getting-started"
section: "docs"
order: 1
---

Check your platform on the [Get Ion page](/download). Only use a verified
download link listed there. If no link is shown, this site provides setup
guidance without confirming an available installer or store listing. Have your server address, username, port, and authentication method ready. Get the server fingerprint from your administrator or another trusted source.

## macOS

1. When a verified macOS DMG is listed on the Get Ion page, open it and drag Ion into Applications. Open Ion to use your local shell. Adjust the theme, font, and font size in Settings.
2. Open the SSH Host Manager and add a host with an alias, address, username, and authentication method. Create and unlock a vault to manage credentials.
3. Verify the server fingerprint on the first connection. Once connected, open Remote Files in the same session.

## Windows

1. When verified Windows downloads are listed, choose the build matching your Windows architecture. The recommended current-user EXE installer needs no administrator permissions. Alternatively, extract the ZIP into a dedicated writable program folder. Open Ion and choose a local shell, such as PowerShell, in Settings.
2. Open the vault or connection manager from the sidebar. Create or unlock the vault, then add a host with its address, username, and authentication method.
3. Verify the server fingerprint on the first connection. Once connected, open SFTP Files from the toolbar.

Open **More actions → Check for updates** to review a new version and choose to download it. Downloads continue in the background when the update window closes; restart to install when convenient. Automatic checks fetch version metadata only and can be disabled under **Settings → General → Software updates**.

## iOS

1. Use a verified App Store or TestFlight link when one is listed on the Get Ion page. This site currently lists neither. With an authorized preview installed, open the app. In the host list, tap Add Host and enter the address, username, and port.
2. Configure password authentication or import a private key accepted by the server. Save the host, connect, and verify its fingerprint on the first connection.
3. Run commands on the remote server. Use Appearance settings to preview and adjust the font size. If the connection has closed while you were away from the app, reconnect from the host list.

## Android

The Android preview is a remote SSH client for 64-bit Android 9 or later. It does
not include a local shell or SFTP browser. Use a verified signed APK when one is
listed on the Get Ion page; a download from another source needs its own identity
and signature verification.

1. Open SSH Hosts, add your server and choose password or supported private-key
   authentication. Verify the host fingerprint on the first connection.
2. Run commands on that server. Configure language and terminal appearance in
   Settings; English and Simplified Chinese are available.
3. For sync, open Settings → SSH Vault Sync → Configure WebDAV. Keep private keys
   on each device. Background connections are optional and remain subject to
   notification permission, battery and network limits.

Upgrade by installing a higher-version APK with the same package identity and
compatible signature. Preserve your vault backup and recovery material. Do not
uninstall to work around a signing mismatch. Android has no in-app updater.

## Next steps

- [Manage SSH hosts and the vault](/docs/ssh-vault)
- [Browse and transfer remote files on desktop](/docs/remote-files)
- [Sync your vault with WebDAV or iCloud](/docs/sync)
