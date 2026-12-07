#!/bin/bash
# Build signed universal Ion releases; uploading to Apple is explicit.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

usage() {
    cat <<'EOF'
Usage: dist/macos/build_release.sh --version X.Y.Z [options]

  --version X.Y.Z             Required app and Zig core version
  --notarize                  Upload the signed app to Apple and staple its ticket
  --dmg                       Also create a signed, notarized DMG; needs --notarize
  --keychain-profile NAME     notarytool credentials profile (required with --notarize)
  --provisioning-profile NAME Developer ID profile (default: io.mamahuhu.ion)
  --signing-identity NAME     Developer ID identity for notarization and DMG
  --derived-data-path PATH    Reusable Xcode/dependency cache
  --output-root PATH          Parent for a new, unique output directory
  --help                      Show this help

Environment:
  ION_APPLE_TEAM_ID          Apple Developer Team ID (required)
  ION_SIGNING_IDENTITY       Developer ID Application identity (required with --notarize)
  ION_KEYCHAIN_PROFILE       notarytool keychain profile (required with --notarize)
  ION_PROVISIONING_PROFILE   Developer ID profile name (default: io.mamahuhu.ion)
  ION_SIGNING_KEYCHAIN       Optional explicit Keychain for codesign/Xcode
  ION_NOTARY_KEYCHAIN        Optional Keychain holding the notarytool profile
  ION_NOTARY_TIMEOUT_SECONDS Submission wait deadline (default: 1800)
  ION_GHOSTTY_ZIG            Zig executable for the terminal core

The WebDAV build uses zig from PATH.

Default: build and validate a signed local app and ZIP; no notarization upload.
Formal distribution: add --notarize --dmg. No installation, publishing or Git push.
EOF
}

die() { printf '[release] ERROR: %s\n' "$*" >&2; exit 1; }
value_arg() {
    [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || die "$1 requires a value"
}

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
version=""
notarize=false
dmg=false
keychain_profile="${ION_KEYCHAIN_PROFILE:-}"
provisioning_profile="${ION_PROVISIONING_PROFILE:-io.mamahuhu.ion}"
signing_identity="${ION_SIGNING_IDENTITY:-}"
team_id="${ION_APPLE_TEAM_ID:-}"
derived_data="$HOME/Library/Caches/io.mamahuhu.ion/release/DerivedData"
output_root="$HOME/Downloads/Ion-Releases"
ghostty_zig="${ION_GHOSTTY_ZIG:-zig}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) value_arg "$@"; version="$2"; shift 2 ;;
        --keychain-profile) value_arg "$@"; keychain_profile="$2"; shift 2 ;;
        --provisioning-profile) value_arg "$@"; provisioning_profile="$2"; shift 2 ;;
        --signing-identity) value_arg "$@"; signing_identity="$2"; shift 2 ;;
        --derived-data-path) value_arg "$@"; derived_data="$2"; shift 2 ;;
        --output-root) value_arg "$@"; output_root="$2"; shift 2 ;;
        --notarize) notarize=true; shift ;;
        --dmg) dmg=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || die 'Use --version X.Y.Z, for example --version 0.1.22'
[[ "$dmg" != true || "$notarize" == true ]] || die '--dmg requires --notarize'
cd "$repo_root"
commit="$(git rev-parse HEAD)"
build_number="$(git rev-list --first-parent --count HEAD)"
dirty=false
[[ -z "$(git status --porcelain=v1 --untracked-files=all)" ]] || dirty=true
if [[ "$notarize" == true && "$dirty" == true ]]; then
    die 'Formal distribution requires a clean worktree; commit and review the intended source before notarization'
fi
[[ -n "$team_id" ]] || die 'Set ION_APPLE_TEAM_ID to the Apple Developer Team ID'
if [[ "$notarize" == true ]]; then
    [[ -n "$signing_identity" ]] || die 'Set ION_SIGNING_IDENTITY or pass --signing-identity'
    [[ -n "$keychain_profile" ]] || die 'Set ION_KEYCHAIN_PROFILE or pass --keychain-profile'
fi
# Nested build and verification scripts read these from the environment.
export ION_APPLE_TEAM_ID="$team_id"
[[ -z "$signing_identity" ]] || export ION_SIGNING_IDENTITY="$signing_identity"
[[ -z "$keychain_profile" ]] || export ION_KEYCHAIN_PROFILE="$keychain_profile"
[[ "$(uname -s)" == Darwin ]] || die 'This script requires macOS'
for tool in zig nu python3 git xcrun ditto codesign pandoc; do
    command -v "$tool" >/dev/null || die "Missing tool: $tool"
done
command -v "$ghostty_zig" >/dev/null || die "Missing terminal core compiler: $ghostty_zig"

mkdir -p "$output_root" "$derived_data"
output_root="$(cd "$output_root" && pwd)"
derived_data="$(cd "$derived_data" && pwd)"
release_dir="$(mktemp -d "$output_root/Ion-$version-$build_number.XXXXXX")"
mkdir -p "$release_dir/logs"
export ION_NOTARY_LOG_DIR="$release_dir/logs/notary"
lock_dir="$(git rev-parse --absolute-git-dir)/ion-release-build.lock"
mkdir "$lock_dir" 2>/dev/null || die "Another release build may be running: $lock_dir"
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT
trap 'printf "[release] Failed. Inspect logs in %s/logs\n" "$release_dir" >&2' ERR

run_stage() {
    local stage="$1"
    shift
    printf '[release] %s\n' "$stage"
    "$@" 2>&1 | tee "$release_dir/logs/$stage.log"
}

printf '[release] Output: %s\n' "$release_dir"
printf '[release] Do not run zig build run concurrently: GhosttyKit.xcframework is shared.\n'
run_stage preflight python3 dist/macos/verify_release.py \
    --preflight-signing --provisioning-profile "$provisioning_profile" \
    --expected-team-id "$team_id"
run_stage product-source python3 .github/scripts/check-product-identity.py
run_stage prepare-resources python3 dist/macos/prepare_product_resources.py --prefix zig-out
run_stage core "$ghostty_zig" build -Doptimize=ReleaseFast -Dstrip=true -Demit-docs=true \
    -Demit-xcframework=true -Dxcframework-target=universal \
    -Demit-macos-app=false "-Dversion-string=$version"
run_stage product-resources python3 dist/product_identity.py --prefix zig-out
run_stage app macos/build.nu --configuration Release \
    --build-dir "$release_dir/products" --derived-data-path "$derived_data" \
    --skip-package-updates --provisioning-profile "$provisioning_profile" \
    --marketing-version "$version" --build-number "$build_number"

app="$release_dir/products/Release/Ion.app"
[[ -d "$app" ]] || die "Missing app: $app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]] || die 'App version mismatch'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" == "$build_number" ]] || die 'App build number mismatch'
run_stage product-app python3 dist/product_identity.py --app "$app"
run_stage core-version "$app/Contents/MacOS/ion" --version
python3 - "$version" "$release_dir/logs/core-version.log" <<'PY'
import re, sys
from pathlib import Path
actual = re.search(r'^\s*- version:\s*(\S+)\s*$', Path(sys.argv[2]).read_text(), re.M)
if not actual or actual[1] != sys.argv[1]:
    raise SystemExit('Zig core version does not match the requested release; stop before packaging')
PY
run_stage verify-signed python3 dist/macos/verify_release.py "$app" --allow-unnotarized \
    --expected-team-id "$team_id"
core_archs="$(xcrun lipo -archs "$app/Contents/MacOS/ion")"
[[ " $core_archs " == *' arm64 '* && " $core_archs " == *' x86_64 '* ]] || die 'Expected both arm64 and x86_64'

suffix=local-signed
if [[ "$notarize" == true ]]; then
    run_stage notarize-app python3 dist/macos/notarize.py "$app" \
        --keychain-profile "$keychain_profile" --signing-identity "$signing_identity"
    run_stage verify-notarized python3 dist/macos/verify_release.py "$app" \
        --expected-team-id "$team_id"
    suffix=notarized
fi
zip_name="Ion-$version-$build_number-universal-$suffix.zip"
run_stage zip ditto -c -k --keepParent "$app" "$release_dir/$zip_name"
artifacts=("$zip_name")
if [[ "$dmg" == true ]]; then
    dmg_name="Ion-$version-$build_number-universal.dmg"
    run_stage dmg python3 dist/macos/package_dmg.py "$app" \
        --output "$release_dir/$dmg_name" --notarize \
        --keychain-profile "$keychain_profile" --signing-identity "$signing_identity"
    artifacts+=("$dmg_name")
fi
for artifact in "${artifacts[@]}"; do
    (cd "$release_dir" && shasum -a 256 "$artifact")
done > "$release_dir/SHA256SUMS"
python3 - "$release_dir" "$app" "$version" "$build_number" "$commit" "$dirty" "$notarize" <<'PY'
import hashlib, json, os, sys
from pathlib import Path
sys.path.insert(0, 'dist/macos')
from verify_release import bundle_sha256
out, app = Path(sys.argv[1]), Path(sys.argv[2])
size = sum((Path(folder) / name).stat().st_size
           for folder, _, names in os.walk(app) for name in names
           if not (Path(folder) / name).is_symlink())
files = [p for p in out.iterdir() if p.suffix in ('.zip', '.dmg')]
manifest = dict(version=sys.argv[3], build=sys.argv[4], commit=sys.argv[5],
                source_dirty=sys.argv[6] == 'true', notarized=sys.argv[7] == 'true',
                architectures=['arm64', 'x86_64'], app_bytes=size,
                app_tree_sha256=bundle_sha256(app),
                artifacts=[dict(name=p.name, bytes=p.stat().st_size,
                                sha256=hashlib.sha256(p.read_bytes()).hexdigest()) for p in sorted(files)])
(out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(f'[release] App size: {size / 1_000_000:.2f} MB ({size / 1_048_576:.2f} MiB)')
PY
printf '[release] Completed: %s\n' "$release_dir"
if [[ "$notarize" != true ]]; then
    printf '[release] Local signed build only; use --notarize for formal distribution.\n'
fi
