import Network
import XCTest

/// Typing "localhost:3000" opens a dev server that has no https, as most don't.
@MainActor
final class LocalAddressUITests: XCTestCase {
    private var listener: NWListener!

    override func setUp() async throws {
        continueAfterFailure = false
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // A secure connection doesn't start with GET, and gets the plain answer such a server gives it.
                let isPlain = data?.starts(with: Data("GET ".utf8)) ?? false
                let page = "<title>Dev server</title><h1>Hello from the dev server</h1>"
                let answer = isPlain
                    ? "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
                    : "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "The server is up")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
    }

    override func tearDown() async throws { listener.cancel() }

    func testATypedLocalAddressOpensOverHTTP() throws {
        let port = try XCTUnwrap(listener.port?.rawValue)
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "1", "--posture", "folded"]
        app.launch()
        app.buttons["New Tab"].firstMatch.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // One key at a time. All at once is faster than anyone types, and a key that lands just as the field
        // fills in its own completion can be lost.
        for key in "localhost:\(port)" { app.typeText(String(key)) }
        XCTAssertEqual(field.value as? String, "localhost:\(port)")
        app.typeText("\n")
        XCTAssertTrue(app.staticTexts["Hello from the dev server"].waitForExistence(timeout: 10),
                      "The page didn't open")
    }
}
