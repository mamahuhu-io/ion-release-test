#!/usr/bin/env nu

# Build the macOS Ion app using xcodebuild with a clean environment
# to avoid Nix shell interference (NIX_LDFLAGS, NIX_CFLAGS_COMPILE, etc.).

def main [
    --scheme: string = "Ghostty"       # Xcode scheme (Ghostty, DockTilePlugin)
    --configuration: string = "Debug"  # Build configuration (Debug, Release, ReleaseLocal)
    --action: string = "build"         # xcodebuild action (build, test, clean, etc.)
    --derived-data-path: string        # Optional writable Xcode cache directory
    --package-cache-path: string       # Optional writable Swift package cache directory
    --build-dir: string                # Optional separate product output directory
    --skip-package-updates             # Use the versions recorded in Package.resolved
    --disable-package-repository-cache # Do not use the shared repository cache
    --provisioning-profile: string = "io.mamahuhu.ion" # Installed Developer ID profile name or UUID (Release only)
    --marketing-version: string       # Override the app version for this build
    --build-number: string            # Override the app build number for this build
    --test-language: string = "en"     # Isolated UI language from the AppLanguage registry
    --only-testing: string = ""        # Comma-separated XCTest identifiers
    --sdk: string                     # Optional SDK, e.g. iphonesimulator
    --destination: string             # Optional Xcode destination
    --disable-signing                 # Compile validation only; not a distributable archive
    --webdav-ui-fixture               # Debug-only isolated WebDAV GUI acceptance
] {
    let project = ($env.FILE_PWD | path join "Ghostty.xcodeproj")
    let build_dir = if $build_dir == null { ($env.FILE_PWD | path join "build") } else { $build_dir | path expand }

    # Skip UI tests for CLI-based invocations because it requires
    # special permissions.
    let skip_testing = if $action == "test" {
        [-skip-testing GhosttyUITests]
    } else {
        []
    }
    let test_options = if $action == "test" {
        let languages = (^/usr/bin/python3 ($env.FILE_PWD | path join "../test/macos/apple-localization-checks.py") --list-languages | lines)
        if $test_language not-in $languages {
            error make {msg: $"Unsupported --test-language: ($test_language). Supported: ($languages | str join ', ')"}
        }
        [-testLanguage $test_language $"ION_TEST_LANGUAGE=($test_language)"]
            | append ($only_testing | split row ',' | where {|test| $test != "" }
                | each {|test| [-only-testing $test] } | flatten)
    } else { [] }
    # Keep XCTest host apps out of the Services menu even when testing Release.
    let test_build_settings = if $scheme == "Ghostty" and $action in [test build-for-testing] {
        ['INFOPLIST_PREPROCESSOR_DEFINITIONS=$(inherited) ION_OMIT_SERVICES=1']
    } else { [] }

    let derived_data = if $derived_data_path == null {
        []
    } else {
        [-derivedDataPath ($derived_data_path | path expand)]
    }
    let platform_options = (if $sdk == null { [] } else { [-sdk $sdk] })
        | append (if $destination == null { [] } else { [-destination $destination] })
        | append (if $disable_signing { [CODE_SIGNING_ALLOWED=NO] } else { [] })
    let package_cache = if $package_cache_path == null {
        []
    } else {
        [-packageCachePath ($package_cache_path | path expand)]
    }
    let package_updates = if $skip_package_updates {
        [-skipPackageUpdates -onlyUsePackageVersionsFromResolvedFile]
    } else {
        []
    }
    let repository_cache = if $disable_package_repository_cache {
        [-disablePackageRepositoryCache]
    } else {
        []
    }
    let release_signing = if $configuration == "Release" and $scheme == "Ghostty" {
        if $action in [build archive] {
            ^/usr/bin/python3 ($env.FILE_PWD | path join "../dist/macos/verify_release.py") --preflight-signing --provisioning-profile $provisioning_profile
            if $env.LAST_EXIT_CODE != 0 { exit $env.LAST_EXIT_CODE }
        }
        [$"ION_RELEASE_PROVISIONING_PROFILE=($provisioning_profile)"]
            | append (if ($env.ION_APPLE_TEAM_ID? | default '') == '' { [] } else { [$"DEVELOPMENT_TEAM=($env.ION_APPLE_TEAM_ID)"] })
            | append (if ($env.ION_SIGNING_IDENTITY? | default '') == '' { [] } else { [$"CODE_SIGN_IDENTITY=($env.ION_SIGNING_IDENTITY)"] })
            | append (if ($env.ION_SIGNING_KEYCHAIN? | default '') == '' { [] } else {
                let keychain = ($env.ION_SIGNING_KEYCHAIN | to json -r)
                [('OTHER_CODE_SIGN_FLAGS=$(inherited) --timestamp --keychain ' + $keychain)]
            })
    } else {
        []
    }

    # Dependency downloads and secure signing timestamps may require the user's
    # proxy. Keep these network settings without inheriting compiler overrides.
    let proxy_env = ($env | transpose name value | where {|entry|
        $entry.name in [HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy]
    } | each {|entry| $"($entry.name)=($entry.value)" })
    let update_settings = [
        $"ION_UPDATE_REPOSITORY=($env.ION_UPDATE_REPOSITORY? | default '')"
        $"ION_SPARKLE_PUBLIC_KEY=($env.ION_SPARKLE_PUBLIC_KEY? | default '')"
    ]
    let version_settings = [
        (if $marketing_version == null { null } else { $"MARKETING_VERSION=($marketing_version)" })
        (if $build_number == null { null } else { $"CURRENT_PROJECT_VERSION=($build_number)" })
    ] | compact
    if $webdav_ui_fixture and $configuration != "Debug" {
        error make {msg: "The WebDAV UI fixture requires Debug."}
    }
    let fixture_settings = if $webdav_ui_fixture {
        ['OTHER_SWIFT_FLAGS=$(inherited) -DION_DAV_TESTING']
    } else { [] }

    if $scheme in [Ghostty Ghostty-iOS Ion-iOS-AppStore] and $action in [build test build-for-testing archive] {
        ^bash ($env.FILE_PWD | path join "scripts/build-webdav.sh")
        if $env.LAST_EXIT_CODE != 0 { exit $env.LAST_EXIT_CODE }
    }

    # Keep the strict process timeout test away from concurrent MainActor and
    # process-launch fixtures. Both batches are mandatory; neither is skipped.
    let timed_test = "GhosttyTests/SSHSyncExtensionTests/processLimitsTimeoutAndMinimalEnvironment()"
    let batches = if $action == "test" and $only_testing == "" {
        [[-skip-testing $timed_test] [-only-testing $timed_test]]
    } else { [[]] }
    for batch in $batches {
        (^env -i
            $"HOME=($env.HOME)"
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin"
            ...$proxy_env
            xcodebuild
            -project $project
            -scheme $scheme
            -configuration $configuration
            $"SYMROOT=($build_dir)"
            ...$batch
            ...$skip_testing
            ...$test_options
            ...$test_build_settings
            ...$derived_data
            ...$platform_options
            ...$package_cache
            ...$package_updates
            ...$repository_cache
            ...$release_signing
            ...$update_settings
            ...$version_settings
            ...$fixture_settings
            $action)
        if $env.LAST_EXIT_CODE != 0 { exit $env.LAST_EXIT_CODE }
    }
}
