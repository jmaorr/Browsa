import XCTest

/// Settings › App Icon, through to iOS changing the icon and changing it back.
@MainActor
final class AppIconUITests: XCTestCase {
    private var app: XCUIApplication!
    private var use: XCUIElement { app.buttons["useAppIcon"] }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "1", "--posture", "folded"]
        openPage()
    }

    private func openPage() {
        app.launch()
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["tabGridMore"].waitForExistence(timeout: 5))
        app.buttons["tabGridMore"].tap()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 3))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["appIconRow"].waitForExistence(timeout: 3))
        app.buttons["appIconRow"].tap()
        XCTAssertTrue(use.waitForExistence(timeout: 3))
    }

    /// iOS says so itself when an icon changes, in an alert that belongs to the system on some versions.
    private func dismissSystemNote() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for alert in [app.alerts.firstMatch, system.alerts.firstMatch] where alert.waitForExistence(timeout: 3) {
            XCTAssertFalse(alert.label.contains("couldn't"), alert.label)
            alert.buttons.firstMatch.tap()
            return
        }
    }

    private func pick(_ names: String...) {
        for name in names { app.buttons[name].firstMatch.tap() }
        XCTAssertTrue(use.isEnabled)
        use.tap()
        dismissSystemNote()
        let inUse = expectation(for: NSPredicate(format: "label == 'In Use' AND enabled == false"), evaluatedWith: use)
        wait(for: [inUse], timeout: 5)
    }

    func testAnIconIsUsedKeptAndPutBack() {
        // A run that stopped halfway leaves its icon behind.
        app.buttons["Standard"].firstMatch.tap()
        if use.isEnabled { pick("Standard") }

        pick("Blue", "Switchback")
        app.terminate()
        openPage()
        XCTAssertFalse(use.isEnabled, "The icon wasn't remembered")
        XCTAssertEqual(app.descendants(matching: .any)["appIconPreview"].firstMatch.value as? String, "Switchback, Blue")
        pick("Standard")
    }
}
