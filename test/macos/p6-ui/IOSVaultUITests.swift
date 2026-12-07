import XCTest

final class IOSVaultUITests: XCTestCase {
    @MainActor
    func testRecordConflictAndRotate() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let app = XCUIApplication()
        app.launchEnvironment = [
            "ION_CLOUD_PHASE": "webdav-gui",
            "ION_WEBDAV_FIXTURE": "https://localhost:58723",
            "ION_WEBDAV_DIRECTORY": "/dav/acceptance/",
            "ION_P6_GUI_RESUME": "1",
            "ION_P6_TEST_PASSWORD": env["ION_P6_TEST_PASSWORD"] ?? "PUBLIC-p6-start-pass"
        ]
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let sync = app.buttons["vault.sync.now"].firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 40), app.debugDescription)
        if env["ION_P6_RECORD_DONE"] != "1" {
            sync.tap()
            resolveRecord(app, remoteHost: env["ION_P6_TEST_REMOTE_HOST"] ?? "192.0.2.46")
        }

        let disclosure = app.buttons.matching(NSPredicate(format: "label IN %@", ["Change vault password", "修改库密码"])).firstMatch
        reveal(disclosure, in: app)
        disclosure.tap()
        let password = "PUBLIC-p6-ios-rotated"
        let first = app.secureTextFields["vault.password.new"].firstMatch
        reveal(first, in: app)
        first.tap()
        first.typeText(password)
        let confirm = app.secureTextFields["vault.password.confirm"].firstMatch
        reveal(confirm, in: app)
        confirm.tap()
        confirm.typeText(password)
        let apply = app.buttons["vault.password.apply"].firstMatch
        reveal(apply, in: app)
        XCTAssertTrue(apply.isEnabled)
        apply.tap()
        XCTAssertTrue(first.waitForNonExistence(timeout: 10))
        for _ in 0..<3 where !sync.isHittable { app.swipeDown() }
        XCTAssertTrue(sync.isHittable, app.debugDescription)
        sync.tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS %@",
                                                          "synced", "同步。")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func resolveRecord(_ app: XCUIApplication, remoteHost: String) {
        let choice = app.buttons["vault.sync.choice"].firstMatch
        reveal(choice, in: app)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "192.0.2.41")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", remoteHost)).firstMatch.exists)
        choice.tap()
        let remote = app.buttons.matching(NSPredicate(format: "label IN %@", ["Remote", "Cloud", "云端"])).firstMatch
        XCTAssertTrue(remote.waitForExistence(timeout: 4), app.debugDescription)
        remote.tap()
        let apply = app.buttons["vault.sync.resolve"].firstMatch
        reveal(apply, in: app)
        apply.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, app.debugDescription)
    }
}
