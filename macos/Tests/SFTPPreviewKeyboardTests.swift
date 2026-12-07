import AppKit
import Testing
@testable import Ghostty

@MainActor private final class ListResponder: NSView {
    override var acceptsFirstResponder: Bool { true }
}
@MainActor private struct KeyboardFixture {
    let window: NSWindow
    let owner = ListResponder(frame: .zero)
    let row = ListResponder(frame: .zero)
    let terminal = ListResponder(frame: .zero)
    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(owner)
        window.contentView?.addSubview(terminal)
        owner.addSubview(row)
    }
    func event(key: UInt16 = 49, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key == 49 ? " " : "a", charactersIgnoringModifiers: key == 49 ? " " : "a", isARepeat: false, keyCode: key))
    }
}

@MainActor @Suite(.serialized) struct SFTPPreviewKeyboardTests {
    @Test func nestedListResponderWorksWithoutGeometryOrTableClass() throws {
        let fixture = KeyboardFixture()
        defer { fixture.window.close() }
        #expect(fixture.window.makeFirstResponder(fixture.row))
        var count = 0
        #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(), in: fixture.window, owner: fixture.owner) { count += 1; return true } == nil)
        #expect(count == 1)
    }
    @Test func returnFromConfigurationAndOwnerReattachmentDoNotLoseSpace() throws {
        let files = KeyboardFixture(), configuration = KeyboardFixture()
        defer { files.window.close(); configuration.window.close() }
        #expect(files.window.makeFirstResponder(files.row))
        #expect(configuration.window.makeFirstResponder(configuration.row))
        var count = 0
        #expect(SFTPPreviewKeyboardMonitor.handle(try configuration.event(), in: configuration.window, owner: files.owner) { count += 1; return true } != nil)
        #expect(files.window.makeFirstResponder(files.row))
        #expect(SFTPPreviewKeyboardMonitor.handle(try files.event(), in: files.window, owner: files.owner) { count += 1; return true } == nil)
        files.owner.removeFromSuperview()
        configuration.window.contentView?.addSubview(files.owner)
        #expect(configuration.window.makeFirstResponder(files.row))
        #expect(SFTPPreviewKeyboardMonitor.handle(try configuration.event(), in: configuration.window, owner: files.owner) { count += 1; return true } == nil)
        #expect(count == 2)
    }
    @Test func terminalAndOtherFileListInSameWindowKeepTheirSpace() throws {
        let fixture = KeyboardFixture()
        defer { fixture.window.close() }
        for responder in [fixture.terminal, ListResponder(frame: .zero)] {
            if responder.superview == nil { fixture.window.contentView?.addSubview(responder) }
            #expect(fixture.window.makeFirstResponder(responder))
            #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(), in: fixture.window, owner: fixture.owner) { Issue.record("Captured another split"); return true } != nil)
        }
    }
    @Test func editableTextAndButtonsKeepTheirSpace() throws {
        let fixture = KeyboardFixture()
        defer { fixture.window.close() }
        let text = NSTextView(frame: .zero), button = NSButton(checkboxWithTitle: "Option", target: nil, action: nil)
        for responder in [text as NSView, button] {
            fixture.owner.addSubview(responder)
            #expect(fixture.window.makeFirstResponder(responder))
            #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(), in: fixture.window, owner: fixture.owner) { Issue.record("Captured an input"); return true } != nil)
        }
    }
    @Test func modifiersOtherKeysAndIneligibleSelectionAreForwarded() throws {
        let fixture = KeyboardFixture()
        defer { fixture.window.close() }
        #expect(fixture.window.makeFirstResponder(fixture.row))
        for modifiers: NSEvent.ModifierFlags in [.command, .control, .option, .shift] {
            #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(modifiers: modifiers), in: fixture.window, owner: fixture.owner) { Issue.record("Captured modified Space"); return true } != nil)
        }
        #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(key: 0), in: fixture.window, owner: fixture.owner) { Issue.record("Captured another key"); return true } != nil)
        #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(), in: fixture.window, owner: fixture.owner) { false } != nil)
    }
    @Test func hiddenListDoesNotCaptureSpace() throws {
        let fixture = KeyboardFixture()
        defer { fixture.window.close() }
        #expect(fixture.window.makeFirstResponder(fixture.row))
        fixture.owner.isHidden = true
        #expect(SFTPPreviewKeyboardMonitor.handle(try fixture.event(), in: fixture.window, owner: fixture.owner) { Issue.record("Captured hidden list"); return true } != nil)
    }
}
