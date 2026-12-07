# Ion Highlighter Protocol v1

Engine-independent protocol fixtures and a minimal third-party Swift example.
The macOS host validates fixtures in `macos/Tests/SFTPHighlighterTests.swift`;
production parsing is in `macos/Sources/Features/SSH/SFTPHighlighterProtocol.swift`.
The example demonstrates the protocol and is not a general syntax engine.

## Process interface

The host starts the selected executable for one operation:

- `--ion-highlighter-info`: write one capability JSON object and exit.
- `--ion-highlighter-request`: read one request JSON object from stdin until EOF,
  write one response JSON object to stdout and exit.

Stdout must contain only the protocol response. Do not log document text,
credentials or request payloads to stderr. The host enforces executable trust,
process lifetime, output bounds and strict JSON validation. A self-reported
extension ID or name is not proof of publisher identity. Custom examples must
use their own ID rather than the reserved official Ion identifier in fixtures.

## Capabilities

The root fields are exactly `protocol`, `extension_id`, `name`, `version`,
`languages`, `roles`, and `limits`; `protocol` is the integer `1`.
Each language declares `id`, `name`, `extensions` (without leading dots),
`filenames` (base names only), and the boolean `content_detection`.
`auto` is reserved for host language selection, not a concrete language ID.

Limits are positive integers with these host ceilings:

| Field            | Maximum                |
| ---------------- | ---------------------- |
| `text_bytes`     | 524288 (512 KiB UTF-8) |
| `request_bytes`  | 4194304 (4 MiB JSON)   |
| `response_bytes` | 8388608 (8 MiB JSON)   |
| `spans`          | 40000                  |
| `budget_ms`      | 500                    |

An engine may advertise smaller limits. Capability output itself is bounded to
256 KiB. IDs use ASCII letters, digits, hyphens, periods and underscores; see
the production parser for exact string/array limits. Unknown or duplicate JSON
fields, trailing JSON, incorrect types and unsupported protocol versions fail.

## Request

[The request fixture](fixtures/valid/request.json) contains exactly `protocol`,
`id`, `operation`, `language`, `filename`, `text`, and `budget_ms`.
`operation` is `highlight`; `language` is `auto` or an advertised language ID.
`filename` is a base name, not an absolute or remote path. Text is the host's
normalized snapshot, uses LF line endings, and is bounded by UTF-8 byte size.
The extension must work on the supplied text instead of reading the file itself.

## Response and UTF-8 offsets

[The response fixture](fixtures/valid/response.json) contains exactly `protocol`,
`id`, `status`, `language`, and `spans`. Echo the request ID. Successful responses
use `status: "ok"` and an advertised concrete language consistent with the
request. `auto` requests may select any advertised language.

Every span has exactly `start`, `end`, and `role`. Offsets are zero-based UTF-8
bytes into the entire request text, with an exclusive `end`: `0 <= start < end
<= text.utf8.count`. Spans must be ordered, non-overlapping, and aligned to
Unicode scalar boundaries. UTF-16 offsets, grapheme counts and line-relative
positions are not valid wire offsets. The host converts accepted spans into
its native text representation.

The host styles `keyword`, `string`, `number`, `comment`, `property`, `function`,
`type`, and `tag`; it ignores structurally valid unknown roles. Extensions return
semantic roles, not RGB values, HTML, scripts or executable actions.

Fallback statuses are `unsupported_language`, `too_large`, `budget_exceeded`,
and `error`. They must return an empty `spans` array, never partial highlighting.
`language` must still be present and may be `null` when no language was selected.
Invalid output or process failure leaves plain text available in the host.

## Examples and fixtures

- [Capability fixture](fixtures/valid/info.json): protocol-shape example; its
  version/language set is not a statement of the currently shipped engine.
- [Fallback fixture](fixtures/valid/fallback.json).
- `fixtures/invalid/`: boundary, type, duplicate/unknown field, order and overlap cases.
- [Minimal custom example](examples/minimal.swift): standalone comment demo.
- [Maintained optional engine](../text-highlighter/README.md): packaging and usage.

Keep the Chinese/emoji fixtures: they verify UTF-8 boundaries and must not be
translated into ASCII-only test data.
