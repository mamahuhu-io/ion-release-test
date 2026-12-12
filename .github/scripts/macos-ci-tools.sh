#!/bin/bash
# Bootstrap the GitHub-hosted macOS release job. No signing credentials are used here.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${GITHUB_PATH:?}" "${GITHUB_ENV:?}"
printf 'ZIG_GLOBAL_CACHE_DIR=%s\n' "$RUNNER_TEMP/ion-zig-cache" >> "$GITHUB_ENV"
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS is required' >&2; exit 1; }
xcode_version="${ION_XCODE_VERSION:-26.6}"
[[ "$xcode_version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo 'Invalid Xcode version' >&2; exit 1; }
xcode_app="/Applications/Xcode_${xcode_version}.app/Contents/Developer"
[[ -d "$xcode_app" ]] || { echo "Requested Xcode is not installed: $xcode_version" >&2; exit 1; }
sudo xcode-select --switch "$xcode_app"
export DEVELOPER_DIR="$xcode_app"
printf 'DEVELOPER_DIR=%s\n' "$xcode_app" >> "$GITHUB_ENV"
xcodebuild -version
if ! xcrun metal --version; then
    xcodebuild -downloadComponent MetalToolchain
    xcrun metal --version
fi
export HOMEBREW_NO_AUTO_UPDATE=1
# Keep the runner's installed tools instead of upgrading their entire dependency
# trees, which can trigger lengthy source builds on Intel runners.
missing_formulae=()
for formula in nushell cmake gettext openssl@3 pandoc; do
    if ! brew list --versions "$formula" >/dev/null 2>&1; then
        missing_formulae+=("$formula")
    fi
done
if (( ${#missing_formulae[@]} > 0 )); then
    brew install "${missing_formulae[@]}"
fi
printf '%s\n' "$(brew --prefix openssl@3)/bin" >> "$GITHUB_PATH"
printf '%s\n' "$(brew --prefix gettext)/bin" >> "$GITHUB_PATH"
if command -v python3.12 >/dev/null; then
    python_bin="$(command -v python3.12)"
else
    brew install python@3.12
    python_bin="$(brew --prefix python@3.12)/bin/python3.12"
fi
"$python_bin" --version
"$python_bin" -m venv "$RUNNER_TEMP/ion-release-python"
"$RUNNER_TEMP/ion-release-python/bin/python3" -m pip --isolated install --index-url https://pypi.org/simple --disable-pip-version-check 'cryptography==51.0.1'
printf '%s\n' "$RUNNER_TEMP/ion-release-python/bin" >> "$GITHUB_PATH"
case "$(uname -m)" in
    arm64) zig_arch=aarch64; zig_hash=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d ;;
    x86_64) zig_arch=x86_64; zig_hash=9af07b20319fbd0c92ee46ad23e81d6a782b1aaea2cfb8dcbff35f1d2c7ddbb7 ;;
    *) echo 'Unsupported runner architecture' >&2; exit 1 ;;
esac
archive="$RUNNER_TEMP/ion-zig.tar.xz"
curl --fail --location --retry 3 --connect-timeout 30 --max-time 600 --output "$archive" "https://ziglang.org/download/0.17.1/zig-$zig_arch-macos-0.17.1.tar.xz"
printf '%s  %s\n' "$zig_hash" "$archive" | shasum -a 256 --check
mkdir "$RUNNER_TEMP/ion-zig"
tar -xJf "$archive" --strip-components=1 -C "$RUNNER_TEMP/ion-zig"
printf '%s\n' "$RUNNER_TEMP/ion-zig" >> "$GITHUB_PATH"
printf 'ION_GHOSTTY_ZIG=%s\n' "$RUNNER_TEMP/ion-zig/zig" >> "$GITHUB_ENV"
"$RUNNER_TEMP/ion-zig/zig" version
bash .github/scripts/prepare-zig-dependencies.sh "$RUNNER_TEMP/ion-zig/zig"
nu --version
cmake --version
"$RUNNER_TEMP/ion-release-python/bin/python3" -m pip freeze
