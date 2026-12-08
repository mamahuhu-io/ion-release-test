#!/bin/bash
# Cross-build Windows native payloads on a disposable GitHub-hosted Ubuntu runner.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${GITHUB_PATH:?}" "${GITHUB_ENV:?}"
[[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]] || { echo 'An x86_64 Linux runner is required' >&2; exit 1; }
sudo apt-get update
sudo apt-get install --yes cmake ninja-build make perl patch python3
python3 -c 'import sys; assert sys.version_info >= (3, 12), "Python 3.12+ is required"'
core_hash=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
legacy_hash=02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239
install_zig() {
    local version="$1" checksum="$2" destination="$3"
    local archive="$RUNNER_TEMP/ion-zig-$version.tar.xz"
    curl --fail --location --retry 3 --connect-timeout 30 --max-time 600 \
        --output "$archive" "https://ziglang.org/download/$version/zig-x86_64-linux-$version.tar.xz"
    printf '%s  %s\n' "$checksum" "$archive" | sha256sum --check
    mkdir "$destination"
    tar -xJf "$archive" --strip-components=1 -C "$destination"
    "$destination/zig" version
}
install_zig 0.17.1 "$core_hash" "$RUNNER_TEMP/ion-zig-core"
install_zig 0.15.2 "$legacy_hash" "$RUNNER_TEMP/ion-zig-legacy"
bash .github/scripts/prepare-zig-dependencies.sh "$RUNNER_TEMP/ion-zig-core/zig"
printf 'ION_CORE_ZIG=%s\n' "$RUNNER_TEMP/ion-zig-core/zig" >> "$GITHUB_ENV"
printf 'ION_LEGACY_ZIG=%s\n' "$RUNNER_TEMP/ion-zig-legacy/zig" >> "$GITHUB_ENV"
# SSH uses the legacy compiler; build-native.sh selects the core compiler explicitly.
printf '%s\n' "$RUNNER_TEMP/ion-zig-legacy" >> "$GITHUB_PATH"
