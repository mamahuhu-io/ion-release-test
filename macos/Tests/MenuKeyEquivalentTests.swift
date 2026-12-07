import AppKit
import Testing
@testable import Ghostty

@MainActor
@Suite(.serialized)
struct MenuKeyEquivalentTests {
    @MainActor private final class ActionSpy: NSObject {
        var calls = 0
        @objc func openSettings(_ sender: Any?) { calls += 1 }
    }

    @MainActor private final class Fixture {
        let menu = NSMenu(title: "Test application")
        let item = NSMenuItem(title: "Settings…", action: #selector(ActionSpy.openSettings(_:)), keyEquivalent: ",")
        let spy = ActionSpy()

        init() {
            _ = NSApplication.shared
            menu.autoenablesItems = false
            item.target = spy
            item.keyEquivalentModifierMask = .command
            menu.addItem(item)
        }
    }

    private func event(_ modifiers: NSEvent.ModifierFlags, character: String = ",", type: NSEvent.EventType = .keyDown) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                     timestamp: 1, windowNumber: 0, context: nil,
                                     characters: character, charactersIgnoringModifiers: character,
                                     isARepeat: false, keyCode: 43))
    }

    @Test func commandCommaPerformsSettingsMenuAction() throws {
        let fixture = Fixture()
        #expect(fixture.item.performMatchingKeyEquivalent(with: try event(.command)))
        #expect(fixture.spy.calls == 1)
        #expect(fixture.item.performMatchingKeyEquivalent(with: try event([.command, .capsLock])))
        #expect(fixture.spy.calls == 2)
    }

    @Test func reloadAndOtherModifiedKeysAreNotConsumed() throws {
        let fixture = Fixture()
        let modifiers: [NSEvent.ModifierFlags] = [[], .control, [.command, .shift], [.command, .option], [.command, .control]]
        for flags in modifiers {
            #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(flags)))
        }
        #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(.command, character: "x")))
        #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(.command, type: .keyUp)))
        #expect(fixture.spy.calls == 0)
    }

    @Test func disabledOrDetachedMenuItemsDoNotExecute() throws {
        let fixture = Fixture()
        fixture.item.isEnabled = false
        #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(.command)))
        fixture.item.isEnabled = true
        fixture.menu.removeItem(fixture.item)
        #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(.command)))
        #expect(fixture.spy.calls == 0)
    }

    @Test func followsTheCurrentMenuShortcut() throws {
        let fixture = Fixture()
        fixture.item.keyEquivalent = "s"
        fixture.item.keyEquivalentModifierMask = [.command, .option]
        #expect(!fixture.item.performMatchingKeyEquivalent(with: try event(.command)))
        #expect(fixture.item.performMatchingKeyEquivalent(with: try event([.command, .option], character: "s")))
        #expect(fixture.spy.calls == 1)
    }
}
