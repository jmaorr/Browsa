import XCTest

/// The outer display's tab gallery. Scrolling must win over swiping and opening.
@MainActor
final class GalleryUITests: XCTestCase {
    private var app: XCUIApplication!
    private var cards: XCUIElementQuery { app.buttons.matching(identifier: "tabCard") }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "6", "--posture", "folded"]
        app.launch()
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 3))
        sleep(1)
    }

    private func drag(_ card: XCUIElement, by dx: CGFloat, _ dy: CGFloat, velocity: XCUIGestureVelocity) {
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: dx, dy: dy))
        start.press(forDuration: 0.01, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
    }

    func testDiagonalScrollKeepsTabsAndStaysInGallery() {
        let before = cards.count
        drag(cards.element(boundBy: 0), by: 170, -110, velocity: .fast)
        sleep(1)
        XCTAssertTrue(app.buttons["Done"].exists, "The scroll left the gallery")
        XCTAssertEqual(cards.count, before, "The scroll closed a tab")
    }

    func testLeftSwipeClosesATab() {
        let before = cards.count
        // The right-hand column, which has room to travel left on screen.
        drag(cards.element(boundBy: 1), by: -130, 0, velocity: .default)
        sleep(1)
        XCTAssertEqual(cards.count, before - 1)
    }

    func testShortAndRightSwipesCloseNothing() {
        let before = cards.count
        drag(cards.element(boundBy: 0), by: -40, 0, velocity: .slow)
        sleep(1)
        drag(cards.element(boundBy: 0), by: 130, 0, velocity: .default)
        sleep(1)
        XCTAssertEqual(cards.count, before)
    }

    /// The tabs button turns into a tick (labelled Done) while the gallery is up.
    func testTabsButtonClosesGalleryAndGutterStaysUsable() {
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 3))
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        app.buttons["New Tab"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["Done"].exists, "The gallery stayed up behind the new tab sheet")
    }

    func testSettingsOpensFromTabMenu() {
        app.buttons["tabGridMore"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["tabGridMore"].waitForExistence(timeout: 3))
    }
}

/// The gallery where the buttons are in a bar at the bottom: an iPhone, and a Duo in full width.
@MainActor
final class GalleryBarUITests: XCTestCase {
    private var app: XCUIApplication!
    private var cards: XCUIElementQuery { app.buttons.matching(identifier: "tabCard") }

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "12", "--with-library", "--posture", "folded",
                               "-duoLayout", "fullWidth", "-duoLayoutWelcomeSeen", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 10))
        sleep(1)
    }

    func testTabsAndPlusStayWhereTheyWere() {
        let tabs = app.buttons["Tabs"].frame, plus = app.buttons["New Tab"].firstMatch.frame
        app.buttons["Tabs"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        sleep(1)
        XCTAssertEqual(app.buttons["Done"].frame.midX, tabs.midX, accuracy: 1)
        XCTAssertEqual(app.buttons["Done"].frame.midY, tabs.midY, accuracy: 1)
        XCTAssertEqual(app.buttons["New Tab"].firstMatch.frame.midX, plus.midX, accuracy: 1)
        XCTAssertEqual(app.buttons["New Tab"].firstMatch.frame.midY, plus.midY, accuracy: 1)
        // The Spaces are at the left, clear of the buttons.
        XCTAssertLessThan(app.buttons["Private"].firstMatch.frame.maxX, tabs.minX)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 3))
    }

    /// Opening on a card in the right-hand column once left the grid against the edge of the screen.
    func testGridOpensInsideItsMarginsOnARightHandCard() throws {
        app.buttons["Tabs"].tap()
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 3))
        sleep(1)
        let margin = cards.element(boundBy: 0).frame.minX
        XCTAssertGreaterThan(margin, 8)
        let current = app.buttons.matching(NSPredicate(format: "identifier == 'tabCard' AND value == 'Current tab'")).firstMatch
        // One near the top, then one further down, which the gallery has to scroll to.
        for scrolls in [0, 2] {
            for _ in 0..<scrolls { app.swipeUp(velocity: .slow) }
            sleep(1)
            let middle = app.frame.height / 2
            let card = try XCTUnwrap(cards.allElementsBoundByIndex.filter { $0.frame.minX > app.frame.midX - 20 }
                .min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) }, "No card in the right-hand column")
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 3))
            sleep(1)
            app.buttons["Tabs"].tap()
            XCTAssertTrue(current.waitForExistence(timeout: 3), "The gallery didn't open on the current tab")
            sleep(1)
            XCTAssertTrue(app.frame.contains(CGPoint(x: current.frame.midX, y: current.frame.midY)), "The current tab isn't on screen")
            XCTAssertEqual(current.frame.maxX, app.frame.width - margin, accuracy: 1, "The grid opened scrolled sideways")
            // Away to another Space and back, which scrolls to the current tab's card again.
            app.buttons["Work"].firstMatch.tap()
            sleep(1)
            app.buttons["Personal"].firstMatch.tap()
            XCTAssertTrue(current.waitForExistence(timeout: 3), "Coming back to the Space didn't show its current tab")
            sleep(1)
            XCTAssertTrue(app.frame.contains(CGPoint(x: current.frame.midX, y: current.frame.midY)), "The current tab isn't on screen")
            XCTAssertEqual(current.frame.maxX, app.frame.width - margin, accuracy: 1, "Changing Space scrolled the grid sideways")
        }
    }

    /// A tab opened from a favourite has no card, so the gallery opens at the top instead. That once left it
    /// scrolled past the favourites, and sideways against the edge of the screen.
    func testGridOpensInsideItsMarginsFromAFavourite() {
        app.buttons["Tabs"].tap()
        let tile = app.buttons["one.example"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 3))
        sleep(1)
        for _ in 0..<4 where !tile.isHittable { app.swipeDown(); sleep(1) }
        let margin = tile.frame.minX
        XCTAssertGreaterThan(margin, 8)
        for _ in 0..<2 {
            tile.tap()
            XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 3))
            sleep(1)
            app.buttons["Tabs"].tap()
            XCTAssertTrue(tile.waitForExistence(timeout: 3))
            sleep(1)
            XCTAssertEqual(tile.value as? String, "Current tab")
            XCTAssertEqual(tile.frame.minX, margin, accuracy: 1, "The gallery opened scrolled sideways")
        }
    }
}

/// Holding the tabs button lists recent tabs, and picking one switches to it.
@MainActor
final class RecentTabsUITests: XCTestCase {
    func testHoldingTabsButtonSwitchesTab() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "3", "--posture", "folded"]
        app.launch()
        let tabs = app.buttons["Tabs"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Tab 3"].waitForExistence(timeout: 5))
        tabs.press(forDuration: 1)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Tab 1'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()
        XCTAssertTrue(app.staticTexts["Tab 1"].waitForExistence(timeout: 5))
    }
}

/// The inner display. Quick sidebar toggles once left the page out of place.
@MainActor
final class SidebarUITests: XCTestCase {
    func testPageReturnsToFullWidthAfterRapidToggles() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "2", "--posture", "unfolded"]
        app.launch()
        let toggle = app.buttons["Toggle Sidebar"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        sleep(1)
        let before = page.frame

        for _ in 0..<4 { toggle.tap() }
        sleep(2)

        XCTAssertEqual(page.frame.minX, before.minX, accuracy: 1)
        XCTAssertEqual(page.frame.width, before.width, accuracy: 1)
    }
}
