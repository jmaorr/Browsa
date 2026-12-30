import Network
import XCTest

/// Downloading a file from a link: from the link's own menu, from the page it opens in, and in a new tab.
@MainActor
final class LinkDownloadUITests: XCTestCase {
    private var listener: NWListener!
    private var app: XCUIApplication!

    // MARK: A small site with files on it

    nonisolated private static let page = """
    <!doctype html><meta name=viewport content='width=device-width'><title>Files</title>
    <style>body{font:20px system-ui;margin:16px}a{display:block;padding:16px 0}</style><h1>Files</h1>
    <a href='/notes.txt'>Notes</a><a href='/slow.zip' target=_blank>Slow file</a>
    <a href='/missing.zip' download>Missing file</a>
    """

    nonisolated private static func answer(_ request: String, on connection: NWConnection) {
        func head(_ status: String, _ type: String, _ length: Int, _ more: String = "") -> String {
            "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\n\(more)Connection: close\r\n\r\n"
        }
        func send(_ text: String) {
            connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
        switch request.split(separator: " ").dropFirst().first ?? "" {
        case "/":
            send(head("200 OK", "text/html", page.utf8.count) + page)
        case "/notes.txt":
            send(head("200 OK", "text/plain", 5) + "Hello")
        case "/slow.zip":
            // Five pieces over four seconds, so it's still arriving well after its empty tab has closed.
            let start = head("200 OK", "application/zip", 5, "Content-Disposition: attachment; filename=\"slow.zip\"\r\n")
            connection.send(content: Data((start + "1").utf8), completion: .contentProcessed { _ in })
            for n in 2...5 {
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(n - 1)) {
                    connection.send(content: Data("\(n)".utf8),
                                    completion: .contentProcessed { _ in if n == 5 { connection.cancel() } })
                }
            }
        default:
            send(head("404 Not Found", "text/html", 9) + "Not found")
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // Browsa tries https first. That doesn't start with GET, so it's turned away.
                guard let data, data.starts(with: Data("GET ".utf8)) else { return connection.cancel() }
                Self.answer(String(decoding: data, as: UTF8.self), on: connection)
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
        XCTAssertTrue(app.links["Notes"].firstMatch.waitForExistence(timeout: 10), "The page didn't open")
    }

    override func tearDown() async throws { listener.cancel() }

    // MARK: Helpers

    /// Opens the downloads list and waits for a file whose row starts with `name` (a repeat run adds a number)
    /// and says `text`.
    private func expectDownload(_ name: String, saying text: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons["Downloads"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Nothing downloaded", file: file, line: line)
        button.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", name, text)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "No \(name) saying \(text) in the list", file: file, line: line)
    }

    /// Touches the middle of an element through the Home Screen's driver. The app's own driver first waits for the app
    /// to go still, which it never does while a link's menu is open.
    private func touch(_ element: XCUIElement, holding: TimeInterval = 0.05) {
        let frame = element.frame
        XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).press(forDuration: holding)
    }

    /// Taps until `result` shows: a tap can be lost while a sheet or a page is still settling.
    private func tap(_ element: XCUIElement, untilShowing result: XCUIElement, _ problem: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 {
            if element.exists { touch(element) }
            if result.waitForExistence(timeout: 4) { return }
        }
        XCTFail(problem, file: file, line: line)
    }

    private func openPageMenu() {
        // The pill's parts all go by the page's name, reload included. The address is the leftmost.
        let parts = app.buttons.matching(NSPredicate(format: "label IN {'localhost', 'Files'}")).allElementsBoundByIndex
        guard let address = parts.min(by: { ($0.frame.minX, $0.frame.width) < ($1.frame.minX, $1.frame.width) }) else {
            return XCTFail("No address pill")
        }
        let more = app.buttons["More"].firstMatch
        tap(address, untilShowing: more, "The address sheet didn't open")
        tap(more, untilShowing: app.buttons["Copy Link"].firstMatch, "The page menu didn't open")
    }

    // MARK: Tests

    func testHoldingALinkOffersToDownloadIt() {
        // Only looks at the menu: a second touch would wait for ever. The page menu's test downloads the same way.
        touch(app.links["Notes"].firstMatch, holding: 1.2)
        XCTAssertTrue(app.buttons["Open in New Tab"].waitForExistence(timeout: 5), "Not Browsa's own menu")
        XCTAssertTrue(app.buttons["Download File"].exists)
    }

    func testAFileOpenInThePageCanBeDownloaded() {
        openPageMenu()
        XCTAssertFalse(app.buttons["Download File"].exists, "An ordinary page isn't a file")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        // The first tap may only close the menu.
        let close = app.buttons["Close"].firstMatch
        // It isn't there to find until the menu has gone.
        _ = close.waitForExistence(timeout: 5)
        for _ in 0..<3 where close.exists {
            touch(close)
            _ = close.waitForNonExistence(timeout: 3)
        }

        tap(app.links["Notes"].firstMatch, untilShowing: app.staticTexts["Hello"], "The file didn't open")
        openPageMenu()
        app.buttons["Download File"].tap()
        expectDownload("notes", saying: "localhost")
    }

    func testADownloadInANewTabLeavesNoEmptyTab() {
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "2 open")
        app.links["Slow file"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Downloads"].firstMatch.waitForExistence(timeout: 10), "Nothing downloaded")
        XCTAssertTrue(app.links["Notes"].firstMatch.waitForExistence(timeout: 5), "The empty tab is still showing")
        XCTAssertEqual(app.buttons["Tabs"].value as? String, "2 open")
        // The tab it came from has gone, and the rest of the file still arrives.
        expectDownload("slow", saying: "localhost")
    }

    func testAMissingFileSaysSoInsteadOfSavingTheErrorPage() {
        app.links["Missing file"].firstMatch.tap()
        expectDownload("missing", saying: "couldn’t be found")
    }
}
