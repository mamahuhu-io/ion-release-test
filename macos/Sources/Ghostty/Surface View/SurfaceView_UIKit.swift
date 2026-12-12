#if os(iOS)
import SwiftUI
import GhosttyKit

extension Ghostty {
    /// The UIView implementation for a terminal surface.
    class SurfaceView: UIView, ObservableObject, UIKeyInput, UIGestureRecognizerDelegate {
        typealias ID = UUID

        @MainActor final class CallbackContext {
            weak var view: SurfaceView?
        }

        /// Unique ID per surface
        let id: UUID

        // The current title of the surface as defined by the pty. This can be
        // changed with escape codes. This is public because the callbacks go
        // to the app level and it is set from there.
        @Published var title: String = "👻"

        // The current pwd of the surface.
        @Published var pwd: String?

        // Session metadata used by title templates.
        @Published var host: String?
        @Published var tty: String?
        @Published var job: String?
        @Published var profileName: String?

        // The cell size of this surface. This is set by the core when the
        // surface is first created and any time the cell size changes (i.e.
        // when the font size changes). This is used to allow windows to be
        // resized in discrete steps of a single cell.
        @Published var searchTotal: Int?
        @Published var searchSelected: Int?

        @Published var cellSize: CGSize = .zero

        // The health state of the surface. This currently only reflects the
        // renderer health. In the future we may want to make this an enum.
        @Published var healthy: Bool = true

        // Any error while initializing the surface.
        @Published var error: Error?

        // The hovered URL
        @Published var hoverUrl: String?

        // The progress report (if any)
        @Published var progressReport: Action.ProgressReport?

        // The time this surface last became focused. This is a ContinuousClock.Instant
        // on supported platforms.
        @Published var focusInstant: ContinuousClock.Instant?

        /// True when the bell is active. This is set inactive on focus or event.
        @Published var bell: Bool = false

        // The currently active key tables. Empty if no tables are active.
        @Published var keyTables: [String] = []

        /// True when the surface is in readonly mode.
        @Published private(set) var readonly: Bool = false

        /// True when the surface should show a highlight effect (e.g., when presented via goto_split).
        @Published private(set) var highlighted: Bool = false

        // Returns sizing information for the surface. This is the raw C
        // structure because I'm lazy.
        var surfaceSize: ghostty_surface_size_s? {
            guard let surface = self.surface else { return nil }
            return ghostty_surface_size(surface)
        }

        var externalWrite: ((Data) -> Void)?
        var externalResize: ((Int, Int) -> Void)?

        private(set) var surface: ghostty_surface_t?
        private let callbackContext = CallbackContext()
        private var scrollState = MobileTerminalScrollState()
        private let scrollIndicator = UIView()
        private let latestButton = UIButton(type: .system)
        private var indicatorFade: DispatchWorkItem?
        private var momentumTimer: Timer?
        private var momentumVelocity: CGFloat = 0
        private var momentumTime: TimeInterval = 0
        private var panActive = false
        private var panTravel: CGFloat = 0
        private var touchOrigin: CGPoint?
        private var pendingPaste: (state: UnsafeMutableRawPointer?, data: Data, alert: UIAlertController)?
        private var backgroundObserver: NSObjectProtocol?

        func updateSessionMetadata() {
            guard let surface else { return }
            let metadata = ghostty_surface_session_metadata(surface)
            host = metadata.host.map { String(cString: $0) }
            tty = metadata.tty.map { String(cString: $0) }
            job = metadata.job.map { String(cString: $0) }
            profileName = metadata.profile.map { String(cString: $0) }
        }

        init(_ app: ghostty_app_t, uuid: UUID? = nil, externalIO: Bool = false) {
            self.id = uuid ?? .init()

            // Initialize with some default frame size. The important thing is that this
            // is non-zero so that our layer bounds are non-zero so that our renderer
            // can do SOMETHING.
            super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 600))

            // Setup our surface. This will also initialize all the terminal IO.
            var config = ghostty_surface_config_new()
            callbackContext.view = self
            config.userdata = Unmanaged.passUnretained(callbackContext).toOpaque()
            config.platform_tag = GHOSTTY_PLATFORM_IOS
            config.platform = ghostty_platform_u(ios: ghostty_platform_ios_s(
                uiview: Unmanaged.passUnretained(self).toOpaque()))
            config.scale_factor = Double(contentScaleFactor)

            let surface: ghostty_surface_t?
            if externalIO {
                surface = ghostty_surface_new_external(app, &config, { userdata, bytes, count in
                    guard let userdata, let bytes else { return }
                    let context = Unmanaged<CallbackContext>.fromOpaque(userdata).takeUnretainedValue()
                    let data = Data(bytes: bytes, count: count)
                    DispatchQueue.main.async { context.view?.externalWrite?(data) }
                }, { userdata, columns, rows in
                    guard let userdata else { return }
                    let context = Unmanaged<CallbackContext>.fromOpaque(userdata).takeUnretainedValue()
                    DispatchQueue.main.async { context.view?.externalResize?(Int(columns), Int(rows)) }
                })
            } else {
                surface = ghostty_surface_new(app, &config)
            }
            guard let surface = surface else {
                self.error = NSError(domain: "io.mamahuhu.ion.ios", code: 1,
                                     userInfo: [NSLocalizedDescriptionKey: L10n.tr("Unable to create terminal surface")])
                return
            }
            self.surface = surface
            configureScrolling()
            backgroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.finishPaste(confirmed: false) }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported for this view")
        }

        deinit {
            indicatorFade?.cancel()
            momentumTimer?.invalidate()
            if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
            guard let surface = self.surface else { return }
            if let pendingPaste { ghostty_surface_deny_clipboard_request(surface, pendingPaste.state) }
            // Keep the callback context alive while Ghostty stops its worker threads.
            withExtendedLifetime(callbackContext) { ghostty_surface_free(surface) }
        }

        func focusDidChange(_ focused: Bool) {
            guard let surface = self.surface else { return }
            ghostty_surface_set_focus(surface, focused)

            // On macOS 13+ we can store our continuous clock...
            if focused {
                focusInstant = ContinuousClock.now
            }
        }

        func sizeDidChange(_ size: CGSize) {
            guard let surface = self.surface else { return }

            // Ghostty wants to know the actual framebuffer size... It is very important
            // here that we use "size" and NOT the view frame. If we're in the middle of
            // an animation (i.e. a fullscreen animation), the frame will not yet be updated.
            // The size represents our final size we're going for.
            let scale = self.contentScaleFactor
            ghostty_surface_set_content_scale(surface, scale, scale)
            ghostty_surface_set_size(
                surface,
                UInt32(size.width * scale),
                UInt32(size.height * scale)
            )
        }

        // MARK: UIView

        override class var layerClass: AnyClass {
            return CAMetalLayer.self
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { finishPaste(confirmed: false); return }
            contentScaleFactor = window.screen.scale
            setNeedsLayout()
            _ = becomeFirstResponder()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The core installs an IOSurface sublayer. Unlike AppKit's hosted
            // layer, UIKit does not resize that child layer with the UIView.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for sublayer in layer.sublayers ?? [] where !subviews.contains(where: { $0.layer === sublayer }) {
                sublayer.frame = bounds
                sublayer.contentsScale = contentScaleFactor
            }
            CATransaction.commit()
            sizeDidChange(bounds.size)
            layoutScrollControls()
        }

        override var canBecomeFirstResponder: Bool { true }
        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none
        var smartQuotesType: UITextSmartQuotesType = .no
        var smartDashesType: UITextSmartDashesType = .no
        var smartInsertDeleteType: UITextSmartInsertDeleteType = .no

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            if result { focusDidChange(true) }
            return result
        }

        override func resignFirstResponder() -> Bool {
            stopMomentum()
            let result = super.resignFirstResponder()
            if result { focusDidChange(false) }
            return result
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchOrigin = touches.first?.location(in: self)
            super.touchesBegan(touches, with: event)
        }

        private func configureScrolling() {
            scrollIndicator.backgroundColor = UIColor.label.withAlphaComponent(0.65)
            scrollIndicator.layer.cornerRadius = 2
            scrollIndicator.isUserInteractionEnabled = false
            scrollIndicator.alpha = 0
            addSubview(scrollIndicator)
            var configuration = UIButton.Configuration.filled()
            configuration.title = L10n.tr("回到最新")
            configuration.image = UIImage(systemName: "arrow.down")
            configuration.imagePadding = 5
            configuration.cornerStyle = .capsule
            configuration.buttonSize = .small
            latestButton.configuration = configuration
            latestButton.accessibilityIdentifier = "terminal-latest"
            latestButton.isHidden = true
            latestButton.addTarget(self, action: #selector(scrollToLatest), for: .touchUpInside)
            addSubview(latestButton)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(scrollPan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            addGestureRecognizer(pan)
            let tap = UITapGestureRecognizer(target: self, action: #selector(terminalTapped))
            tap.delegate = self
            tap.require(toFail: pan)
            addGestureRecognizer(tap)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var candidate = touch.view
            while let view = candidate, view !== self {
                if view is UIControl { return false }
                candidate = view.superview
            }
            return true
        }

        func updateScrollbar(_ value: ghostty_action_scrollbar_s) {
            scrollState = MobileTerminalScrollState(total: value.total, offset: value.offset, visible: value.len)
            latestButton.isHidden = scrollState.atLatest
            scrollIndicator.isHidden = !scrollState.hasHistory
            layoutScrollControls()
        }

        private func layoutScrollControls() {
            let track = max(0, bounds.height - 12)
            let thumb = scrollState.thumb(track: Double(track))
            scrollIndicator.frame = CGRect(x: bounds.width - 6, y: 6 + thumb.origin, width: 3, height: thumb.length)
            let buttonSize = latestButton.sizeThatFits(CGSize(width: 180, height: 44))
            latestButton.frame = CGRect(x: max(8, bounds.width - buttonSize.width - 16),
                                        y: max(8, bounds.height - buttonSize.height - 16),
                                        width: buttonSize.width, height: buttonSize.height)
        }

        private func flashScrollIndicator() {
            indicatorFade?.cancel()
            scrollIndicator.layer.removeAllAnimations()
            scrollIndicator.alpha = 1
            let fade = DispatchWorkItem { [weak self] in
                guard let self, !self.panActive, self.momentumTimer == nil else { return }
                UIView.animate(withDuration: 0.25) { self.scrollIndicator.alpha = 0 }
            }
            indicatorFade = fade
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: fade)
        }

        private func stopMomentum() {
            momentumTimer?.invalidate()
            momentumTimer = nil
            momentumVelocity = 0
        }

        private func scrollBy(_ points: CGFloat, at position: CGPoint? = nil) {
            guard let surface, points.isFinite else { return }
            if panActive { panTravel += abs(points) }
            if let position {
                ghostty_surface_mouse_pos(surface, position.x, position.y, GHOSTTY_MODS_NONE)
            }
            // UIKit points become framebuffer pixels; the core owns terminal modes and row accumulation.
            // ScrollMods bit zero means precise pixel deltas, rather than wheel ticks.
            ghostty_surface_mouse_scroll(surface, 0, Double(points * contentScaleFactor),
                                         ghostty_input_scroll_mods_t(1))
            flashScrollIndicator()
        }

        @objc private func scrollPan(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                stopMomentum()
                panActive = true
                panTravel = 0
                let position = gesture.location(in: self)
                let initial = gesture.translation(in: self).y
                scrollBy(initial == 0 ? position.y - (touchOrigin?.y ?? position.y) : initial, at: position)
                gesture.setTranslation(.zero, in: self)
            case .changed:
                scrollBy(gesture.translation(in: self).y, at: gesture.location(in: self))
                gesture.setTranslation(.zero, in: self)
            case .ended:
                scrollBy(gesture.translation(in: self).y, at: gesture.location(in: self))
                panActive = false
                let velocity = gesture.velocity(in: self).y
                // A very short fling can begin and end without a changed sample.
                // Deliver one bounded scroll even in alternate-screen mode, which has no inertia.
                if panTravel < 1, abs(velocity) > 80 {
                    scrollBy(max(-120, min(120, velocity * 0.05)), at: gesture.location(in: self))
                }
                // Avoid sending delayed cursor/mouse events to full-screen remote applications.
                guard scrollState.hasHistory, let surface, !ghostty_surface_mouse_captured(surface) else { return }
                momentumVelocity = max(-3000, min(3000, gesture.velocity(in: self).y))
                guard abs(momentumVelocity) > 80 else { return }
                momentumTime = ProcessInfo.processInfo.systemUptime
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.advanceMomentum() }
                momentumTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            case .cancelled, .failed:
                panActive = false
                stopMomentum()
                flashScrollIndicator()
            default: break
            }
        }

        private func advanceMomentum() {
            guard scrollState.hasHistory, let surface, !ghostty_surface_mouse_captured(surface) else {
                stopMomentum()
                flashScrollIndicator()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let dt = min(0.05, max(0, now - momentumTime))
            momentumTime = now
            scrollBy(momentumVelocity * dt)
            momentumVelocity *= CGFloat(exp(-6 * dt))
            if abs(momentumVelocity) < 20 { stopMomentum(); flashScrollIndicator() }
        }

        @objc private func terminalTapped() {
            stopMomentum()
            _ = becomeFirstResponder()
        }

        @objc private func scrollToLatest() {
            stopMomentum()
            guard let surface else { return }
            let action = "scroll_to_bottom"
            action.withCString { _ = ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
            flashScrollIndicator()
        }

        func insertText(_ text: String) {
            for character in text {
                switch character {
                case "\n", "\r", "\r\n": sendKey(36)
                case "\t": sendKey(48)
                default: sendKey(UInt32.max, text: String(character))
                }
            }
        }

        func deleteBackward() { sendKey(51) }

        override func paste(_ sender: Any?) {
            guard let surface, let text = UIPasteboard.general.string else { return }
            text.withCString { ghostty_surface_paste_text(surface, $0, UInt(text.utf8.count)) }
        }

        func confirmPaste(_ confirmation: UnsafePointer<ghostty_clipboard_confirm_s>?,
                          state: UnsafeMutableRawPointer?, request: ghostty_clipboard_request_e) {
            guard let surface else { return }
            guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let confirmation,
                  confirmation.pointee.contents_len == 1, let representations = confirmation.pointee.contents,
                  String(cString: representations.pointee.mime) == "text/plain",
                  pendingPaste == nil, window != nil, !isHidden,
                  UIApplication.shared.applicationState == .active else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            var responder: UIResponder? = self
            while let current = responder, !(current is UIViewController) { responder = current.next }
            guard let presenter = responder as? UIViewController, presenter.presentedViewController == nil else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            // Snapshot borrowed bytes now; approving must never reread the clipboard.
            let content = representations.pointee
            let data = content.len == 0 ? Data() : Data(bytes: content.data, count: content.len)
            let alert = UIAlertController(title: L10n.tr("Warning: Potentially Unsafe Paste"),
                message: String(decoding: data.prefix(4096), as: UTF8.self), preferredStyle: .alert)
            pendingPaste = (state, data, alert)
            alert.addAction(UIAlertAction(title: L10n.tr("Cancel"), style: .cancel) { [weak self] _ in
                self?.finishPaste(confirmed: false)
            })
            alert.addAction(UIAlertAction(title: L10n.tr("Paste"), style: .destructive) { [weak self] _ in
                self?.finishPaste(confirmed: true)
            })
            presenter.present(alert, animated: true)
        }

        private func finishPaste(confirmed: Bool) {
            guard let pending = pendingPaste, let surface else { return }
            pendingPaste = nil
            if !confirmed || window == nil || UIApplication.shared.applicationState != .active {
                ghostty_surface_deny_clipboard_request(surface, pending.state)
                pending.alert.dismiss(animated: false)
                return
            }
            pending.data.withUnsafeBytes { bytes in
                "text/plain".withCString { mime in
                    var content = ghostty_clipboard_content_s(mime: mime,
                        data: bytes.baseAddress?.assumingMemoryBound(to: CChar.self), len: bytes.count)
                    withUnsafePointer(to: &content) { pointer in
                        var completion = ghostty_clipboard_complete_s(contents: pointer, contents_len: 1,
                            available: nil, available_len: 0, confirmed: true, remember: false)
                        ghostty_surface_complete_clipboard_request(surface, &completion, pending.state)
                    }
                }
            }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) { return UIPasteboard.general.hasStrings }
            return super.canPerformAction(action, withSender: sender)
        }

        private func sendKey(_ code: UInt32, text: String? = nil,
                             modifiers: ghostty_input_mods_e = GHOSTTY_MODS_NONE) {
            guard let surface else { return }
            var event = ghostty_input_key_s()
            event.action = GHOSTTY_ACTION_PRESS
            event.keycode = code
            event.mods = modifiers
            if let text {
                text.withCString {
                    event.text = $0
                    _ = ghostty_surface_key(surface, event)
                }
            } else {
                _ = ghostty_surface_key(surface, event)
            }
            event.action = GHOSTTY_ACTION_RELEASE
            event.text = nil
            _ = ghostty_surface_key(surface, event)
        }

        override var keyCommands: [UIKeyCommand]? {
            let plain = [UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow,
                         UIKeyCommand.inputLeftArrow, UIKeyCommand.inputRightArrow,
                         UIKeyCommand.inputEscape, "\t"].map {
                UIKeyCommand(input: $0, modifierFlags: [], action: #selector(terminalKey(_:)))
            }
            let control = ["a", "c", "d", "e", "l", "u"].map {
                UIKeyCommand(input: $0, modifierFlags: .control, action: #selector(terminalKey(_:)))
            }
            let paste = UIKeyCommand(input: "v", modifierFlags: .command, action: #selector(paste(_:)))
            return (plain + control + [paste]).map {
                $0.wantsPriorityOverSystemBehavior = true
                return $0
            }
        }

        @objc private func terminalKey(_ command: UIKeyCommand) {
            if command.modifierFlags.contains(.control) {
                let keys: [String: UInt32] = ["a": 0, "c": 8, "d": 2, "e": 14, "l": 37, "u": 32]
                if let code = keys[command.input ?? ""] { sendKey(code, modifiers: GHOSTTY_MODS_CTRL) }
                return
            }
            let keys: [String: UInt32] = [UIKeyCommand.inputUpArrow: 126, UIKeyCommand.inputDownArrow: 125,
                                         UIKeyCommand.inputLeftArrow: 123, UIKeyCommand.inputRightArrow: 124,
                                         UIKeyCommand.inputEscape: 53, "\t": 48]
            if let code = keys[command.input ?? ""] { sendKey(code) }
        }

        private lazy var terminalToolbar: UIToolbar = {
            let toolbar = UIToolbar()
            toolbar.sizeToFit()
            toolbar.items = ["Esc", L10n.tr("Tab"), "←", "↑", "↓", "→", "Ctrl-C"].map {
                UIBarButtonItem(title: $0, style: .plain, target: self, action: #selector(toolbarKey(_:)))
            }
            return toolbar
        }()

        override var inputAccessoryView: UIView? { terminalToolbar }

        @objc private func toolbarKey(_ item: UIBarButtonItem) {
            if item.title == "Ctrl-C" { sendKey(8, modifiers: GHOSTTY_MODS_CTRL); return }
            let keys: [String: UInt32] = ["Esc": 53, L10n.tr("Tab"): 48, "←": 123, "↑": 126, "↓": 125, "→": 124]
            if let code = keys[item.title ?? ""] { sendKey(code) }
        }
    }
}
#endif
