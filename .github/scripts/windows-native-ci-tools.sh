#!/bin/bash
# Cross-build Windows native payloads on a disposable GitHub-hosted macOS runner.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${GITHUB_PATH:?}" "${GITHUB_ENV:?}"
export HOMEBREW_NO_AUTO_UPDATE=1
brew install cmake python@3.12
printf '%s\n' "$(brew --prefix python@3.12)/libexec/bin" >> "$GITHUB_PATH"
case "$(uname -m)" in
    arm64)
        zig_arch=aarch64
        core_hash=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d
        legacy_hash=3cc2bab367e185cdfb27501c4b30b1b0653c28d9f73df8dc91488e66ece5fa6b
        ;;
    x86_64)
        zig_arch=x86_64
        core_hash=9af07b20319fbd0c92ee46ad23e81d6a782b1aaea2cfb8dcbff35f1d2c7ddbb7
        legacy_hash=375b6909fc1495d16fc2c7db9538f707456bfc3373b14ee83fdd3e22b3d43f7f
        ;;
    *) echo 'Unsupported runner architecture' >&2; exit 1 ;;
esac
install_zig() {
    local version="$1" checksum="$2" destination="$3"
    local archive="$RUNNER_TEMP/ion-zig-$version.tar.xz"
    curl --fail --location --retry 3 --connect-timeout 30 --max-time 600 \
        --output "$archive" "https://ziglang.org/download/$version/zig-$zig_arch-macos-$version.tar.xz"
    printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 --check
    mkdir "$destination"
    tar -xJf "$archive" --strip-components=1 -C "$destination"
    "$destination/zig" version
}
install_zig 0.17.1 "$core_hash" "$RUNNER_TEMP/ion-zig-core"
install_zig 0.15.2 "$legacy_hash" "$RUNNER_TEMP/ion-zig-legacy"
printf 'ION_CORE_ZIG=%s\n' "$RUNNER_TEMP/ion-zig-core/zig" >> "$GITHUB_ENV"
printf 'ION_LEGACY_ZIG=%s\n' "$RUNNER_TEMP/ion-zig-legacy/zig" >> "$GITHUB_ENV"
# SSH uses the legacy compiler; build-native.sh selects the core compiler explicitly.
printf '%s\n' "$RUNNER_TEMP/ion-zig-legacy" >> "$GITHUB_PATH"
