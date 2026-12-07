# Native Transfer and Packaging Checks

Production entry points: `ion-core/scripts/package-webdav.py`, `macos/scripts/build-webdav.sh`, and `windows/scripts/build-webdav.sh`. Test code references the real Swift/C# sources in reverse; production code does not depend on this directory.

Run from the repository root (`DOTNET` is your local .NET 10 SDK executable; adjust path arguments for your machine):

```sh
python3 ion-core/scripts/package-webdav.py --cache /tmp/ion-dav-cache --output /tmp/ion-dav-package
swiftc -O -swift-version 5 -D ION_DAV_TESTING -F /tmp/ion-dav-package/macos -framework IonDAV -Xlinker -rpath -Xlinker /tmp/ion-dav-package/macos macos/Sources/Features/SSH/WebDAV/*.swift test/webdav/native/NetworkChecks.swift -o /tmp/ion-dav-network
DOTNET build test/webdav/native/NetworkChecks.csproj
python3 test/webdav/check-p2-network.py --swift /tmp/ion-dav-network --dotnet DOTNET --library /tmp/ion-dav-package/macos/IonDAV.framework/IonDAV --report /tmp/ion-dav-network.json
```

The test server uses a temporary one-day localhost certificate. The Swift test executable's `ION_DAV_TESTING` compile branch sets a certificate anchor for localhost only and still performs system hostname and certificate validation; release builds must not define the flag. The C# test handler sets a custom root only inside the test project. The system trust store is not modified, and the production default constructor accepts no custom certificate.

The real HTTPS scenarios cover the protocol traces plus redirects, Content-Length overflow, chunked overflow, 401 challenge, compressed responses, cancellation, duplicate ETags, and untrusted or hostname-mismatched certificates. The response-loss scenario needs a real 30-second request-deadline wait, so the full run takes about a minute or more. The server asserts authentication, identity, path, method, body, conditional headers, and total request count; the optional GET/404 for a successful MOVE source path is omitted as well.

Run `--benchmark` with the same native networking program. Repeat 64 KiB, 1 MiB, and 32 MiB 20 times each, with exactly four requests per run. `--memory` runs a single 32 MiB fetch in a separate process; do not present the peak of an entire multi-run process as single-operation incremental memory or a phone budget.

iOS simulator: compile the same program with the matching SDK and `arm64-apple-ios16.0-simulator`, linking `simulator/IonDAV.framework`; pass `--simulator <booted UUID>`. The test runs through `simctl spawn` and reports the test process's own `getrusage(RUSAGE_SELF)` peak and per-operation Mach RSS; an external time RSS belongs to the launcher and is not used as simulator app memory. Physical-device signing, app integration, and real-service checks are separate steps.

`xml-memory.c` links the trimmed static XML library and the real `xml_bridge.c` independently, and installs allocation tracking only in the test process. It records peaks for collection samples and near-limit inputs, and requires live=0 after `xmlCleanupParser`; the production library installs no global memory hook.

Lifecycle regression: replace the entry point in the Swift compile command with `LifecycleChecks.swift` (no test CA compile flag needed) and run the binary; pass `--lifecycle` to the C# harness. Both ends perform 100 pre-cancelled operations, and Swift also checks session teardown for invalid targets. The performance program additionally reports live malloc/managed memory; C# forces GC only at test end as a diagnostic, and production code never forces GC. `--language swift --size 33554432 --benchmark` reruns the Apple large-object sequence alone; add `--repeat 60 --rss-budget-mib 192` for the long-term memory threshold, and add `--chunked-benchmark` to cover unknown-length responses.

Package check: `python3 test/webdav/check-p2-package.py /tmp/ion-dav-package --llvm-readobj /path/to/llvm-readobj --report /tmp/ion-dav-package.json`. Windows execution and app publish still require a Windows environment and cannot be replaced by export-table checks.

Windows without an SDK: first run `dotnet publish test/webdav/native/NetworkChecks.csproj -r win-arm64 --self-contained true -o <output directory>` (use win-x64 for x64) to produce the test program. Copy the repository's `test/webdav/check-p2-network.py`, `check-p1-runtime.py`, and `ion-core/tests/webdav/operation-traces-v1.json` into the check directory under the same relative paths, then bring the matching DLL and test program. Windows needs the Python 3 standard library; `--certificate-directory` can supply a one-day localhost certificate `cert.pem/key.pem/cert.der` for the test only, avoiding a dependency on guest OpenSSL.

```powershell
python test/webdav/check-p2-network.py --native-command C:/qa/arm64/NetworkChecks.exe --library C:/qa/arm64/ion-webdav.dll --certificate-directory C:/qa/certs --language csharp --report C:/qa/network-arm64.json
```

The same entry accepts `--benchmark --repeat 60 --size 33554432 --rss-budget-mib 192 --incremental-rss`, and test `--chunked-benchmark` separately; run the lifecycle separately with `NetworkChecks.exe --lifecycle`. Windows compares the process's peak working set `PeakWorkingSet64` against `WorkingSet64` before the first operation, per the contract, and the report keeps both raw readings. The stress test connects only to IPv4 loopback; HTTPS still uses localhost as the hostname and validates the test certificate.

### Native rotation, conflicts, and retained lock recovery

Run `python3 test/webdav/check-p6-recovery.py` for the offline safety cases. For the live matrix, provision an isolated Apache `mod_dav_fs` HTTPS directory with `FileETag Digest`, Basic auth for the synthetic account `user:test-only`, and PROPFIND visibility from that directory to the server root. Use an ephemeral certificate with the proxy listen IP in its SAN. The matrix creates a random child directory and checks cleanup; never point it at a real vault.

Build the native runners above and publish the Windows test runner for each guest architecture with the matching IonDAV DLL. The SSH adapter expects these in the guest's `%TEMP%\ion-p6-recovery\{arm64,x64}`, with the test CA as `%TEMP%\ion-p6-recovery\cert.der`. Reuse a host-key-verified SSH control socket. Build the dedicated iPhone validation app as in [the iOS integration harness](../../macos/ios-webdav-integration.py) with both `ION_CLOUD_VALIDATION` and `ION_DAV_TESTING`, verify its signature, and install only the disposable `io.mamahuhu.ion.ios.cloud-validation` bundle. Copy the DER CA into its Documents as `ion-webdav-test-root.der`; uninstall the bundle afterward. These test builds do not change device trust stores.

```sh
python3 test/webdav/check-p6-matrix.py \
  --apache https://localhost:58721/dav/ --listen "$LAN_IP" --port 58722 \
  --ca "$TEST_CERT" --key "$TEST_KEY" --report "$REPORT" \
  --client "macOS=python3 test/webdav/p6-native-driver.py mac --host $LAN_IP --cert $TEST_DER $SWIFT_RUNNER" \
  --client "Windows-arm64=python3 test/webdav/p6-native-driver.py windows --socket $SSH_SOCKET --guest $GUEST arm64" \
  --client "iPhone=python3 test/webdav/p6-native-driver.py iphone --device $UDID"
```

A fourth `--client Windows-x64=...` rotates the x64 Windows process as well; record whether it is emulated. Each adapter passes one request and its response as JSON using stdin/stdout. The proxy forwards DAV operations to Apache, holds selected vault PUTs for the overlap check, and truncates selected responses only after Apache commits. The matrix checks exact ciphertext/revision, retained locks, refusal of a mismatched diagnosis, verified unlock, and successful resumed writes. It tests native transport with synthetic payloads, independent of the application record merge or release UI.
