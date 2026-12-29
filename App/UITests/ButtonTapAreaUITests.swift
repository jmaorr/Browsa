import XCTest

/// The floating glass buttons answer a tap anywhere on the glass, not only on the icon in the middle.
@MainActor
final class ButtonTapAreaUITests: XCTestCase {
    private var app: XCUIApplication!

    private func launch(posture: String) {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "3", "--posture", posture,
                               "-duoLayout", "fullWidth", "-duoLayoutWelcomeSeen", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["New Tab"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
    }

    /// Well inside the 48-point circle, and clear of the icon.
    private static let edges = [CGVector(dx: 18, dy: 0), CGVector(dx: -18, dy: 0), CGVector(dx: 0, dy: 18), CGVector(dx: 0, dy: -18)]

    private func tap(_ button: XCUIElement, _ offset: CGVector) {
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(offset).tap()
    }

    func testTabsAnswersAtItsEdges() {
        launch(posture: "folded")
        for edge in Self.edges {
            tap(app.buttons["Tabs"], edge)
            let opened = app.buttons["Done"].waitForExistence(timeout: 2)
            XCTAssertTrue(opened, "Tabs ignored a tap at \(edge)")
            guard opened else { continue }
            sleep(1)
            tap(app.buttons["Done"], edge)
            XCTAssertTrue(app.buttons["Tabs"].waitForExistence(timeout: 2), "The tick ignored a tap at \(edge)")
            sleep(1)
        }
    }

    func testPlusAndCloseAnswerAtTheirEdges() {
        launch(posture: "folded")
        for edge in Self.edges {
            tap(app.buttons["New Tab"].firstMatch, edge)
            let close = app.buttons["Close"].firstMatch
            let opened = close.waitForExistence(timeout: 2)
            XCTAssertTrue(opened, "Plus ignored a tap at \(edge)")
            guard opened else { continue }
            sleep(1)
            tap(close, edge)
            let closed = close.waitForNonExistence(timeout: 2)
            XCTAssertTrue(closed, "Close ignored a tap at \(edge)")
            if !closed { close.tap() }
            sleep(1)
        }
    }

    /// A near miss on a card's cross once opened the card instead of closing it.
    func testCardCloseAnswersAtItsEdges() {
        launch(posture: "folded")
        app.buttons["Tabs"].tap()
        let cards = app.buttons.matching(identifier: "tabCard")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 3))
        for corner in [CGVector(dx: 17, dy: 17), CGVector(dx: -17, dy: 0)] {
            sleep(1)
            let before = cards.count
            // The cross is centred 22 points in from the card's top right corner.
            cards.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0))
                .withOffset(CGVector(dx: -22 + corner.dx, dy: 22 + corner.dy)).tap()
            sleep(1)
            XCTAssertTrue(app.buttons["Done"].exists, "A tap at \(corner) opened the card")
            XCTAssertEqual(cards.count, before - 1, "The cross ignored a tap at \(corner)")
            if !app.buttons["Done"].exists { app.buttons["Tabs"].tap() }
        }
    }

    /// Closing cards once left the grid scrolled up and sideways, against the edge of the screen.
    func testClosingCardsLeavesTheGridWhereItWas() {
        launch(posture: "folded")
        app.buttons["Tabs"].tap()
        let cards = app.buttons.matching(identifier: "tabCard")
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 3))
        sleep(1)
        let place = cards.firstMatch.frame.origin
        for left in [2, 1] {
            cards.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0)).withOffset(CGVector(dx: -22, dy: 22)).tap()
            sleep(1)
            XCTAssertEqual(cards.count, left)
            XCTAssertEqual(cards.firstMatch.frame.minX, place.x, accuracy: 1, "\(left) left: the grid moved sideways")
            XCTAssertEqual(cards.firstMatch.frame.minY, place.y, accuracy: 1, "\(left) left: the grid scrolled")
        }
    }

    /// A near miss on Reload once opened the address instead.
    func testReloadAnswersAtItsEdges() {
        launch(posture: "folded")
        let reload = app.buttons.matching(NSPredicate(format: "identifier IN {'arrow.clockwise', 'xmark'}")).firstMatch
        XCTAssertTrue(reload.exists)
        for edge in [CGVector(dx: 13, dy: 0), CGVector(dx: -13, dy: 0), CGVector(dx: 0, dy: 13), CGVector(dx: 0, dy: -13)] {
            tap(reload, edge)
            let close = app.buttons["Close"].firstMatch
            let opened = close.waitForExistence(timeout: 1)
            XCTAssertFalse(opened, "A tap at \(edge) opened the address")
            if opened { close.tap(); sleep(1) }
        }
    }

    /// The bar on a big screen: an iPad, or a Duo unfolded in portrait.
    func testSidebarButtonAnswersAtItsEdges() {
        launch(posture: "unfolded")
        let sidebar = app.buttons["Toggle Sidebar"].firstMatch, space = app.buttons["Personal"].firstMatch
        // In portrait the sidebar waits off the left of the screen, and covers its own button once it's in.
        // Beside the page, in landscape, it's shown to begin with.
        for edge in Self.edges {
            let wasShown = space.exists && space.frame.minX >= 0
            tap(sidebar, edge)
            sleep(1)
            let isShown = space.exists && space.frame.minX >= 0
            XCTAssertNotEqual(isShown, wasShown, "The sidebar button ignored a tap at \(edge)")
            if isShown, app.frame.width < app.frame.height {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.4)).tap()
                sleep(1)
            }
        }
    }

    /// Holding still opens the menu.
    func testHoldingPlusOffersItsMenu() {
        launch(posture: "folded")
        app.buttons["New Tab"].firstMatch.press(forDuration: 1)
        XCTAssertTrue(app.buttons["New Private Tab"].waitForExistence(timeout: 3))
    }
}
