# Windows SSH Pinned Dependencies

This directory pins the dependencies used by Windows SSH. It covers in-app SSH, authentication, jump hosts, and agent support; SFTP and release packaging are separate.

- libssh2 1.11.1, BSD-3-Clause, with 12 patches.
- OpenSSL 3.5.9, Apache-2.0; statically linked, with ASM, shared modules, engines, legacy provider, applications, and test builds disabled. Both Windows ARM64/x64 are cross-built with Zig 0.15.2.
- Source URLs, SHA-256, patch sources, and the SHA-256 of the applied content are in `ssh-dependencies.json`. Verify hashes after downloading the source packages; patches are read from this directory and are not fetched from remote HEAD at build time.
- Original licenses are kept in `libssh2-COPYING.txt` and `OpenSSL-LICENSE.txt`. The build copies the licenses and manifest to the output's `install/notices/`; any future distribution of the native bridge must include these notices.

Patches come from upstream libssh2 commits and distribution backports maintained by Homebrew. One context line in `CVE-2026-7598.patch` is adjusted to the 1.11.1 direct-allocation code, with the added bounds-check logic unchanged; the manifest records both the upstream original hash and the local backport hash. All patches apply with `--fuzz=0`, line-number offsets are allowed, and any failure aborts immediately. Other patches keep their downloaded content. The upstream patch for OSV-2025-90 also covers OSV-2025-92; the patch disabling legacy algorithms also covers OSV-2024-847. The patch list does not prove the absence of unknown vulnerabilities.

The build needs Python 3.12+, Perl, Make, CMake, Ninja, and Zig 0.15.2 on macOS/Linux; outputs and downloads stay in the gitignored `windows/artifacts/w3-deps/`. Existing generated directories are refused for overwrite; `--clean` only deletes and rebuilds the specified architecture's generated directory and does not delete the source-package cache.

```sh
python3.12 windows/scripts/build-ssh-native.py arm64
python3.12 windows/scripts/build-ssh-native.py x64
python3 test/windows/w3/build-ssh-smoke.py
```

On Windows, run `ssh-dependency-smoke.exe` for both architectures to verify actual loading, versions, and algorithm enumeration. x64 in an ARM64 VM is emulated. The offline probe makes no network connections, does not verify server identity, sends no credentials, and cannot replace a real SSH handshake and authentication.

The patches disable legacy algorithms such as MD5 MAC, DSA, 3DES, RC4, Blowfish, and CAST by default; compile options further disable RSA/SHA-1 signatures and AES-CBC; the library can still list some SHA-1 KEX/MAC algorithms. The SSH connection adapter must set a modern algorithm allowlist and verify the negotiation result, and must not silently downgrade after a failure. Do not treat "algorithms the library supports" as "algorithms the product allows". The Windows OpenSSH agent, encrypted private keys, keyboard-interactive, jump hosts, and SFTP each require separate validation.

Sources: [libssh2 releases](https://libssh2.org/), [upstream repository](https://github.com/libssh2/libssh2), [Homebrew patch list](https://github.com/Homebrew/homebrew-core/blob/HEAD/Formula/lib/libssh2.rb), [OpenSSL source](https://openssl-library.org/source/). The local hash manifest is authoritative for actual build content.

Run `python3 windows/scripts/build-ssh-bridge.py` to link the production `ion-windows-ssh.dll`.

Keepalive requests require a reply. The native bridge uses the fixed 1.11.1 internal `_libssh2_packet_ask` to consume SSH_MSG_REQUEST_SUCCESS/FAILURE (81/82), preventing reply packets from accumulating over long connections. The current single worker sends no other global requests; upgrading libssh2 or adding a global request requires re-checking the internal function ABI, packet ownership, and reply routing. Do not substitute a DLL from another version for this repository's pinned build. Windows OpenSSH agent message parsing and system-pipe adaptation live in `Ion.Platform/SSHAgent.cs`, not in libssh2's own Windows agent backend.
