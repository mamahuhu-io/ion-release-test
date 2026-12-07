import SwiftUI
import GhosttyKit

@main
struct Ghostty_iOSApp: App {
    @StateObject private var ghostty_app: Ghostty.App

    init() {
        MobileVaultUnlockTrace.record("launch.enter")
        L10n.configure()
        // iOS has an app sandbox, not a Unix user home. Configure the core's
        // XDG paths before it creates configuration, cache or state files.
        do {
            let manager = FileManager.default
            let support = try manager.url(for: .applicationSupportDirectory,
                                          in: .userDomainMask, appropriateFor: nil, create: true)
            let cache = try manager.url(for: .cachesDirectory,
                                        in: .userDomainMask, appropriateFor: nil, create: true)
            for (key, directory) in [
                ("XDG_CONFIG_HOME", support.appendingPathComponent("Config", isDirectory: true)),
                ("XDG_DATA_HOME", support.appendingPathComponent("Data", isDirectory: true)),
                ("XDG_STATE_HOME", support.appendingPathComponent("State", isDirectory: true)),
                ("XDG_CACHE_HOME", cache)
            ] {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                setenv(key, directory.path, 1)
            }
        } catch {
            preconditionFailure("Initialize Ion sandbox directories failed: \(error)")
        }
        MobileVaultUnlockTrace.record("launch.core.begin")
        if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
            preconditionFailure("Initialize Ion terminal backend failed")
        }
        _ghostty_app = StateObject(wrappedValue: Ghostty.App())
        MobileVaultUnlockTrace.record("launch.ready")
    }

    var body: some Scene {
        WindowGroup {
#if DEBUG && ION_CLOUD_VALIDATION
            if ProcessInfo.processInfo.environment["ION_CLOUD_PHASE"] == "webdav-gui",
               Bundle.main.bundleIdentifier == "io.mamahuhu.ion.ios.cloud-validation" {
                MobileWebDAVGUIValidationView().environment(\.locale, L10n.locale)
            } else {
                MobileCloudValidationView().environmentObject(ghostty_app)
            }
#elseif DEBUG && ION_MOBILE_VALIDATION
            MobileSSHValidationView().environmentObject(ghostty_app)
#else
            MobileRootView().environmentObject(ghostty_app).environment(\.locale, L10n.locale)
#endif
        }
    }
}
