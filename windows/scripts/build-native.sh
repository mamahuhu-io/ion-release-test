#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
core_zig="${ION_CORE_ZIG:-zig}"
legacy_zig="${ION_LEGACY_ZIG:-zig}"
if [[ "$("$core_zig" version)" != 0.17.* || "$("$legacy_zig" version)" != 0.15.2 ]]; then
    echo "Set ION_CORE_ZIG to Zig 0.17.x and ION_LEGACY_ZIG to Zig 0.15.2." >&2
    exit 1
fi
for arch in arm64 x64; do
 target=aarch64-windows-gnu
 [[ "$arch" != x64 ]] || target=x86_64-windows-gnu
 out="$root/windows/artifacts/$arch"
 mkdir -p "$out"
 "$core_zig" build windows-core -Dwindows-core-only=true -Dtarget="$target" -Dsimd=false -Doptimize=ReleaseSafe --prefix "$out" -j2 > "$out/core-build.log" 2>&1 || { cat "$out/core-build.log" >&2; exit 1; }
 "$legacy_zig" c++ -target "$target" -shared -O2 -std=c++17 -Wall -Wextra -Werror windows/Ion.NativeBridge/native/renderer.cpp -ld3d11 -ldxgi -ldxguid -ld2d1 -ldwrite -o "$out/bin/ion-windows-renderer.dll" > "$out/renderer-build.log" 2>&1
 "$legacy_zig" build-lib ion-core/src/policy.zig -dynamic -target "$target" -O ReleaseSafe -lc -femit-bin="$out/bin/ion-product-core.dll"
 echo "PASS $arch native libraries"
done

PATH="$(dirname "$(command -v "$core_zig")"):$PATH" "$root/windows/scripts/build-webdav.sh"
