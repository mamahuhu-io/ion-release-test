---
title: "Build custom extensions"
description: "Replace the highlighter or implement your own vault sync provider."
locale: "en"
route: "docs/custom-extensions"
section: "docs"
order: 6
---

## Before you start

This guide is for macOS extension developers. Modify a maintained implementation or independently implement its protocol. Customization targets the two existing extension points, not arbitrary menus, views, or code injection into Ion.

Provide a standalone Mach-O executable, optionally universal, and package required runtimes yourself. Ion does not install interpreters. Use your own stable identifier rather than reserved official IDs. Self-reported names and IDs are not publisher verification.

## Protocol entry points

| Extension point   | Capabilities             | Requests                    |
| ----------------- | ------------------------ | --------------------------- |
| Text highlighting | `--ion-highlighter-info` | `--ion-highlighter-request` |
| Vault sync        | `--ion-sync-info`        | `--ion-sync-request`        |

Each request uses a separate process. Capability commands emit one JSON object and exit. Request commands read a single JSON document from stdin until EOF and emit a single response object to stdout. Do not mix in logs, progress, or additional objects. Do not log text, credentials, keys, or sync payloads.

## Implement a highlighter

Requests include the protocol version, request ID, language, base filename, text snapshot, and execution budget. Responses echo the ID and return a status, language, and sorted, non-overlapping UTF-8 byte ranges.

Use roles such as `keyword`, `string`, `number`, `comment`, `property`, `function`, `type`, and `tag`. Ion chooses colors. Plugins do not return RGB values, HTML, or execution instructions. Respect Unicode boundaries; character indexes are not UTF-8 byte offsets.

The v1 limits include 512 KiB of text, 4 MiB requests, 8 MiB responses, and 40,000 spans. The stricter negotiated or host limit applies. Errors and budget exhaustion must return the appropriate status rather than partial highlighting disguised as success.

Repository references:

- `extensions/text-highlighter/`: the maintained SwiftHighlight wrapper.
- `extensions/highlighter-protocol/`: protocol fixtures and a minimal third-party Swift example.
- `extensions/highlighter-protocol/README.md`: v1 fields, UTF-8 semantics, protocol fixtures and a minimal custom implementation.

## Implement a vault sync provider

Ion includes WebDAV in the vault on macOS, Windows, and iOS. Follow the [sync guide](/docs/sync) to set it up. The steps below are for custom providers.

Capabilities declare `ion-vault-sync`, version 1, your own provider ID, and support for `probe`, `fetch`, and `save`. The current configuration shape is `webdav-v1`, not a plugin-generated configuration UI. Other transports needing different configuration may require a new protocol revision.

Transport only opaque encrypted vault data. `probe` validates conditional-write behavior. `fetch` returns ciphertext and the version of that same object. `save` distinguishes create-only from version-conditional replacement. Conflicts must fail so Ion can merge; never fall back to unconditional overwrites or simulate atomic updates with a client-side hash check followed by a write.

Raw ciphertext is limited to 32 MiB; request and response JSON to 64 MiB each; an operation process to 120 seconds. Declaring capabilities does not prove a remote service's concurrency protections.

Repository references:

- `extensions/sync-protocol/README.md`: the full v1 contract.
- `extensions/sync-protocol/vault-sync-v1.schema.json`: machine-readable field constraints.
- `extensions/sync-protocol/fixtures/` and `examples/LocalFixture.swift`: protocol fixtures and a local demonstration, not a WebDAV client or production sync service.

## Validate and connect

1. Run protocol fixtures and boundary tests for versions, fields, UTF-8, ranges, request correlation, and error handling. Schema checks alone do not establish compatibility.
2. Test sync against an isolated directory and test vault, covering creation, conditional replacement, conflicts, and cancellation. Do not test against an existing production vault.
3. Compile your program, manually select it in Ion, verify its source, explicitly trust it, and test capabilities.
4. Enable highlighting explicitly. Sync also requires separate destination configuration, testing, and selection before enabling or confirming a join.
5. Validate architectures, signing, notarization, and licensing for distribution. Intel build support is not evidence of Intel runtime acceptance.

Sync extensions can also use the protocol's supported signed app-wrapper format, still containing a standalone Mach-O helper. Arbitrary macOS applications cannot be selected as sync plugins. Highlighting settings select a standalone executable.

[Back to installation and usage](/docs/extensions)
