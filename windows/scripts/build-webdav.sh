#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
python3 "$root/ion-core/scripts/package-webdav.py" --platform windows --output "$root/windows/artifacts/webdav" "$@"
for arch in arm64 x64; do
    mkdir -p "$root/windows/artifacts/$arch/bin"
    cp "$root/windows/artifacts/webdav/windows-$arch/ion-webdav.dll" "$root/windows/artifacts/$arch/bin/"
    cp "$root/windows/artifacts/webdav/windows-$arch/IonDAV-XML-COPYRIGHT.txt" "$root/windows/artifacts/$arch/bin/"
done
