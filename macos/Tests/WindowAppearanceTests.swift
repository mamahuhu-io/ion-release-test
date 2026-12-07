import AppKit
import Testing
@testable import Ghostty

@MainActor
struct WindowAppearanceTests {
    private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func automaticUsesGlobalForSettingsAndTheOwnedTerminalForPopups() {
        let coordinator = WindowAppearanceCoordinator(observeSheets: false)
        let settings = window(), source = window(), other = window(), popup = window()
        defer { [settings, source, other, popup].forEach { $0.close() } }
        let id = UUID()
        source.appearance = NSAppearance(named: .darkAqua)
        other.appearance = NSAppearance(named: .aqua)
        coordinator.terminalWindow = { $0 == id ? source : other }
        coordinator.configure(mode: "auto", applicationAppearance: NSAppearance(named: .aqua))
        coordinator.bind(settings)
        coordinator.bind(popup, surfaceID: id)
        #expect(settings.appearance?.name == .aqua)
        #expect(popup.appearance?.name == .darkAqua)
        other.appearance = NSAppearance(named: .darkAqua)
        coordinator.refresh()
        #expect(popup.appearance?.name == .darkAqua)
        source.appearance = NSAppearance(named: .aqua)
        coordinator.refresh()
        #expect(popup.appearance?.name == .aqua)
        coordinator.terminalWindow = { _ in nil }
        coordinator.configure(mode: "auto", applicationAppearance: NSAppearance(named: .darkAqua))
        #expect(popup.appearance?.name == .darkAqua)
    }

    @Test func explicitPoliciesOverrideTerminalAndSystemClearsForcedAppearance() {
        let coordinator = WindowAppearanceCoordinator(observeSheets: false)
        let source = window(), popup = window()
        defer { source.close(); popup.close() }
        source.appearance = NSAppearance(named: .darkAqua)
        coordinator.bind(popup, source: source)
        coordinator.configure(mode: "light", applicationAppearance: NSAppearance(named: .darkAqua))
        #expect(popup.appearance?.name == .aqua)
        coordinator.configure(mode: "dark", applicationAppearance: NSAppearance(named: .aqua))
        #expect(popup.appearance?.name == .darkAqua)
        coordinator.configure(mode: "system", applicationAppearance: NSAppearance(named: .darkAqua))
        #expect(popup.appearance == nil)
    }

    @Test func switchingAppearancePreservesInputAndViewIdentityIncludingNestedDialogs() {
        let coordinator = WindowAppearanceCoordinator(observeSheets: false)
        let source = window(), popup = window(), dialog = window()
        defer { source.close(); popup.close(); dialog.close() }
        let content = NSView(frame: popup.contentLayoutRect)
        let field = NSTextField(string: "unsaved/path and exclusions/**")
        content.addSubview(field); popup.contentView = content
        let originalContent = popup.contentView
        coordinator.bind(popup, source: source)
        coordinator.bind(dialog, source: popup)
        for mode in ["auto", "dark", "light", "system", "auto"] {
            source.appearance = NSAppearance(named: mode == "auto" ? .aqua : .darkAqua)
            coordinator.configure(mode: mode, applicationAppearance: NSAppearance(named: .darkAqua))
            #expect(popup.contentView === originalContent)
            #expect(field.stringValue == "unsaved/path and exclusions/**")
            #expect(dialog.appearance?.name == popup.appearance?.name)
        }
    }

    @Test func sourceBindingDoesNotRetainClosedOperationWindows() {
        let coordinator = WindowAppearanceCoordinator(observeSheets: false)
        weak var released: NSWindow?
        autoreleasepool {
            let popup = window()
            coordinator.bind(popup)
            released = popup
            popup.close()
        }
        #expect(released == nil)
        coordinator.refresh()
    }

    @Test func configurationWindowsKeepFixedSizeAndOnlyTheCloseControl() {
        let settings = window(), hosts = window()
        defer { settings.close(); hosts.close() }
        for (window, size) in [(settings, AuxiliaryWindowChrome.settingsSize), (hosts, AuxiliaryWindowChrome.hostsSize)] {
            window.styleMask.insert([.closable, .resizable, .miniaturizable])
            window.collectionBehavior = .fullScreenPrimary
            if window === hosts { AuxiliaryWindowChrome.applyToHostManager(window) } else { AuxiliaryWindowChrome.apply(to: window, contentSize: size) }
            #expect(!window.styleMask.contains(.resizable))
            #expect(!window.styleMask.contains(.miniaturizable))
            #expect(window.styleMask.contains(.fullSizeContentView))
            #expect(window.titlebarAppearsTransparent)
            if window === hosts {
                #expect(window.titleVisibility == .hidden)
                #expect(window.titlebarSeparatorStyle == .none)
                #expect(window.isMovableByWindowBackground)
            }
            #expect(window.collectionBehavior.contains(.fullScreenNone))
            #expect(!window.collectionBehavior.contains(.fullScreenPrimary))
            #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden != false)
            #expect(window.standardWindowButton(.zoomButton)?.isHidden != false)
            #expect(window.standardWindowButton(.closeButton)?.isEnabled == true)
            let expectedContent = size
            #expect(window.contentMinSize == expectedContent)
            #expect(window.contentMaxSize == expectedContent)
            #expect(window.contentRect(forFrameRect: window.frame).size == expectedContent)
            if window === hosts { #expect(window.frame.size == size) }
            #expect(window.isMovable)
        }
    }

    @Test func applyingWindowChromeKeepsContentInputAndAppearance() {
        let window = window()
        defer { window.close() }
        let content = NSView(frame: window.contentLayoutRect)
        let field = NSTextField(string: "unsaved setting")
        content.addSubview(field)
        window.contentView = content
        window.appearance = NSAppearance(named: .darkAqua)
        for _ in 0..<2 {
            AuxiliaryWindowChrome.apply(to: window, contentSize: AuxiliaryWindowChrome.settingsSize)
            #expect(window.contentView === content)
            #expect(field.stringValue == "unsaved setting")
            #expect(window.appearance?.name == .darkAqua)
        }
    }

    @Test func sftpWindowsExposeOnlyTheControlsTheirWorkNeeds() {
        let cases: [(SFTPWindowChrome.Role, (resize: Bool, minimize: Bool, fullScreen: Bool))] = [
            (.transfers, (true, true, false)),
            (.synchronization, (true, false, false)),
            (.text, (true, true, true)),
            (.confirmation, (false, false, false)),
        ]
        for (role, expected) in cases {
            let window = window()
            defer { window.close() }
            window.styleMask.insert([.closable, .miniaturizable, .resizable])
            window.collectionBehavior = .fullScreenPrimary
            let content = NSView(frame: window.contentLayoutRect)
            let field = NSTextField(string: "unsaved sync exclusions")
            content.addSubview(field)
            window.contentView = content
            window.appearance = NSAppearance(named: .darkAqua)
            let originalSize = window.frame.size
            for _ in 0..<2 {
                SFTPWindowChrome.apply(to: window, role: role)
                #expect(window.styleMask.contains(.resizable) == expected.resize)
                #expect(window.styleMask.contains(.miniaturizable) == expected.minimize)
                #expect(window.collectionBehavior.contains(.fullScreenPrimary) == expected.fullScreen)
                #expect(window.collectionBehavior.contains(.fullScreenNone) == !expected.fullScreen)
                #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden != expected.minimize)
                #expect(window.standardWindowButton(.zoomButton)?.isHidden != expected.fullScreen)
                #expect(window.standardWindowButton(.closeButton)?.isEnabled == true)
                #expect(window.contentView === content && field.stringValue == "unsaved sync exclusions")
                #expect(window.appearance?.name == .darkAqua)
                #expect(window.frame.size == originalSize)
            }
        }
    }

    @Test func growingSyncWindowsGivesExtraHeightToThePreview() {
        #expect(SFTPWindowChrome.syncControlsHeight(measured: 180, available: 700) == 180)
        #expect(SFTPWindowChrome.syncControlsHeight(measured: 500, available: 600) == 228)
        #expect(SFTPWindowChrome.syncControlsHeight(measured: 500, available: 1000) == 300)
        #expect(SFTPWindowChrome.syncControlsHeight(measured: 500, available: 1500) == 300)
    }

}
