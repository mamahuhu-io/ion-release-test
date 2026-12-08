---
title: "Getting started with Ion"
description: "Choose your platform, set up your terminal, and open your first SSH connection."
locale: "en"
route: "docs/getting-started"
section: "docs"
order: 1
---

Choose a device on the [Get Ion page](/download). Have your server address, username, port, and authentication method ready. Get the server fingerprint from your administrator or another trusted source.

## macOS

1. Open the DMG from the Get Ion page and drag Ion into Applications. Open Ion to use your local shell. Adjust the theme, font, and font size in Settings.
2. Open the SSH Host Manager and add a host with an alias, address, username, and authentication method. Create and unlock a vault to manage credentials.
3. Verify the server fingerprint on the first connection. Once connected, open Remote Files in the same session.

## Windows

1. Choose the build matching your Windows architecture. The recommended current-user EXE installer needs no administrator permissions. Alternatively, extract the ZIP into a dedicated writable program folder. Open Ion and choose a local shell, such as PowerShell, in Settings.
2. Open the vault or connection manager from the sidebar. Create or unlock the vault, then add a host with its address, username, and authentication method.
3. Verify the server fingerprint on the first connection. Once connected, open SFTP Files from the toolbar.

Open **More actions → Check for updates** to review a new version and choose to download it. Downloads continue in the background when the update window closes; restart to install when convenient. Automatic checks fetch version metadata only and can be disabled under **Settings → General → Software updates**.

## iOS

1. Install Ion from the App Store on your iPhone or iPad. Open the app. In the host list, tap Add Host and enter the address, username, and port.
2. Configure password authentication or import a private key accepted by the server. Save the host, connect, and verify its fingerprint on the first connection.
3. Run commands on the remote server. Use Appearance settings to preview and adjust the font size. If the connection has closed while you were away from the app, reconnect from the host list.

## Next steps

- [Manage SSH hosts and the vault](/docs/ssh-vault)
- [Browse and transfer remote files on desktop](/docs/remote-files)
- [Sync your vault with WebDAV or iCloud](/docs/sync)
