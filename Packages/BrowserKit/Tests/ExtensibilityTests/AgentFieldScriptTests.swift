#if os(macOS)
import Foundation
import Testing
import WebKit
@testable import Extensibility

/// Runs page_type's script in a real web view, in its own content world as the app does.
@MainActor @Suite struct AgentFieldScriptTests {
    static let form = """
        <form id="form">
          <label>Uses encryption <select id="encryption">
            <option value="" disabled selected>Choose…</option>
            <option value="y">Yes</option>
            <option value="n">  No,\n thanks </option>
          </select></label>
          <select id="swapped"><option value="two">One</option><option value="one">Two</option></select>
          <select id="same"><option value="x">First</option><option value="x">Second</option></select>
          <input id="name" value="old"><textarea id="notes">old</textarea>
          <div id="rich" contenteditable="true">old</div>
          <input id="agree" type="checkbox" value="agreed"><input id="file" type="file">
          <button id="go" type="button" value="v">Go</button><p id="words">Just words</p>
        </form>
        <script>
          window.heard = [];
          for (const type of ['input', 'change', 'submit'])
            document.addEventListener(type, e => { heard.push(type + ':' + e.target.id); if (type === 'submit') e.preventDefault(); });
        </script>
        """

    final class Loader: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    }

    func page() async -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 600, height: 600)), loader = Loader()
        web.navigationDelegate = loader
        await withCheckedContinuation { loader.done = $0; web.loadHTMLString(Self.form, baseURL: nil) }
        return web
    }

    func fill(_ web: WKWebView, _ selector: String, _ text: String, submit: Bool = false) async throws -> JSONValue {
        let script = AgentFieldScript.fill(target: "document.querySelector('\(selector)')", text: text, submit: submit)
        return JSONValue(any: try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .world(name: "browsa-agent")) ?? NSNull())
    }

    func read(_ web: WKWebView, _ expression: String) async throws -> String {
        try await web.callAsyncJavaScript("return String(\(expression))", arguments: [:], in: nil, contentWorld: .page) as? String ?? ""
    }

    @Test func choosesByLabelAndTellsThePage() async throws {
        let web = await page()
        let result = try await fill(web, "#encryption", " yes ")
        #expect(result["chose"]?.string == "Yes")
        #expect(try await read(web, "encryption.value") == "y")
        #expect(try await read(web, "heard") == "input:encryption,change:encryption")
    }

    @Test func labelsMatchHoweverTheyAreSpaced() async throws {
        let web = await page()
        #expect(try await fill(web, "#encryption", "No, thanks")["chose"]?.string == "No, thanks")
        #expect(try await read(web, "encryption.value") == "n")
    }

    @Test func fallsBackToTheValue() async throws {
        let web = await page()
        #expect(try await fill(web, "#encryption", "N")["chose"]?.string == "No, thanks")
        #expect(try await read(web, "encryption.value") == "n")
    }

    @Test func aLabelBeatsAnotherOptionsValue() async throws {
        let web = await page()
        #expect(try await fill(web, "#swapped", "two")["chose"]?.string == "Two")
        #expect(try await read(web, "swapped.selectedIndex") == "1")
    }

    @Test func optionsSharingAValueAreToldApart() async throws {
        let web = await page()
        #expect(try await fill(web, "#same", "Second")["chose"]?.string == "Second")
        #expect(try await read(web, "same.selectedIndex") == "1")
    }

    @Test func noMatchListsWhatCanBeChosenAndChangesNothing() async throws {
        let web = await page()
        // "Choose…" is disabled, so it isn't offered, or chosen when asked for.
        for text in ["Maybe", "Choose…"] {
            let error = try await fill(web, "#encryption", text)["error"]?.string
            #expect(error == "No option matches \"\(text)\". The options are: \"Yes\", \"No, thanks\".")
        }
        #expect(try await read(web, "encryption.selectedIndex") == "0")
        #expect(try await read(web, "heard.length") == "0")
    }

    @Test func otherElementsGetAClearError() async throws {
        let web = await page()
        for (selector, name) in [("#words", "<p>"), ("#go", "<button>"), ("#agree", "<input type=\"checkbox\">"), ("#file", "<input type=\"file\">")] {
            let error = try await fill(web, selector, "hello")["error"]?.string
            #expect(error?.hasPrefix("That's a \(name), not a field") == true, "\(selector): \(error ?? "no error")")
        }
        #expect(try await read(web, "agree.value + go.value + words.textContent") == "agreedvJust words")
        #expect(try await fill(web, "#nowhere", "hello")["error"]?.string == "Couldn't find that field.")
    }

    @Test func stillTypesIntoFields() async throws {
        let web = await page()
        for id in ["name", "notes", "rich"] {
            #expect(try await fill(web, "#\(id)", "it's \"new\"")["typed"]?.bool == true)
            #expect(try await read(web, "document.getElementById('\(id)').\(id == "rich" ? "textContent" : "value")") == "it's \"new\"")
        }
        #expect(try await read(web, "heard") == "input:name,change:name,input:notes,change:notes,input:rich,change:rich")
    }

    @Test func submitSendsTheForm() async throws {
        let web = await page()
        _ = try await fill(web, "#encryption", "Yes", submit: true)
        #expect(try await read(web, "heard") == "input:encryption,change:encryption,submit:form")
    }
}
#endif
