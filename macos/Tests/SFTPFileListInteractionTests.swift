import AppKit
import SwiftUI
import Testing
@testable import Ghostty

@MainActor @Suite(.serialized) struct SFTPFileListInteractionTests {
    private struct Content: View {
        let value: Int
        var body: some View { Text("\(value)") }
    }

    @Test func hostUpdatesOnlyForListChanges() {
        _ = NSApplication.shared
        let rows = UUID(), selection = UUID()
        let initial = SFTPFileListVersion(rows: rows, selection: selection, isLoading: false)
        let host = SFTPFileListHost(content: Content(value: 1), version: initial)
        host.update(content: Content(value: 2), version: initial)
        #expect(host.rootView.value == 1)
        let selected = SFTPFileListVersion(rows: rows, selection: UUID(), isLoading: false)
        host.update(content: Content(value: 3), version: selected)
        #expect(host.rootView.value == 3)
        host.update(content: Content(value: 4), version: .init(rows: rows, selection: selected.selection, isLoading: true))
        #expect(host.rootView.value == 4)
        host.update(content: Content(value: 5), version: .init(rows: UUID(), selection: selected.selection, isLoading: true))
        #expect(host.rootView.value == 5)
    }

    @Test func nativeHostedListExposesVisibleRowTargets() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let names = [Data("first.txt".utf8), Data("second.txt".utf8)]
        var selected: Set<Data> = [names[0]]
        let content = List(selection: Binding(get: { selected }, set: { selected = $0 })) {
            ForEach(names, id: \.self) { name in
                HStack { Text(String(data: name, encoding: .utf8) ?? "File"); Spacer() }
                    .background(SFTPFileRowAnchor(filename: name)).tag(name)
            }
        }.listStyle(.plain)
        let host = SFTPFileListHost(content: content, version: .init(rows: UUID(), selection: UUID(), isLoading: false))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        host.frame = NSRect(x: 20, y: 20, width: 360, height: 250)
        container.addSubview(host)
        window.contentView = container
        func markers(_ view: NSView) -> [SFTPFileRowAnchor.Marker] {
            if let marker = view as? SFTPFileRowAnchor.Marker { return [marker] }
            return view.subviews.flatMap { markers($0) }
        }
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            if markers(host).count == names.count { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let rows = markers(host)
        #expect(Set(rows.map(\.filename)) == Set(names))
        for row in rows {
            let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 0))
            #expect(SFTPFileListMouseMonitor.target(event, in: window, owner: host) == row.filename)
        }
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.compactMap { table(in: $0) }.first
        }
        let list = try #require(table(in: host))
        let first = try #require(rows.first { $0.filename == names[0] })
        let point = first.convert(NSPoint(x: first.bounds.midX, y: first.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        window.makeFirstResponder(nil)
        #expect(window.firstResponder !== list)
        SFTPFileListMouseMonitor().observe(down, in: window, owner: host) { _ in Issue.record("Single click opened a file") }
        #expect(window.firstResponder === list)
        func key(_ code: UInt16, characters: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        // Exercise the actual SwiftUI/AppKit list, not a stand-in responder.
        list.keyDown(with: try key(125, characters: "\u{f701}"))
        for _ in 0..<50 {
            if selected == [names[1]] { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(selected == [names[1]])
        host.update(content: content, version: .init(rows: host.version.rows, selection: UUID(), isLoading: false))
        host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === list)
        var previews = 0
        #expect(SFTPPreviewKeyboardMonitor.handle(try key(49, characters: " "), in: window, owner: host) { previews += 1; return true } == nil)
        #expect(previews == 1)
        list.keyDown(with: try key(126, characters: "\u{f700}"))
        for _ in 0..<50 {
            if selected == [names[0]] { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(selected == [names[0]])
        let input = NSTextField(frame: NSRect(x: 20, y: 275, width: 200, height: 20))
        container.addSubview(input)
        window.makeFirstResponder(input)
        let editor = window.firstResponder
        let inputPoint = input.convert(NSPoint(x: 10, y: 10), to: nil)
        let inputClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: inputPoint, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        SFTPFileListMouseMonitor().observe(inputClick, in: window, owner: host) { _ in Issue.record("Opened an input") }
        #expect(window.firstResponder === editor)
        #expect(SFTPPreviewKeyboardMonitor.handle(try key(49, characters: " "), in: window, owner: host) { Issue.record("Captured input Space"); return true } != nil)
        // Also preserve a future editable control embedded inside the list host.
        input.removeFromSuperview(); input.frame.origin = NSPoint(x: 10, y: 210); host.addSubview(input)
        window.makeFirstResponder(input)
        let embeddedEditor = window.firstResponder
        let embeddedPoint = input.convert(NSPoint(x: 10, y: 10), to: nil)
        let embeddedClick = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: embeddedPoint, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        SFTPFileListMouseMonitor().observe(embeddedClick, in: window, owner: host) { _ in Issue.record("Opened an input") }
        #expect(window.firstResponder === embeddedEditor)
    }

    @Test func doubleClickTargetsRawFilenameWithoutInterceptingNativeHitTesting() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let owner = NSView(frame: NSRect(x: 10, y: 10, width: 200, height: 200))
        window.contentView?.addSubview(owner)
        let first = SFTPFileRowAnchor.Marker(filename: Data("first".utf8))
        let second = SFTPFileRowAnchor.Marker(filename: Data([255, 32]))
        first.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
        second.frame = NSRect(x: 0, y: 30, width: 200, height: 30)
        owner.addSubview(first); owner.addSubview(second)
        func event(clicks: Int = 2, modifiers: NSEvent.ModifierFlags = [], point: NSPoint = NSPoint(x: 20, y: 50), type: NSEvent.EventType = .leftMouseUp) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 0))
        }
        #expect(first.hitTest(.zero) == nil && second.hitTest(.zero) == nil)
        #expect(SFTPFileListMouseMonitor.target(try event(), in: window, owner: owner) == second.filename)
        #expect(SFTPFileListMouseMonitor.target(try event(point: NSPoint(x: 20, y: 20)), in: window, owner: owner) == first.filename)
        // Single clicks, drag events, context clicks and modifier selection stay native.
        for clicks in [0, 1, 3] {
            #expect(SFTPFileListMouseMonitor.target(try event(clicks: clicks), in: window, owner: owner) == nil)
        }
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseDragged, .rightMouseUp] {
            #expect(SFTPFileListMouseMonitor.target(try event(type: type), in: window, owner: owner) == nil)
        }
        for modifier: NSEvent.ModifierFlags in [.command, .shift, .control, .option] {
            #expect(SFTPFileListMouseMonitor.target(try event(modifiers: modifier), in: window, owner: owner) == nil)
        }
        #expect(SFTPFileListMouseMonitor.target(try event(point: NSPoint(x: 20, y: 150)), in: window, owner: owner) == nil)
        #expect(SFTPFileListMouseMonitor.target(try event(point: NSPoint(x: 350, y: 50)), in: window, owner: owner) == nil)
        #expect(SFTPFileListMouseMonitor.target(try event(), in: nil, owner: owner) == nil)
        let monitor = SFTPFileListMouseMonitor()
        var activated: [Data] = []
        func observe(_ event: NSEvent) { monitor.observe(event, in: window, owner: owner) { activated.append($0) } }
        observe(try event(clicks: 1, type: .leftMouseDown)); observe(try event(clicks: 1))
        #expect(activated.isEmpty)
        observe(try event(type: .leftMouseDown)); observe(try event())
        #expect(activated == [second.filename])
        // A double press followed by dragging must never open a file on release.
        observe(try event(type: .leftMouseDown)); observe(try event(type: .leftMouseDragged)); observe(try event())
        #expect(activated.count == 1)
        observe(try event(type: .leftMouseDown)); monitor.stop(); observe(try event())
        #expect(activated.count == 1)
        // Press and release on different rows must not open either row.
        observe(try event(type: .leftMouseDown)); observe(try event(point: NSPoint(x: 20, y: 20)))
        #expect(activated.count == 1)
        second.isHidden = true
        #expect(SFTPFileListMouseMonitor.target(try event(), in: window, owner: owner) == nil)
        second.isHidden = false; owner.isHidden = true
        #expect(SFTPFileListMouseMonitor.target(try event(), in: window, owner: owner) == nil)
    }
}
