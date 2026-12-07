import AppKit
import Foundation
import Testing
@testable import Ghostty

struct AppleLocalizationRuntimeTests {
    @MainActor
    @Test func aboutMenuOpensWindow() throws {
        let appMenu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let aboutItem = try #require(appMenu.items.first { $0.action == #selector(AppDelegate.showAbout(_:)) })
        let action = try #require(aboutItem.action)
        let controller = AboutController.shared
        defer { controller.hide() }

        #expect(aboutItem.title == L10n.tr("About Ion"))
        #expect(NSApp.sendAction(action, to: aboutItem.target, from: aboutItem))
        #expect(controller.window?.isVisible == true)
    }

    @Test func usesRequestedLanguageWithoutChangingPersistentPreferences() throws {
        guard let requested = ProcessInfo.processInfo.environment["ION_TEST_LANGUAGE"],
              !requested.isEmpty else { return } // Native Xcode runs may follow the system.
        let language = try #require(AppLanguage(rawValue: requested))
        #expect(L10n.language == language)
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        #expect(arguments[AppLanguage.preferenceKey] as? String == requested)
        for (key, expected) in LocalizationExpectations.table(for: language.rawValue) {
            #expect(L10n.string(key) == expected)
        }
        #expect(L10n.bundle.bundlePath.contains("\(language.rawValue).lproj"))
    }
}
