# P0 compatibility and contract probes

The P0 contract probe checks the ABI and parser assumptions using the frozen observations.
The historical Swift and C# comparison harness was retired before the first release.
Current target, revision and ETag regressions run with `zig test ion-core/webdav_value_tests.zig`.

Prerequisites: Zig 0.17.x (matching the terminal core; validated with 0.17.1), the macOS Swift toolchain, a C compiler, CMake and
checksum-verified libxml2 2.15.4.

Obtain libxml2 from the URL and SHA-256 in the [contract](../../../docs/webdav-shared-core-contract-v1.md).
The following variables must point to that extracted source and a disposable build directory:

```sh
cmake -S "$ION_DAV_XML_SOURCE" -B "$ION_DAV_XML_BUILD" \
  -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release \
  -DLIBXML2_WITH_PROGRAMS=OFF -DLIBXML2_WITH_TESTS=OFF \
  -DLIBXML2_WITH_PYTHON=OFF -DLIBXML2_WITH_ICONV=OFF \
  -DLIBXML2_WITH_ISO8859X=OFF -DLIBXML2_WITH_CATALOG=OFF \
  -DLIBXML2_WITH_MODULES=OFF -DLIBXML2_WITH_HTML=OFF \
  -DLIBXML2_WITH_VALID=OFF -DLIBXML2_WITH_XINCLUDE=OFF \
  -DLIBXML2_WITH_XPATH=OFF -DLIBXML2_WITH_OUTPUT=OFF \
  -DLIBXML2_WITH_SAX1=OFF
cmake --build "$ION_DAV_XML_BUILD" -j 4
python3 test/webdav/check-p0-contract.py \
  --xml-source "$ION_DAV_XML_SOURCE" --xml-build "$ION_DAV_XML_BUILD" \
  --report /tmp/ion-p0-contract.json
```

The contract runner compiles C and C++ ABI declarations for eight targets, imports
the header from Swift, validates migration/trace fixture invariants, and runs
12 parser feasibility checks. Its parser smoke does not validate DAV href or
collection semantics; all 20 collection vectors must run against P1 production
code later. C# on macOS is not Windows OS acceptance. No cloud account is used.
