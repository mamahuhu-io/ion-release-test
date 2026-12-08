#!/bin/bash
# GitHub-hosted Ubuntu toolchain; never receives signing credentials.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${GITHUB_PATH:?}" "${GITHUB_ENV:?}" "${JAVA_HOME_17_X64:?}"
[[ "$(uname -s)-$(uname -m)" == Linux-x86_64 ]] || { echo 'An x86_64 Linux runner is required' >&2; exit 1; }
export JAVA_HOME="$JAVA_HOME_17_X64"
export ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
: "${ANDROID_HOME:?GitHub-hosted Android SDK is required}"
manager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
test -x "$manager"
"$JAVA_HOME/bin/java" -version
# Capture sdkmanager's status, rather than yes's expected SIGPIPE exit.
set +o pipefail
yes | "$manager" --licenses > /dev/null
license_status="${PIPESTATUS[1]}"
set -o pipefail
test "$license_status" = 0
if [[ "${1:-}" == --validation-only ]]; then
    "$manager" 'build-tools;35.0.0'
else
    [[ $# == 0 ]] || { echo 'Unknown toolchain option' >&2; exit 1; }
    "$manager" 'platforms;android-36' 'build-tools;35.0.0' 'ndk;28.2.13676358' 'cmake;3.22.1'
    archive="$RUNNER_TEMP/ion-android-zig.tar.xz"
    curl --fail --location --retry 3 --connect-timeout 30 --max-time 600 \
        --output "$archive" https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz
    printf '%s  %s\n' 3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a "$archive" | sha256sum --check
    mkdir "$RUNNER_TEMP/ion-android-zig"
    tar -xJf "$archive" --strip-components=1 -C "$RUNNER_TEMP/ion-android-zig"
    "$RUNNER_TEMP/ion-android-zig/zig" version
    bash .github/scripts/prepare-zig-dependencies.sh "$RUNNER_TEMP/ion-android-zig/zig"
    printf '%s\n' "$RUNNER_TEMP/ion-android-zig" >> "$GITHUB_PATH"
fi
printf 'JAVA_HOME=%s\nANDROID_HOME=%s\n' "$JAVA_HOME" "$ANDROID_HOME" >> "$GITHUB_ENV"
printf '%s\n' "$JAVA_HOME/bin" >> "$GITHUB_PATH"
