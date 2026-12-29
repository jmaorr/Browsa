#if os(macOS)
import Foundation
import Testing
import WebKit
import BrowserEngine
@testable import WebKitEngine

@Suite struct PageAccessibilityTests {
    private final class Loaded: EnginePageDelegate {
        var done = false
        func page(_ page: any EnginePage, didFinish url: URL, title: String) { done = true }
    }

    /// The settings reach components and frames as well as the page, whichever way the site set its own style,
    /// follow while the page is open, and work in Reader's pages, which run no JavaScript.
    @MainActor @Test(arguments: [true, false]) func settingsReachTheWholePage(allowsJavaScript: Bool) async throws {
        let engine = WebKitEngine(), loaded = Loaded()
        let page = engine.makePage(options: PageOptions(profile: .ephemeral, allowsJavaScript: allowsJavaScript), delegate: loaded)
        page.view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        page.loadHTML("""
        <style>a { text-decoration: none !important }</style><a href="/a">page</a>
        <div id="host"></div>
        <iframe srcdoc="<style>a{text-decoration:none}</style><a href='/c'>frame</a>"></iframe>
        """, baseURL: URL(string: "https://example.com/")!)
        for _ in 0..<100 where !loaded.done { try await Task.sleep(for: .milliseconds(50)) }
        // Made here, since a page without JavaScript can't have components of its own.
        _ = try await page.evaluate("""
        document.getElementById('host').attachShadow({ mode: 'open' }).innerHTML = '<a href="/b" style="text-decoration: none">component</a>';
        """, inWorld: "test")
        let lines = """
        const line = (doc) => getComputedStyle(doc.querySelector('a')).textDecorationLine;
        const frame = document.querySelector('iframe').contentDocument;   // Left empty in a page without JavaScript.
        return [document, document.getElementById('host').shadowRoot, frame].filter((d) => d.querySelector('a')).map(line).join();
        """
        let parts = allowsJavaScript ? 3 : 2
        #expect(try await page.evaluate(lines, inWorld: "test") as? String == Array(repeating: "none", count: parts).joined(separator: ","))
        engine.pageAccessibility = PageAccessibility(underlinesLinks: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await page.evaluate(lines, inWorld: "test") as? String == Array(repeating: "underline", count: parts).joined(separator: ","))
        engine.pageAccessibility = PageAccessibility()
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await page.evaluate(lines, inWorld: "test") as? String == Array(repeating: "none", count: parts).joined(separator: ","))
    }
}
#endif
