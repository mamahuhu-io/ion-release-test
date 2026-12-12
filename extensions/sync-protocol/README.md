# Ion vault sync extension protocol v1

Applies to custom executable vault-sync providers on macOS. The host implements
protocol framing, executable trust, credential storage and target setup/join/
recovery/switching UI. A provider still needs real-server and release acceptance.
The included local fixture is a test transport, not a cloud backup service.

Ion's built-in HTTPS WebDAV transport uses the shared runtime on macOS, Windows,
iOS and Android; it does not require installing a separate executable. This
protocol describes the macOS custom-provider boundary. See the
[built-in WebDAV contract](../../docs/webdav-shared-core-contract-v1.md).

The schema's `$id` is a logical identifier, not a hosted schema download endpoint.
Use the local [JSON Schema](vault-sync-v1.schema.json) and [fixtures](fixtures).

## Responsibilities

Ion encrypts, decrypts, validates, merges and resolves business conflicts. An
extension transports opaque ciphertext and implements conditional create/replace.
It never receives the vault password, recovery key, data key or decrypted SSH
connections. Service credentials are distinct and may be sent to the configured
extension through stdin. A normal executable has user permissions: the loader
does not provide a system sandbox or protect the host from arbitrary malicious code.

Any language may implement the protocol. The macOS loader currently accepts a
standalone Mach-O executable (including universal binaries), not a shell command,
script or dynamic library. Package any required runtime appropriately;
do not assume Ion installs Python, Node or other interpreters.

A signed app wrapper may also be selected for distribution with stapled notarization.
Its Info.plist must contain `CFBundlePackageType=APPL` and `IonSyncExecutable=Contents/Helpers/<name>`
where the helper name matches `[A-Za-z0-9_.-]{1,128}`. The helper is a standalone Mach-O
speaking this same protocol; Ion never starts the wrapper's main application.
The complete wrapper must pass strict nested signature validation and contain no
symlinks, at most 1024 entries and at most 64 MiB of files; Info.plist is limited to
16 KiB. This intentionally narrow format does not accept arbitrary framework-rich apps.
Official status requires **both** the official wrapper identifier (`io.mamahuhu.ion.sync.webdav.app`)
and helper identifier (`io.mamahuhu.ion.sync.webdav`) under the configured Developer ID team.
Custom signed wrappers and custom standalone programs retain explicit trust requirements;
they cannot claim the reserved official provider. Ion checks the selected wrapper's
Gatekeeper policy when quarantined, caches only the sealed helper, and rechecks both
the original wrapper and cached helper before execution. Moving, replacing or tampering
with either invalidates trust. It never removes quarantine or weakens Gatekeeper.

## Invocation and framing

- `program --ion-sync-info`: output exactly one capability JSON object, then exit.
  The command must not connect to a server or require credentials.
- `program --ion-sync-request`: read one JSON object from stdin until EOF, output
  exactly one response object, then exit. Inputs are not newline-delimited.
- stdout is exclusively protocol data; no banners or progress messages. stderr
  is bounded diagnostic output, discarded by the host and never surfaced verbatim.
  Do not write credentials, URLs containing secrets, plaintext or ciphertext to logs.
- Exit 0 plus a complete, valid response is required for success. An error response
  also exits 0. Nonzero exit, absent response or malformed output is an operation
  failure. A failed save may already have committed; Ion keeps pending revisions.
- Echo the request's `id` exactly. Each request uses a new UUID, including retries.
  Unsupported versions/fields, duplicate keys, invalid UTF-8, multiple JSON objects,
  fractions/exponents in integer fields, invalid enums and noncanonical Base64 fail.

The capability object declares `protocol: "ion-vault-sync"`, `version: 1`, stable
`provider_id`, display `name`, `extension_version`, `configuration: "webdav-v1"`,
authentication methods (`none` or `password`), all three operations (`probe`,
`fetch`, `save`), and true `conditional_create` / `conditional_replace` flags.
Declarations describe the program contract, not proof that a configured server
implements conditional writes; the provider must verify those against the real service.

`icloud-v1` is reserved for Ion's built-in backend.
`io.mamahuhu.ion.sync.webdav` is reserved for the official WebDAV executable.
Self-reported provider metadata does not establish publisher identity. The official
identity requires the matching Apple Developer ID signature and Ion team requirement.
Custom providers should use their own stable ID, e.g. `example.local-sync`.

## Requests

All requests contain `protocol`, `version`, `id`, `operation`, `target`,
`credentials`, `data` and `condition`. Required nullable fields must be present.

`target` contains exactly:

| Key              | Meaning                                                       |
| ---------------- | ------------------------------------------------------------- |
| `profile_id`     | Local target UUID; not a server-side user ID                  |
| `provider_id`    | The verified executable's provider ID                         |
| `endpoint`       | HTTPS URL, no userinfo, query or fragment                     |
| `username`       | Service account name; may be empty for `none` authentication  |
| `directory`      | Absolute remote directory beginning with `/`                  |
| `namespace`      | `development` or `production`; never share their sync objects |
| `authentication` | `none` or `password`, supported by the capability document    |

This first protocol revision uses a fixed configuration shape; it does not support
plugin-generated UI or arbitrary executable configuration scripts. Future Git or
other transports may require an explicitly negotiated configuration/protocol revision.

`credentials` is null for `none`, otherwise `{"password":"..."}`. Never infer the
vault password from it. The host's local target configuration stores no passwords.
The macOS host stores confirmed service credentials separately in Keychain.
Its target setup UI reads/writes them through `SSHSyncCredentialStore`; the
selected provider receives only credentials authorized for the current request.

- `probe`: `data` and `condition` are null. A real transport must test safe
  conditional writes using disposable objects in the configured directory,
  report whether both conditions work, and never touch existing vault objects.
  The user must explicitly initiate server testing; choosing/trusting a program
  only runs its capability command.
- `fetch`: `data` and `condition` are null. Fetch one complete sync object and the
  version for that same object/response. Report absence only when the object is
  actually absent; distinguish authentication, missing parent and other errors.
- `save`: `data` is nonempty Base64 ciphertext. `condition` is either
  `{"mode":"create","revision":null}` or
  `{"mode":"replace","revision":"<Base64 opaque revision>"}`.
  Conditions are mandatory. Create must not overwrite an existing object; replace
  must atomically fail if the version changed. Never use an unconditional fallback.

## Responses

Every response contains `protocol`, `version`, `id`, `status` and exactly one of
`result` or `error`.

`status: "ok"` results depend on the requested operation:

- probe: `{"conditional_create":true,"conditional_replace":true}`.
- fetch absent: `{"exists":false,"data":null,"revision":null}`.
- fetch present: `{"exists":true,"data":"<Base64>","revision":"<Base64>"}`.
- save: `{"revision":"<Base64 committed revision>"}`. The host validates this
  acknowledgement but still fetches a fresh version before subsequent writes.

`status: "error"` contains `{"code":"...","retry_after":null}` or a retry delay
in integer seconds from 1 to 86400. Supported codes: `offline`, `authentication`,
`target_changed`, `remote_changed`, `quota`, `rate_limited`, `service_unavailable`,
`timeout`, `permission`, `invalid`, `unsupported`, `unsafe_create`, `unsafe_replace`,
`unsafe_conditions`. The last three identify failed server-side conditional-write
protection; they block sync and use fixed host-owned explanations. They require
a host that recognizes these codes. Older hosts
reject unknown codes safely as incompatible data. No arbitrary error text is accepted.

Return `remote_changed` for conditional write conflicts, including a competing
first creation. Ion fetches and merges again; it does not resend an unconditional
write. For HTTP, use a strong ETag with If-Match for replacement and If-None-Match
`*` for creation. Compute-and-compare client hashes cannot implement server-side CAS.

## Limits and lifecycle

| Resource                | Host limit                      |
| ----------------------- | ------------------------------- |
| Executable              | 64 MiB                          |
| Capability stdout       | 256 KiB / 10 seconds            |
| Request / response JSON | 64 MiB each, bounded during I/O |
| Raw ciphertext          | 32 MiB                          |
| Raw revision            | 64 KiB, nonempty                |
| stderr                  | 64 KiB, discarded               |
| Operation process time  | 120 seconds                     |
| Termination grace       | up to 2 seconds, then SIGKILL   |

The host rejects invalid Base64, booleans masquerading as integers, duplicate keys,
excessive nesting/collections and out-of-range values before using responses.
JSON Schema alone does not enforce duplicate keys, integer lexical spelling,
canonical Base64, UTF-8 byte-length limits, request correlation or all URL semantics;
the host's additional validation is authoritative.

Requests run from a private temporary directory with a minimal environment, not
the terminal environment. No SSH agent socket, inherited cloud tokens or proxy
environment variables are intentionally forwarded. This is environment hygiene,
not a security sandbox. The direct child is terminated/reaped on cancellation,
timeout or pipe overflow; arbitrary descendants are not a promised process sandbox.

The host pins original/resolved paths, SHA-256 and native publisher verification,
runs a verified managed copy, and revalidates before/after operations. Updating,
moving or deleting the original executable requires re-verification. Downloaded
quarantined programs are assessed by macOS; Ion does not remove quarantine or
disable Gatekeeper. Registry/target changes invalidate in-flight results. Cancelling
a request cannot undo a save the server has already committed.

## Local example and validation

```sh
xcrun swiftc -swift-version 5 extensions/sync-protocol/examples/LocalFixture.swift \
  -o /tmp/ion-sync-fixture
/tmp/ion-sync-fixture --ion-sync-info
python3 extensions/sync-protocol/validate-fixtures.py
ION_TEST_FILTER='SSHSyncExtensionTests' python3 test/macos/sftp-unit-tests.py
```

The schema checker requires the development-only `jsonschema` Python package; it
is not shipped in Ion. Swift tests compile and invoke the fixture themselves.
The fixture implements locked local compare-and-save only in a pre-created,
direct `/tmp/ion-sync-example-*` directory and accepts only `https://fixture.invalid`.
It performs no network requests. The `mode` file controls adversarial test behavior;
this is intentionally a test fixture, not a production service implementation.

Current UI entry: SSH Host Manager → Personal SSH Vault → Manage Sync Extensions…
Select the compiled file, then explicitly confirm Trust and Verify. This only
checks capabilities and registers the executable. It does not enable an account,
change the active iCloud target. Use Personal SSH Vault → Sync Destination… to
configure and test a service, explicitly select it, then enable sync or preview
joining its existing vault. Selection by itself does not upload the vault.

## Shared JSON validation cases

`json-validation-cases.json` contains 17 small structural cases used for protocol parser compatibility tests. The strict sync profile uses depth 16, 1,024 nodes, 64 array entries, 16 fields per object and 128 UTF-8 bytes per key. The host highlighter separately retains depth 32, 200,000 nodes and 40,000 array entries; its business schema and byte limits remain independent. No runtime library is shared across the process boundary.
