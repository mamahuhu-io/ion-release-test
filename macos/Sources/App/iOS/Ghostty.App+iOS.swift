#if os(iOS)
import GhosttyKit
import SwiftUI

extension Ghostty {
    final class App: ObservableObject {
        private let configPath: String?
        private var config: Config
        private(set) var app: ghostty_app_t?

        init(configPath: String? = nil) {
            self.configPath = configPath
            self.config = Config(at: configPath)
            guard let nativeConfig = config.config else { return }

            var runtime = ghostty_runtime_config_s(
                userdata: Unmanaged.passUnretained(self).toOpaque(),
                supports_selection_clipboard: false,
                wakeup_cb: { userdata in
                    guard let userdata else { return }
                    let owner = Unmanaged<App>.fromOpaque(userdata).takeUnretainedValue()
                    DispatchQueue.main.async { [weak owner] in
                        guard let app = owner?.app else { return }
                        ghostty_app_tick(app)
                    }
                },
                action_cb: { _, target, action in
                    guard target.tag == GHOSTTY_TARGET_SURFACE,
                          let surface = target.target.surface,
                          let userdata = ghostty_surface_userdata(surface) else { return false }
                    let context = Unmanaged<SurfaceView.CallbackContext>.fromOpaque(userdata).takeUnretainedValue()
                    switch action.tag {
                    case GHOSTTY_ACTION_SCROLLBAR:
                        let scrollbar = action.action.scrollbar
                        DispatchQueue.main.async { context.view?.updateScrollbar(scrollbar) }
                    case GHOSTTY_ACTION_SEARCH_TOTAL:
                        let total = action.action.search_total.total
                        DispatchQueue.main.async { context.view?.searchTotal = total >= 0 ? Int(total) : nil }
                    case GHOSTTY_ACTION_SEARCH_SELECTED:
                        let selected = action.action.search_selected.selected
                        DispatchQueue.main.async { context.view?.searchSelected = selected >= 0 ? Int(selected) : nil }
                    default: return false
                    }
                    return true
                },
                read_clipboard_cb: { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNSUPPORTED },
                confirm_read_clipboard_cb: { userdata, confirmation, state, request in
                    guard let userdata else { return }
                    let context = Unmanaged<SurfaceView.CallbackContext>.fromOpaque(userdata).takeUnretainedValue()
                    // Explicit paste enters from UIKit on the main thread.
                    MainActor.assumeIsolated {
                        context.view?.confirmPaste(confirmation, state: state, request: request)
                    }
                },
                write_clipboard_cb: { _, _, _, _, _ in },
                close_surface_cb: { _, _ in }
            )

            app = ghostty_app_new(&runtime, nativeConfig)
            if app == nil { Ghostty.logger.critical("ghostty_app_new failed") }
        }

        deinit {
            if let app { ghostty_app_free(app) }
        }

        @discardableResult
        func reloadConfig() -> Bool {
            guard let app else { return false }
            let newConfig = Config(at: configPath)
            guard newConfig.errors.isEmpty, let nativeConfig = newConfig.config else {
                Ghostty.logger.warning("refusing to apply invalid iOS configuration")
                return false
            }
            ghostty_app_update_config(app, nativeConfig)
            config = newConfig
            return true
        }
    }
}
#endif
