#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
exec python3 "$root/ion-core/scripts/package-webdav.py" --platform apple --output "$root/macos/build/WebDAV" "$@"
