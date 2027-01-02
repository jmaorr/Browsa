import Network
import XCTest

/// Browsa's own question when a page asks for the microphone or for motion, and what it remembers.
@MainActor
final class SitePermissionUITests: XCTestCase {
    private var listener: NWListener!
    private var app: XCUIApplication!

    /// The page says what it got: "motion granted", "microphone NotAllowedError"…
    nonisolated private static let page = """
    <!doctype html><meta name=viewport content='width=device-width'><title>Permissions</title>
    <style>body{font:20px system-ui;margin:16px}button{display:block;font:inherit;margin:16px 0;padding:12px}</style>
    <button onclick="ask('motion', () => DeviceMotionEvent.requestPermission())">Ask for motion</button>
    <button onclick="microphone()">Ask for microphone</button>
    <button onclick="microphone(); setTimeout(() => location = '/again', 3000)">Ask, then leave</button>
    <a href='/again'>Next page</a><p id=result>nothing yet</p>
    <script>
    let count = 0
    const microphone = () => ask('microphone', () => navigator.mediaDevices.getUserMedia({audio: true}).then(() => 'granted'))
    async function ask(name, request) {
      let answer
      try { answer = await request() } catch (error) { answer = error.name }
      document.getElementById('result').textContent = `${name} ${answer} ${++count}`
    }
    </script>
    """

    override func setUp() async throws {
        continueAfterFailure = false
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                // Browsa tries https first. That doesn't start with GET, so it's turned away.
                guard let data, data.starts(with: Data("GET ".utf8)) else { return connection.cancel() }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(Self.page.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + Self.page).utf8), completion: .contentProcessed { _ in connection.cancel() })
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
        XCTAssertTrue(app.buttons["Ask for motion"].waitForExistence(timeout: 10), "The page didn't open")
    }

    override func tearDown() async throws { listener.cancel() }

    private func question(_ what: String) -> XCUIElement { app.alerts["Allow localhost to \(what)?"] }

    private func expectResult(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 5), "The page didn't get “\(text)”", file: file, line: line)
    }

    func testAllowingIsAskedOnceAndRemembered() {
        app.buttons["Ask for motion"].tap()
        let motion = question("access motion and orientation")
        XCTAssertTrue(motion.waitForExistence(timeout: 5), "Browsa didn't ask")
        motion.buttons["Allow"].tap()
        expectResult("motion granted 1")

        app.links["Next page"].tap()
        expectResult("nothing yet")
        app.buttons["Ask for motion"].tap()
        expectResult("motion granted 1")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Asked again")
    }

    func testNotAllowingIsRemembered() {
        app.buttons["Ask for microphone"].tap()
        let microphone = question("use your microphone")
        XCTAssertTrue(microphone.waitForExistence(timeout: 5), "Browsa didn't ask")
        microphone.buttons["Don't Allow"].tap()
        expectResult("microphone NotAllowedError 1")

        app.buttons["Ask for microphone"].tap()
        expectResult("microphone NotAllowedError 2")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Asked again")
    }

    /// A question that goes away with its page hasn't been answered, so the site can ask again.
    /// (Not motion: WebKit itself remembers a refusal of that until the app restarts.)
    func testAQuestionNobodyAnsweredIsAskedAgain() {
        app.buttons["Ask, then leave"].tap()
        let microphone = question("use your microphone")
        XCTAssertTrue(microphone.waitForExistence(timeout: 5), "Browsa didn't ask")
        XCTAssertTrue(microphone.waitForNonExistence(timeout: 10), "The question outlived its page")
        expectResult("nothing yet")
        app.buttons["Ask for microphone"].tap()
        XCTAssertTrue(microphone.waitForExistence(timeout: 5), "Browsa didn't ask again")
        microphone.buttons["Don't Allow"].tap()
        expectResult("microphone NotAllowedError 1")
    }
}
