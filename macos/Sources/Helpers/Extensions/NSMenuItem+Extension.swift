import AppKit

extension NSMenuItem {
    /// Dispatch an application menu shortcut before a focused terminal can
    /// consume it. Match the current menu item, including all shortcut modifiers.
    @MainActor
    func performMatchingKeyEquivalent(with event: NSEvent) -> Bool {
        let shortcutModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        guard event.type == .keyDown,
              !keyEquivalent.isEmpty,
              event.charactersIgnoringModifiers?.lowercased() == keyEquivalent.lowercased(),
              event.modifierFlags.intersection(shortcutModifiers) == keyEquivalentModifierMask.intersection(shortcutModifiers),
              let menu else { return false }

        menu.update()
        let index = menu.index(of: self)
        guard isEnabled, index >= 0 else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// Sets the image property from a symbol if we want images on our menu items.
    func setImageIfDesired(systemSymbolName symbol: String) {
        // We only set on macOS 26 when icons on menu items became the norm.
        if #available(macOS 26, *) {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        }
    }
}
