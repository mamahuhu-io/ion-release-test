---
title: "Remote files and transfers"
description: "Browse, transfer, and compare files within an SSH session."
locale: "en"
route: "docs/remote-files"
section: "docs"
order: 3
---

## Open remote files

On macOS, connect from SSH Host Manager and open Remote Files. On Windows, connect from the vault or connection manager in the sidebar, then open SFTP Files from the toolbar. Supported desktop sessions can also open the panel after a single-alias `ssh` connection with shell integration enabled.

Supported new Bash/Zsh sessions can automatically follow the terminal directory. Browsing manually or entering a path pauses following; select Follow terminal to resume. Other shells and custom remote commands require additional integration.

## Upload and download

- Upload… accepts files and folders. On macOS, Finder drop uploads first show the destination and ask for confirmation.
- Downloads use a location chosen through the system file picker. Multi-item downloads use a destination folder.
- Name conflicts ask whether to replace or skip. You can apply a decision to remaining conflicts in the current batch.
- Recursive transfers preserve directories and empty folders, skipping symbolic links by default.

The transfer window groups progress by batch. Hiding the file panel does not stop tasks. Reaching 100% does not necessarily mean verification and final commit have finished.

## Preview and compare

Text previews and local / remote comparisons are read-only and load up to 2 MiB per side. Content stays in memory and is released when the window closes. HTML and scripts are not executed.

## One-way directory sync

Choose both directories, preview the differences, then confirm execution. Normal sync keeps destination-only files. Mirror deletion requires a separate preview and confirmation; completed deletions cannot be undone.

## Pause, cancel, and disconnect

Single-file resume works only within the original SSH session, not after restarting the app. Cancellation is not rollback; completed files remain. Disconnections may leave `.ion-upload-UUID.part` or `.ion-download-UUID.part` files. Verify them before cleanup.

If a commit result is uncertain, refresh and check the destination before retrying. Keep independent backups of important files.

## Optional syntax highlighting

On macOS, select the standalone Text Highlighter or your own compatible engine to color preview text. It neither modifies the file nor executes its contents. Previews read up to 2 MiB per side, while v1 highlighting requests are limited to 512 KiB; oversized or failed requests fall back to plain text.

[Learn about highlighting extensions and setup](/docs/extensions)
