import Foundation
import Testing
import WebKit
@testable import BrowserCore

@Suite struct SiteModeTests {
    @Test func followsTheScreenUnlessTheSiteHasAChoice() {
        func desktop(_ host: String?, unfolded: Bool, setting: Bool = true) -> Bool {
            SiteMode.prefersDesktop(host: host, choices: ["always.com": true, "never.com": false],
                                    isUnfolded: unfolded, desktopWhenUnfolded: setting)
        }
        #expect(desktop("example.com", unfolded: true))
        #expect(!desktop("example.com", unfolded: false))
        #expect(!desktop("example.com", unfolded: true, setting: false))
        #expect(desktop("always.com", unfolded: false))
        #expect(!desktop("never.com", unfolded: true))
        #expect(!desktop(nil, unfolded: false))
    }

    @Test func aPageInUseIsLeftAlone() {
        #expect(SiteMode.mayReload(PageUse()))
        #expect(!SiteMode.mayReload(PageUse(hasTypedText: true)))
        #expect(!SiteMode.mayReload(PageUse(isPlaying: true)))
        #expect(!SiteMode.mayReload(PageUse(isInCall: true)))
        #expect(!SiteMode.mayReload(PageUse(cameFromAForm: true)))
    }
}

/// The script that looks for typed text, run in a real page.
@MainActor @Suite struct PageUseScriptTests {
    func typed(_ body: String, then script: String = "") async throws -> Bool {
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 400, height: 400))
        view.loadHTMLString("<!doctype html><body>\(body)</body>", baseURL: nil)
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(25))
            if !view.isLoading, (try? await view.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
        }
        _ = try await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let answer = try await view.callAsyncJavaScript(PageUse.script, arguments: [:], in: nil, contentWorld: .defaultClient)
        return try #require((answer as? [String: Any])?["typed"] as? Bool)
    }

    @Test func untouchedFieldsDontCount() async throws {
        #expect(try await !typed("<input value='Sydney'><textarea>Hello</textarea><input type=checkbox checked>"))
    }

    @Test func typedTextCounts() async throws {
        #expect(try await typed("<input id=a>", then: "document.getElementById('a').value = 'Josh'"))
        #expect(try await typed("<textarea id=a></textarea>", then: "document.getElementById('a').value = 'Dear'"))
        #expect(try await typed("<input type=checkbox id=a>", then: "document.getElementById('a').checked = true"))
        #expect(try await typed("<select id=a><option>One<option>Two</select>", then: "document.getElementById('a').selectedIndex = 1"))
    }

    @Test func aSearchDoesntCount() async throws {
        #expect(try await !typed("<input type=search id=a>", then: "document.getElementById('a').value = 'cats'"))
        #expect(try await !typed("<form role=search><input id=a></form>", then: "document.getElementById('a').value = 'cats'"))
        #expect(try await !typed("<input name=search_query id=a>", then: "document.getElementById('a').value = 'cats'"))
    }

    @Test func hiddenFieldsAPageFillsInDontCount() async throws {
        #expect(try await !typed("<input type=hidden id=a><input id=b style='display:none'>",
                                 then: "document.getElementById('a').value = 'x'; document.getElementById('b').value = 'y'"))
    }

    @Test func aRichTextEditorBeingTypedInCounts() async throws {
        #expect(try await typed("<div contenteditable id=a>Hi</div>", then: "document.getElementById('a').focus()"))
    }
}
