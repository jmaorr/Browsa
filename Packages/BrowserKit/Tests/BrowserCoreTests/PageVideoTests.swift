import Foundation
import Testing
import WebKit
@testable import BrowserCore

/// The scripts that find a page's video, run in real pages. The videos have no file behind them, so the
/// tests stand in for what a loaded one would say.
@MainActor @Suite struct PageVideoTests {
    /// A player that keeps its video in a component of its own, as many sites' do.
    static let component = """
        <my-player id=p></my-player>
        <script>customElements.define('my-player', class extends HTMLElement { connectedCallback() {
          this.attachShadow({ mode: 'open' }).innerHTML = '<video disablepictureinpicture style="display:block;width:300px;height:200px"></video>'; } });</script>
        """

    final class Reports { var frames = PageActivity.Frames() }

    func page(_ body: String, head: String = "", reports: Reports? = nil) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(source: """
            HTMLVideoElement.prototype.webkitEnterFullscreen = function () { window.handedOver = this; };
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        controller.addUserScript(NativeVideoFullscreen.script)
        if let reports {
            controller.addUserScript(WKUserScript(source: """
                Object.defineProperty(HTMLVideoElement.prototype, 'videoWidth', { get: function () { return 640; } });
                Object.defineProperty(HTMLMediaElement.prototype, 'readyState', { get: function () { return 4; } });
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: PageActivity.world))
            controller.addUserScript(PageActivity.script)
            controller.add(PageActivity.Handler { _, report in reports.frames.update(report) },
                           contentWorld: PageActivity.world, name: PageActivity.messageName)
        }
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 400), configuration: configuration)
        view.loadHTMLString("<!doctype html><head>\(head)<script>window.early = document.fullscreenEnabled</script></head><body>\(body)</body>",
                            baseURL: nil)
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if !view.isLoading, (try? await view.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
        }
        return view
    }

    func ask(_ view: WKWebView, _ script: String) async throws -> Bool {
        try #require(try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? Bool)
    }

    @Test func aVideoInsideAComponentIsHandedToTheSystemPlayer() async throws {
        let view = try await page(Self.component)
        #expect(try await ask(view, """
            const video = document.getElementById('p').shadowRoot.querySelector('video');
            await document.getElementById('p').requestFullscreen();
            return window.handedOver === video && !video.hasAttribute('disablepictureinpicture');
            """))
    }

    @Test func fullscreenIsOfferedOnlyWithAVideo() async throws {
        #expect(try await !ask(page("<canvas></canvas>"), "return document.fullscreenEnabled"))
        #expect(try await ask(page(Self.component), "return document.fullscreenEnabled"))
        #expect(try await ask(page("<video></video>"), "return document.fullscreenEnabled && !window.early"))
    }

    @Test func aPageAboutAVideoOffersItFromTheStart() async throws {
        #expect(try await ask(page("", head: "<meta property='og:video:url' content='x'>"), "return window.early"))
    }

    @Test func aVideoInsideAComponentCanBePoppedOut() async throws {
        let reports = Reports()
        let view = try await page(Self.component, reports: reports)
        for _ in 0..<120 where !reports.frames.media.hasVideo { try await Task.sleep(for: .milliseconds(25)) }
        #expect(reports.frames.media.hasVideo)
        withExtendedLifetime(view) {}
    }
}
