# WebDAV Tests

The shared protocol implementation is `ion-core/src/webdav/`; frozen public
vectors are `ion-core/tests/webdav/`. Platform adapters remain in their production
Swift and C# modules. This directory contains checks of those real interfaces,
not a second WebDAV product implementation.

| Entry                                                               | What it validates                                                                                                          |
| ------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `check-etag-compatibility.py`                                       | Target/revision/ETag compatibility using public vectors                                                                    |
| [Contract and ABI checks](p0/README.md)                             | Current C/C++/Swift header compatibility and minimal XML parser assumptions; stage name retained for fixture compatibility |
| `check-p1-runtime.py`                                               | Production shared-library operations against frozen HTTP traces                                                            |
| [Native transport and package runbook](native/README.md)            | Real Swift/C# adapters, package exports, cancellation and XML memory behavior                                              |
| `check-p6-service.py`, `check-p6-matrix.py`, `check-p6-recovery.py` | Explicitly configured isolated service, conditional-write matrix and lock recovery                                         |
| `p6-native-driver.py`                                               | Drives current native test binaries for controlled real-service cases                                                      |
| `fixtures/server.py`                                                | Local controlled HTTP/HTTPS fixture, not a production server                                                               |

Review each Python entry's required inputs before running it. Shared
value tests can run independently with the matching Zig compiler:

```sh
zig test ion-core/webdav_value_tests.zig
```

Native/runtime suites require the production library and the verified libxml2
source/build described in [the shared contract](../../docs/webdav-shared-core-contract-v1.md).
Keep temporary certificates, service data, logs and build outputs local. A local
fixture result does not establish acceptance of a real user's cloud provider or
physical device. See the [native UI runbook](../macos/p6-ui/README.md) for the
cross-platform application workflow.
