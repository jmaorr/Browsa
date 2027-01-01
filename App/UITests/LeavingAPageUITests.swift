import Network
import XCTest

/// Leaving a page for another app, for the tab it came from, and for a page that didn't load.
@MainActor
final class LeavingAPageUITests: XCTestCase {
    private var listener: NWListener!
    private var app: XCUIApplication!

    /// Nothing opens browsa-nothing: links, so saying Open shows Browsa's own message and the test stays in the app.
    nonisolated private static let page = """
    <!doctype html><meta name=viewport content='width=device-width'><title>Start</title>
    <style>body{font:20px system-ui;margin:16px}a,button{display:block;font:inherit;padding:12px 0}</style>
    <a href='browsa-nothing:1'>App link</a><a href='browsa-nothing:2' target=_blank>App link in a new tab</a>
    <button onclick="location = 'browsa-nothing:3'">Page opens the app</button>
    <a href='/second' target=_blank>New tab</a><a href='/broken'>Broken</a>
    """
    /// Until this is set, the site hangs up on anyone asking for /broken.
    nonisolated(unsafe) private static var isFixed = false

    override func setUp() async throws {
        continueAfterFailure = false
        Self.isFixed = false
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // Browsa tries https first. That doesn't start with GET, so it's turned away.
                guard let data, data.starts(with: Data("GET ".utf8)) else { return connection.cancel() }
                let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                if path == "/broken", !Self.isFixed { return connection.cancel() }
                let body = path == "/" ? Self.page : "<!doctype html><meta name=viewport content='width=device-width'>"
                    + "<title>Other</title><p>This is \(path)</p>"
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "The site is up")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)

        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "1", "--posture", "folded",
                               "-duoLayout", "fullWidth", "-duoLayoutWelcomeSeen", "YES"]
        app.launch()
        app.buttons["New Tab"].firstMatch.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        for key in "localhost:\(try XCTUnwrap(listener.port?.rawValue))" { app.typeText(String(key)) }
        app.typeText("\n")
        XCTAssertTrue(app.links["App link"].waitForExistence(timeout: 10), "The page didn't open")
    }

    override func tearDown() async throws { listener.cancel() }

    private var question: XCUIElement { app.alerts["Allow localhost to open another app?"] }
    private var noApp: XCUIElement { app.staticTexts["No app here opens browsa-nothing links"] }

    func testAlwaysOpenIsAskedOnce() {
        app.links["App link"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Browsa didn't ask")
        question.buttons["Always Open"].tap()
        XCTAssertTrue(noApp.waitForExistence(timeout: 5), "Browsa didn't try to open it")
        XCTAssertTrue(noApp.waitForNonExistence(timeout: 5))
        app.links["App link"].tap()
        XCTAssertTrue(noApp.waitForExistence(timeout: 5), "Browsa didn't try to open it")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Asked again")
    }

    func testAPageToldNotNowCantAskAgainByItself() {
        app.buttons["Page opens the app"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Browsa didn't ask")
        question.buttons["Not Now"].tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        app.buttons["Page opens the app"].tap()
        XCTAssertFalse(question.waitForExistence(timeout: 3), "The page asked again by itself")
        XCTAssertFalse(noApp.exists, "Opened without an answer")
        app.links["App link"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Tapping the link should ask")
    }

    func testAnAppLinkInANewTabLeavesNoEmptyTab() {
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "2 open")
        app.links["App link in a new tab"].tap()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Browsa didn't ask")
        question.buttons["Not Now"].tap()
        XCTAssertTrue(app.links["App link"].waitForExistence(timeout: 5), "The empty tab is still showing")
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "2 open")
    }

    func testBackInALinksTabReturnsToWhereItCameFrom() {
        XCTAssertFalse(app.buttons["Back"].firstMatch.isEnabled)
        app.links["New tab"].tap()
        XCTAssertTrue(app.staticTexts["This is /second"].waitForExistence(timeout: 10), "The link didn't open")
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "3 open")
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(app.links["New tab"].waitForExistence(timeout: 5), "Back didn't return to the first tab")
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "2 open")
        XCTAssertFalse(app.buttons["Back"].firstMatch.isEnabled)
    }

    func testReloadTriesThePageThatFailed() throws {
        app.links["Broken"].tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 15), "No error page")
        Self.isFixed = true
        // The pill's parts all go by the page's name, reload included. Reload is the rightmost.
        let parts = app.buttons.matching(NSPredicate(format: "label IN {'localhost', 'Start', 'Reload'}")).allElementsBoundByIndex
        try XCTUnwrap(parts.max { $0.frame.maxX < $1.frame.maxX }).tap()
        XCTAssertTrue(app.staticTexts["This is /broken"].waitForExistence(timeout: 10), "Reload went to another page")
    }
}
