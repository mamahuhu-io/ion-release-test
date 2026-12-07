---
title: "Plugins and extensions"
description: "Add text highlighting or connect a custom vault sync provider."
locale: "en"
route: "docs/extensions"
section: "docs"
order: 5
---

## Two extension points on macOS

Ion currently supports **text-preview syntax highlighting** and **SSH vault synchronization**. The project provides a standalone highlighter and a protocol for compatible custom sync providers. This is not an arbitrary UI plugin system or a mobile extension feature.

| Extension            | Purpose                           | Distribution status                                                                                       |
| -------------------- | --------------------------------- | --------------------------------------------------------------------------------------------------------- |
| Ion Text Highlighter | Syntax coloring for text previews | Built and installed separately; the development package requires Custom trust and is not bundled with Ion |

This site has no verified public plugin downloads yet. Users with local builds can follow the setup below. A development package is not necessarily a notarized release.

## Text preview highlighting

The maintained Text Highlighter uses SwiftHighlight and declares 33 languages/grammars, with some shared grammar families. It provides lexical highlighting, not compilation, semantic analysis, or coloring of terminal output.

1. In General → Text preview highlighter, select the standalone executable.
2. Verify its source, explicitly confirm Custom trust, and test it.
3. Enable it after a successful test, then choose Automatic or a supported language.

The extension receives a base filename and a preview-text snapshot. It returns token ranges that Ion maps to foreground colors. Preview HTML and scripts are not executed. The v1 highlighting limit is 512 KiB, below the 2 MiB-per-side preview reading limit. Unsupported languages, oversized input, and timeouts fall back to plain text.

The maintained implementation works offline. The installed executable does not require a Swift compiler, Python, or Node.js; these are build-time tools.

## WebDAV

Set up WebDAV from the vault’s built-in sync settings. See the [sync guide](/docs/sync).

## Customize either extension

Choose another trusted implementation or write your own highlighter or sync provider using the v1 protocols. Any implementation language is possible, but the macOS loader requires a standalone Mach-O executable, not a shell command, Python/Node script, or dynamic library.

Read the [custom extension development guide](/docs/custom-extensions) for protocol entry points, source locations, and validation requirements.

## Trust and updates

Extensions run as local programs with your user permissions. **Process separation and protocol validation are not an operating-system sandbox.** A highlighter can receive preview text; a sync provider can receive service credentials and encrypted payloads. Install only programs you trust.

Moving, updating, or replacing a program can invalidate its trust and require verification again. Resolve Gatekeeper rejection with a correctly signed/notarized package, not by removing quarantine. Disabling or removing an extension does not delete remote data.
