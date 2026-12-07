import XCTest

final class SSHWebDAVAcceptanceUITests: XCTestCase {
    @MainActor
    func testRecordConflictAndRotate() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let fixture = environment["ION_WEBDAV_FIXTURE"],
              let certificate = environment["ION_DAV_TEST_CA"],
              let password = environment["ION_P6_TEST_PASSWORD"] else {
            throw XCTSkip("An isolated P6 fixture is required.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let recordDone = environment["ION_P6_RECORD_DONE"] == "1"
        app.launchArguments = ["--ion-p6-webdav-ui", "-AppleLanguages", "(en)"]
        app.launchEnvironment = [
            "ION_WEBDAV_FIXTURE": fixture, "ION_DAV_TEST_CA": certificate,
            "ION_P6_TEST_PASSWORD": password, "ION_P6_RECORD_DONE": recordDone ? "1" : "0",
        ]
        app.launch()
        app.activate()
        let window = app.windows["Ion P6 Isolated Vault"]
        let syncPage = window.radioButtons["Sync"].firstMatch
        XCTAssertTrue(syncPage.waitForExistence(timeout: 25), app.debugDescription)
        let sync = window.buttons["Sync Now"]
        if !recordDone {
            syncPage.click()
            XCTAssertTrue(sync.waitForExistence(timeout: 5), app.debugDescription)
            sync.click()
            resolveRecord(window: window, app: app)
        }
        window.radioButtons["Security"].firstMatch.click()
        for id in ["vault.password.new", "vault.password.confirm"] {
            let field = window.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            field.click()
            field.typeText("PUBLIC-p6-macos-rotated")
        }
        let change = window.buttons["Change Password"]
        XCTAssertTrue(change.isEnabled)
        change.click()
        window.radioButtons["Sync"].firstMatch.click()
        sync.click()
        XCTAssertTrue(window.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@",
                                                               "up to date", "up to date")).firstMatch
            .waitForExistence(timeout: 12), app.debugDescription)
    }

    @MainActor
    private func resolveRecord(window: XCUIElement, app: XCUIApplication) {
        let apply = window.buttons["Apply Choices and Sync"]
        XCTAssertTrue(apply.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(apply.isEnabled)
        XCTAssertTrue(hasHost(window, ["192.0.2.43", "192.0.2.48"]), app.debugDescription)
        XCTAssertTrue(hasHost(window, ["192.0.2.44", "192.0.2.47"]), app.debugDescription)
        let picker = window.popUpButtons.firstMatch
        XCTAssertTrue(picker.exists, app.debugDescription)
        picker.click()
        app.menuItems["This Mac"].firstMatch.click()
        apply.click()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 12))
    }

    @MainActor
    private func hasHost(_ window: XCUIElement, _ addresses: [String]) -> Bool {
        addresses.contains { address in
            window.staticTexts.containing(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", address, address))
                .firstMatch.exists
        }
    }
}
