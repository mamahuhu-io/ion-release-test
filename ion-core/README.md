# Ion Product Rules Core

`src/policy.zig` is a shared product-rule module: it validates group references and jump-host dependency graphs, with no terminal, file, credential, or network calls. `include/ion_product.h` defines a narrow v1 ABI that takes secret-free UTF-8 projections and returns fixed error names. This projection is not a vault format; platform adapters still own Unicode character classification, passwords, and native services.

```sh
zig test ion-core/src/policy.zig
```

The Windows build entry `windows/scripts/build-native.sh` produces `ion-product-core.dll` for both architectures. Windows calls the rules; Apple keeps its existing implementation and cross-checks it with vectors generated from the same source. Android calls the same ABI through its JNI bridge in `android/terminal/src/main/cpp/dav.cpp`.

`src/sync.zig` provides selection of stable pending revisions and three-way merge (including delete/edit conflicts, unknown write ancestors, and explicit selection). `ion_product_sync_stage` / `ion_product_sync_merge` form the v1 metadata ABI: they accept only UUIDs and SHA-256 body/previous fingerprints and return revision-source decisions; raw records, passwords, AEAD, files, and network never enter the core. The limit is 50000 entries / 64 MiB of metadata, and output is allocated without crossing the ABI. Windows calls these through `SSHSyncRules` and Android through JNI; Apple keeps its existing Swift implementation and compares it against the same vectors generated from the actual source. Windows model serialization and cloud-allowlist projection adaptation remain in the C# codec, with no second merge-decision algorithm.

## WebDAV Protocol Core

The shared core implements target and revision validation, restricted XML parsing, probe/fetch/save, conditional PUT/MOVE, exclusive write locks, cleanup, and a cancellation state machine in `src/webdav/`; `runtime.zig` exports the seven C ABI v2 functions from `include/ion_webdav.h`. The core handles target information and opaque ciphertext; it does not receive passwords, vault keys, or plaintext records, and performs no network or file operations. macOS, Windows, iOS and Android use the shared core with native networking adapters. See the [retained lock diagnosis and recovery guide](../docs/webdav-lock-recovery.md).

```sh
# Target, revision number, and ETag regression tests that do not depend on XML
zig test ion-core/webdav_value_tests.zig
python3 test/webdav/check-etag-compatibility.py

# macOS host shared library, pinned to libxml2 2.15.4 with hidden dependency symbols
python3 ion-core/scripts/build-webdav.py --output /tmp/libiondav.dylib --test --check-targets
python3 test/webdav/check-p1-runtime.py /tmp/libiondav.dylib
```

The build needs Zig 0.17.x (matching the terminal core; validated with 0.17.1), Python 3, CMake, and a host C toolchain, and downloads the XML sources after checksum verification on first use; the cache defaults to `.zig-cache/ion-webdav`. Production modules do not reference `test/`; `--test` explicitly runs the standalone test root. `--check-targets` compiles the runtime code objects for eight targets; it is not a fully linked cross-platform library. The build also generates a JSON manifest and upstream COPYRIGHT; signed frameworks, Windows DLLs, and their complete license packaging are covered by the packaging step below.

The host generates a unique non-zero 32-byte secure random nonce per operation and calls the same handle serially; `next` returns a request in the caller's buffer, and `supply` hands back the response after native networking. Authentication, redirect rejection, streaming response limits, operation lifetime, and native transactions remain the host's responsibility. A valid ETag does not mean the server has passed a conditional-write probe.

See the [v1 contract](../docs/webdav-shared-core-contract-v1.md).

Platform library packaging: `python3 ion-core/scripts/package-webdav.py --output /tmp/ion-dav-package`.
This produces an Apple XCFramework with isolated XML and Windows ARM64/x64 DLLs; it uses local ad-hoc signing by default,
and `--sign` specifies an Apple identity. The Windows app build deploys the DLL and copyright files through the platform script.
Native networking, credential, and lifetime code still live in each platform directory; Android uses the same C ABI through JNI; its NDK build and APK packaging live in `android/`.
