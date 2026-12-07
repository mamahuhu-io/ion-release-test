#if os(macOS)
import AppKit

/// The native file-list host owns Space, independently of SwiftUI's private list
/// implementation and background-view layout. Never capture another split/input.
@MainActor final class SFTPPreviewKeyboardMonitor {
    private var monitor: Any?

    func start(owner: NSView, preview: @escaping () -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak owner] event in
            guard let owner else { return event }
            return Self.handle(event, in: event.window, owner: owner, preview: preview)
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    static func handle(_ event: NSEvent, in window: NSWindow?, owner: NSView, preview: () -> Bool) -> NSEvent? {
        guard event.type == .keyDown, event.keyCode == 49,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let window, window === owner.window, window.attachedSheet == nil,
              !owner.isHiddenOrHasHiddenAncestor,
              let responder = window.firstResponder as? NSView,
              responder === owner || responder.isDescendant(of: owner),
              !(responder is NSTextView),
              !(responder is NSControl) || responder is NSTableView else { return event }
        return preview() ? nil : event
    }
}
#endif
