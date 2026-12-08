#!/bin/bash
# Seed the existing pinned Aro package without depending on Codeberg Git availability.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
zig="${1:?Pass the Zig 0.17 compiler path}"
expected=aro-0.0.0-JSD1QtuBNwCASyBtNF3pqTl_W3oAJQGEVyFAtrBSE_Pa
archive="$root/pkg/translate-c/vendor/aro-d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b.tar.gz"
actual="$("$zig" fetch --pkg-dir "$root/zig-pkg" "$archive")"
[[ "$actual" == "$expected" ]] || { echo 'Pinned Aro package hash mismatch' >&2; exit 1; }
printf 'Verified pinned Zig package: %s\n' "$actual"
