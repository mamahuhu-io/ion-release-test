#if os(macOS)
import AppKit
import SwiftUI

/// A geometry marker only: native List retains all mouse, selection and drag handling.
struct SFTPFileRowAnchor: NSViewRepresentable {
    let filename: Data
    func makeNSView(context: Context) -> Marker { Marker(filename: filename) }
    func updateNSView(_ view: Marker, context: Context) { view.filename = filename }

    final class Marker: NSView {
        var filename: Data
        init(filename: Data) { self.filename = filename; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@MainActor final class SFTPFileListHost<Content: View>: NSHostingView<Content> {
    private(set) var version: SFTPFileListVersion
    init(content: Content, version: SFTPFileListVersion) {
        self.version = version
        super.init(rootView: content)
        sizingOptions = []
        autoresizingMask = [.width, .height]
    }
    required init(rootView: Content) { fatalError("Use init(content:version:)") }
    required init?(coder: NSCoder) { nil }
    func update(content: Content, version: SFTPFileListVersion) {
        guard self.version != version else { return }
        self.version = version
        rootView = content
    }
}

/// Observe double release without consuming events or delaying native single clicks.
@MainActor final class SFTPFileListMouseMonitor {
    private var monitor: Any?
    private var dragged = false
    private var pressedFilename: Data?
    func start(owner: NSView, activate: @escaping (Data) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self, weak owner] event in
            if let self, let owner { self.observe(event, in: event.window, owner: owner, activate: activate) }
            return event
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        pressedFilename = nil; dragged = false
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func observe(_ event: NSEvent, in window: NSWindow?, owner: NSView, activate: (Data) -> Void) {
        switch event.type {
        case .leftMouseDown:
            Self.focusList(event, in: window, owner: owner)
            dragged = false
            pressedFilename = event.clickCount == 2 ? Self.rowTarget(event, in: window, owner: owner) : nil
        case .leftMouseDragged: dragged = true
        case .leftMouseUp:
            defer { pressedFilename = nil; dragged = false }
            if !dragged, let filename = Self.target(event, in: window, owner: owner), filename == pressedFilename { activate(filename) }
        default: break
        }
    }

    /// Nested hosting views do not always transfer focus from the terminal on click.
    /// Resolve the native list through hit testing, without scanning rows or consuming the event.
    private static func focusList(_ event: NSEvent, in window: NSWindow?, owner: NSView) {
        guard !event.modifierFlags.contains(.control),
              let window, window === owner.window, window.attachedSheet == nil,
              !owner.isHiddenOrHasHiddenAncestor, contains(event.locationInWindow, in: owner) else { return }
        let point = owner.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var hit = owner.hitTest(point)
        while let view = hit {
            // Never redirect focus away from an editable field or another control in the list.
            if view is NSTextView || (view is NSControl && !(view is NSTableView)) { return }
            if view is NSTableView || view is NSCollectionView {
                if window.firstResponder !== view { window.makeFirstResponder(view) }
                return
            }
            if view === owner { return }
            hit = view.superview
        }
    }

    static func target(_ event: NSEvent, in window: NSWindow?, owner: NSView) -> Data? {
        guard event.type == .leftMouseUp, event.clickCount == 2 else { return nil }
        return rowTarget(event, in: window, owner: owner)
    }

    private static func rowTarget(_ event: NSEvent, in window: NSWindow?, owner: NSView) -> Data? {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
              let window, window === owner.window, window.attachedSheet == nil,
              !owner.isHiddenOrHasHiddenAncestor,
              contains(event.locationInWindow, in: owner) else { return nil }
        return marker(in: owner, at: event.locationInWindow)?.filename
    }

    private static func contains(_ windowPoint: NSPoint, in view: NSView) -> Bool {
        let point = view.convert(windowPoint, from: nil)
        // On newer AppKit versions visibleRect may extend beyond a non-clipping view's bounds.
        return view.bounds.contains(point) && view.visibleRect.contains(point)
    }

    private static func marker(in view: NSView, at point: NSPoint) -> SFTPFileRowAnchor.Marker? {
        guard !view.isHiddenOrHasHiddenAncestor, contains(point, in: view) else { return nil }
        if let marker = view as? SFTPFileRowAnchor.Marker { return marker }
        for child in view.subviews.reversed() {
            if let marker = marker(in: child, at: point) { return marker }
        }
        return nil
    }
}
#endif
