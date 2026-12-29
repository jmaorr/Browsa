import Foundation
import Testing
@testable import Extensibility

@Suite struct SourceTests {
    @Test func recognisesStoreLinks() {
        #expect(ExtensionSource(link: "https://chromewebstore.google.com/detail/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh")
                == .chromeWebStore(id: "ddkjiahejlhfcafbddmgiahcphecmpfh"))
        #expect(ExtensionSource(link: "ddkjiahejlhfcafbddmgiahcphecmpfh") == .chromeWebStore(id: "ddkjiahejlhfcafbddmgiahcphecmpfh"))
        #expect(ExtensionSource(link: "https://addons.mozilla.org/en-US/firefox/addon/darkreader/") == .firefoxAddons(slug: "darkreader"))
        #expect(ExtensionSource(link: "https://example.com/detail/x") == nil)
    }

    @Test func escapesTheInnerQueryOfAnUpdateCheck() {
        let url = ChromeWebStore.updateCheckURL(ids: ["abc"]).absoluteString
        #expect(url.contains("x=id%3Dabc%26uc"))
        #expect(url.contains("response=updatecheck"))
    }

    @Test func comparesVersions() {
        #expect(isVersion("1.2.10", newerThan: "1.2.9"))
        #expect(!isVersion("1.2", newerThan: "1.2.0"))
        #expect(isVersion("2", newerThan: "1.99.99"))
    }
}

@Suite struct PackageTests {
    @Test func readsTheUpdateManifest() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gupdate xmlns="http://www.google.com/update2/response" protocol="2.0">
          <app appid="abc" status="ok">
            <updatecheck codebase="https://example.com/abc.crx" version="1.4.2" hash_sha256="ff" status="ok"/>
          </app>
          <app appid="gone" status="error-unknownApplication"/>
        </gupdate>
        """
        let r = UpdateManifestParser.parse(Data(xml.utf8))
        #expect(r == [StoreRelease(id: "abc", version: "1.4.2", downloadURL: URL(string: "https://example.com/abc.crx")!, sha256: "ff")])
    }

    @Test func unwrapsCRX3() throws {
        let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04, 1, 2, 3]
        let header: [UInt8] = [9, 9, 9, 9, 9]
        var crx = Array("Cr24".utf8) + [3, 0, 0, 0] + [UInt8(header.count), 0, 0, 0] + header
        crx += zip
        #expect(try CRX.zipPayload(of: Data(crx)) == Data(zip))
        #expect(try CRX.zipPayload(of: Data(zip)) == Data(zip))
        #expect(throws: CRX.Failure.notACRX) { try CRX.zipPayload(of: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])) }
    }

    @Test func readsAFirefoxRelease() throws {
        let json = """
        {"slug":"darkreader","current_version":{"version":"4.9.99","file":{"url":"https://addons.mozilla.org/x.xpi","hash":"sha256:abcd"}}}
        """
        let r = try FirefoxAddons.release(from: Data(json.utf8))
        #expect(r.version == "4.9.99")
        #expect(r.sha256 == "abcd")
    }
}

@Suite struct ManifestTests {
    @Test func readsPermissionsPanelAndBrowsaBlock() throws {
        let json = """
        {
          "manifest_version": 3, "name": "Radar", "version": "1.0",
          "permissions": ["storage", "tabs"], "host_permissions": ["http://localhost/*"],
          "side_panel": {"default_path": "panel.html"},
          "background": {"service_worker": "bg.js", "type": "module"},
          "browsa": {
            "sidebar": {"page": "radar.html", "title": "Dev servers"},
            "commands": [{"id": "open", "title": "Open dev server"}],
            "agentTools": [{"name": "dev_servers", "description": "List servers"}, {"name": "bad name!"}]
          }
        }
        """
        let m = try ExtensionManifest(data: Data(json.utf8))
        #expect(m.permissions == ["storage", "tabs"])
        #expect(m.hostPermissions == ["http://localhost/*"])
        #expect(m.panelPath == "panel.html")
        #expect(m.background == .serviceWorker(path: "bg.js", isModule: true))
        #expect(m.browsa?.agentTools.map(\.name) == ["dev_servers"])
        #expect(m.allPermissions.contains("browsa.sidebar"))
        #expect(m.allPermissions.contains("browsa.agentTools"))
    }

    /// What it may ask for later is read apart from what it needs, and doesn't hold up an update.
    @Test func optionalPermissionsAreKeptApart() throws {
        func manifest(_ json: String) throws -> ExtensionManifest {
            try ExtensionManifest(data: Data(#"{"manifest_version":3,"name":"T","version":"1",\#(json)}"#.utf8))
        }
        let m = try manifest(#""permissions":["storage"],"optional_permissions":["nativeMessaging","storage"],"optional_host_permissions":["<all_urls>"]"#)
        #expect(m.allPermissions == ["storage"])
        #expect(m.optionalPermissions == ["nativeMessaging"])
        #expect(m.optionalHostPermissions == ["<all_urls>"])
        #expect(m.permissionSummary.isEmpty)
        #expect(m.optionalSummary.count == 2)
        // One that becomes required counts as asking for more, so the update waits for you.
        let later = try manifest(#""permissions":["storage","nativeMessaging"]"#)
        #expect(later.allPermissions.subtracting(m.allPermissions) == ["nativeMessaging"])
    }

    /// The add sheet used to show nothing at all for these.
    @Test func everyPermissionThatMattersIsShown() {
        for name in ["proxy", "webRequest", "tabCapture", "management", "identity", "debugger", "nativeMessaging", "cookies", "history",
                     "privacy", "webRequestAuthProvider", "clipboardRead", "clipboardWrite", "declarativeNetRequest", "geolocation", "userScripts"] {
            #expect(describePermission(name) != nil, "\(name) isn't described")
        }
        #expect(describePermission("storage") == nil)
        // One Browsa has no words for is shown by name, not dropped.
        #expect(describePermission("madeUpPermission")?.contains("madeUpPermission") == true)
        #expect(ExtensionManifest.summary(permissions: ["madeUpPermission"], sites: []).count == 1)
    }

    @Test func pluginRequests() {
        let r = PluginRequest(message: ["method": "badge.set", "params": ["text": "3"]])
        #expect(r?.method == .setBadge)
        #expect(r?.params["text"]?.string == "3")
        #expect(PluginRequest(message: ["method": "nope"]) == nil)
    }
}

@MainActor @Suite struct MarginTests {
    @Test func matchesPagesLoosely() {
        #expect(MarginStore.pageKey(URL(string: "https://www.Example.com/a/?utm=1#top")!) == "https://example.com/a")
        // On localhost the query is part of what's being reviewed.
        #expect(MarginStore.pageKey(URL(string: "http://localhost:4322/x?step=2")!) == "http://localhost:4322/x?step=2")
    }

    @Test func agentsResolveNotes() {
        let store = MarginStore(fileURL: nil)
        let url = URL(string: "http://localhost:4322/library")!
        let note = store.add(MarginNote(url: url, pageTitle: "Library", anchor: .init(quote: "Featured"), body: "Card sits 14px low"))
        #expect(store.openNotes(under: "http://localhost:4322").count == 1)
        store.resolve(note.id, by: .agent("Claude Code"), comment: "Fixed the badge margin")
        #expect(store.openNotes().isEmpty)
        #expect(store.notes(on: url).first?.replies.first?.author == .agent("Claude Code"))
        #expect(store.markdown(for: url).contains("- [x] Card sits 14px low"))
    }

    /// margin.json is read with `try?`: a note that failed to decode would take every note with it.
    @Test func notesFromBeforeTheNewAnchorFieldsStillLoad() throws {
        let old = """
        [{"id":"7B0E4B1E-52C5-4F0B-9E57-0F6C3B1D2A11","page":"http://localhost:3000/login",
          "url":"http://localhost:3000/login","pageTitle":"Login",
          "anchor":{"selector":"form > button","x":120.5,"y":340},
          "body":"Make this bigger","author":{"you":{}},"status":"open","replies":[],
          "createdAt":"2026-11-01T10:00:00Z"}]
        """
        let file = FileManager.default.temporaryDirectory.appending(path: "margin-\(UUID().uuidString).json")
        try Data(old.utf8).write(to: file)
        let store = MarginStore(fileURL: file)
        let note = try #require(store.notes.first)
        #expect(note.anchor.selector == "form > button")
        #expect(note.anchor.y == 340)
        #expect(note.anchor.component == nil)
        #expect(note.anchor.selectors == nil)
        #expect(note.agentJSON["selector"]?.string == "form > button")
        #expect(note.agentJSON["component"] == nil)
    }

    @Test func newAnchorFieldsSurviveSavingAndLoading() throws {
        let anchor = MarginNote.Anchor(
            selector: "[data-testid=\"sign-in\"]", x: 10, y: 20, label: "Sign in button", width: 96, height: 32,
            hooks: .init(testID: "sign-in", role: "button", text: "Sign in", tag: "button", classes: "btn primary"),
            component: .init(framework: "react", name: "LoginForm", chain: ["LoginForm", "AuthPage"],
                             source: .init(file: "src/LoginForm.tsx", line: 42, column: 7)),
            selectors: ["[data-testid=\"sign-in\"]", "form > button"])
        let file = FileManager.default.temporaryDirectory.appending(path: "margin-\(UUID().uuidString).json")
        let store = MarginStore(fileURL: file)
        store.add(MarginNote(url: URL(string: "http://localhost:3000/login")!, pageTitle: "Login", anchor: anchor, body: "Bigger"))
        store.saveNow()
        #expect(MarginStore(fileURL: file).notes.first?.anchor == anchor)
        #expect(anchor.targetLabel == "Sign in button · LoginForm")
    }

    @Test func agentsGetEveryWayToFindTheElement() {
        let anchor = MarginNote.Anchor(
            picked: [
                "selector": "[data-testid=\"sign-in\"]", "selectors": ["[data-testid=\"sign-in\"]", "form > button"],
                "label": "Sign in button", "x": 10, "y": 20, "width": 96, "height": 32,
                "hooks": ["testID": "sign-in", "text": "Sign in", "tag": "BUTTON"], "token": "abc123def456",
            ],
            probe: ["framework": "react", "name": "LoginForm", "chain": ["LoginForm", "AuthPage"],
                    "file": "src/LoginForm.tsx", "line": 42, "column": 7])
        let json = MarginNote(url: URL(string: "http://localhost:3000/login")!, pageTitle: "Login", anchor: anchor, body: "Bigger").agentJSON
        #expect(json["selector"]?.string == "[data-testid=\"sign-in\"]")
        #expect(json["selectors"]?.array?.count == 2)
        #expect(json["label"]?.string == "Sign in button")
        #expect(json["component"] == ["framework": "react", "name": "LoginForm", "chain": ["LoginForm", "AuthPage"],
                                      "source": "src/LoginForm.tsx:42:7"])
        // Only the hooks that were found, not a key for each one that wasn't.
        #expect(json["hooks"] == ["testID": "sign-in", "text": "Sign in", "tag": "button"])
        #expect(json["quote"] == nil)
    }

    @Test func aTextSelectionIsOnlyItsQuote() {
        let anchor = MarginNote.Anchor(picked: ["quote": "Featured this week", "selector": "main"], probe: nil)
        #expect(anchor == MarginNote.Anchor(quote: "Featured this week"))
    }

    /// The probe runs among the page's own scripts, which can hand back anything.
    @Test func junkFromThePageIsCutDownOrDropped() {
        let long = String(repeating: "x", count: 5000)
        let anchor = MarginNote.Anchor(
            picked: [
                "selectors": [.string(long), 7, "", "form > button", "form > button", "a", "b", "c", "d", "e", "f", "g"],
                "label": .string(long), "x": .number(.infinity), "y": "12", "width": .number(1e12), "height": 32,
                "hooks": ["testID": ["nested": true], "text": .string("  Sign\n\tin \u{0}now  " + long), "tag": 4],
            ],
            probe: [
                "framework": "react", "name": .string(long), "file": .string("/src/" + long),
                "chain": [.string(long), 3, nil, "A1", "A2", "A3", "A4", "A5", "A6", "A7"],
                "line": -4, "column": 9,
            ])
        #expect(anchor.selectors == ["form > button", "a", "b", "c", "d", "e"])
        #expect(anchor.selector == "form > button")
        #expect(anchor.label?.count == 80)
        #expect(anchor.x == nil)
        #expect(anchor.y == nil)
        #expect(anchor.width == nil)
        #expect(anchor.height == 32)
        #expect(anchor.hooks?.testID == nil)
        #expect(anchor.hooks?.tag == nil)
        #expect(anchor.hooks?.text?.hasPrefix("Sign in now x") == true)
        #expect(anchor.hooks?.text?.count == 80)
        #expect(anchor.component?.name?.count == 80)
        #expect(anchor.component?.chain?.count == 6)
        #expect(anchor.component?.chain?.allSatisfy { $0.count <= 80 } == true)
        #expect(anchor.component?.source?.file?.count == 300)
        // A column means nothing without its line.
        #expect(anchor.component?.source?.line == nil)
        #expect(anchor.component?.source?.column == nil)

        // A framework Browsa doesn't know, or an answer of the wrong shape, is no answer.
        #expect(MarginNote.Anchor.Component(probe: ["framework": "<script>", "name": "X"]) == nil)
        #expect(MarginNote.Anchor.Component(probe: "react") == nil)
        #expect(MarginNote.Anchor.Component(probe: ["framework": "vue", "name": 12]) == nil)
        #expect(MarginNote.Anchor(picked: "nonsense", probe: nil) == MarginNote.Anchor())
    }

    /// Attributes a build plugin left on the element give the source when the framework doesn't (React 19).
    @Test func sourceAttributesFillInForTheFramework() {
        let picked: JSONValue = ["selector": "button", "source": ["file": "src/Login.tsx", "line": 12], "sourceComponent": "Login"]
        let react19 = MarginNote.Anchor(picked: picked, probe: ["framework": "react", "name": "LoginForm", "chain": ["LoginForm"]])
        #expect(react19.component?.name == "LoginForm")
        #expect(react19.component?.source?.description == "src/Login.tsx:12")
        let noFramework = MarginNote.Anchor(picked: picked, probe: nil)
        #expect(noFramework.component == .init(name: "Login", source: .init(file: "src/Login.tsx", line: 12)))
    }

    /// The marker goes into a script that runs in the page, so only one the picker could have made is used.
    @Test func onlyAPlainMarkerIsPutIntoTheProbe() {
        #expect(MarginNote.Anchor.pickToken(["token": "k3j9x0aa71bq"]) == "k3j9x0aa71bq")
        #expect(MarginNote.Anchor.pickToken(["token": "\"]; alert(1); //"]) == nil)
        #expect(MarginNote.Anchor.pickToken(["token": "abc"]) == nil)
        #expect(MarginNote.Anchor.pickToken(["token": 12345678]) == nil)
        #expect(MarginNote.Anchor.pickToken(nil) == nil)
    }
}

@MainActor @Suite struct ToolboxTests {
    func call(_ box: AgentToolbox, _ json: String) async throws -> JSONValue {
        let data = try #require(await box.handle(Data(json.utf8)))
        return try JSONValue(data: data)
    }

    @Test func initializeListAndCall() async throws {
        let box = AgentToolbox(serverVersion: "1.0")
        box.register(AgentTool(name: "echo", title: "Echo", description: "Says it back", readOnly: true) { args, caller in
            .text("\(caller.name): \(args["text"]?.string ?? "")")
        })
        let hello = try await call(box, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"Claude Code","version":"2"}}}"#)
        #expect(hello["result"]?["serverInfo"]?["name"]?.string == "Browsa")
        #expect(await box.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        let list = try await call(box, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        #expect(list["result"]?["tools"]?.array?.first?["name"]?.string == "echo")
        let out = try await call(box, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#)
        #expect(out["result"]?["content"]?.array?.first?["text"]?.string == "Claude Code: hi")
        let missing = try await call(box, #"{"jsonrpc":"2.0","id":4,"method":"nope"}"#)
        #expect(missing["error"]?["code"]?.int == -32601)
    }

    @Test func refusedToolsReportIt() async throws {
        let box = AgentToolbox(serverVersion: "1.0")
        box.register(AgentTool(name: "click", title: "Click", description: "", readOnly: false) { _, _ in .text("clicked") })
        box.authorize = { _, _, _ in .deny("The user declined this in Browsa.") }
        let out = try await call(box, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"click"}}"#)
        #expect(out["result"]?["isError"]?.bool == true)
        #expect(out["result"]?["content"]?.array?.first?["text"]?.string == "The user declined this in Browsa.")
    }

    @Test func readsAreAskedToo() async throws {
        let box = AgentToolbox(serverVersion: "1.0")
        var ran = false
        box.register(AgentTool(name: "read", title: "Read", description: "", readOnly: true) { _, _ in ran = true; return .text("secret") })
        var asked: [String] = []
        box.authorize = { tool, _, _ in asked.append(tool.name); return .deny("no") }
        let out = try await call(box, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read"}}"#)
        #expect(asked == ["read"])
        #expect(!ran)
        #expect(out["result"]?["isError"]?.bool == true)
    }

    @Test func stopEndsARunningCallAtOnce() async throws {
        let box = AgentToolbox(serverVersion: "1.0")
        var cancelled = false
        box.register(AgentTool(name: "slow", title: "Slow", description: "", readOnly: true) { _, _ in
            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled = true; throw error }
            return .text("done")
        })
        var outcomes: [AgentActivity.Outcome] = []
        box.onActivity = { outcomes.append($0.outcome) }
        let pending = Task { try await call(box, #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"slow"}}"#) }
        while !box.hasRunningCalls { await Task.yield() }
        let started = ContinuousClock.now
        box.stopAll()
        let out = try await pending.value
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(out["result"]?["content"]?.array?.first?["text"]?.string == AgentToolbox.stoppedMessage)
        #expect(outcomes.last == .stopped)
        #expect(!box.hasRunningCalls)
        await Task.yield()
        #expect(cancelled)
    }
}

@Suite struct AgentAccessTests {
    @Test func agentSpaceNeverAsksYourTabsAlwaysDo() {
        let id = UUID()
        #expect(AgentAccess.grants(target: nil).isEmpty)
        #expect(AgentAccess.grants(target: .init(tabID: id, host: "bank.example", inAgentSpace: true)).isEmpty)
        #expect(AgentAccess.grants(target: .init(tabID: id, host: "mail.google.com", inAgentSpace: false)) == [.yourTab(id, host: "mail.google.com")])
        // Even your own dev server, when it's your tab.
        #expect(AgentAccess.grants(target: .init(tabID: id, host: "localhost", inAgentSpace: false)) == [.yourTab(id, host: "localhost")])
    }

    @Test func aGrantIsForOneSite() {
        #expect(AgentAccess.site("www.Example.com") == "example.com")
        #expect(AgentAccess.site("[::1]") == AgentAccess.site("::1"))
        #expect(AgentAccess.site("mail.example.com") != AgentAccess.site("example.com"))
    }

    @Test func loopbackIsThisMacOnly() {
        for h in ["localhost", "app.localhost", "127.0.0.1", "127.1.2.3", "::1", "[::1]"] { #expect(AgentAccess.isLoopback(h), "\(h)") }
        for h in ["router.local", "localhost.evil.com", "127.0.0.1.evil.com", "10.0.0.1", "", "1270.0.0.1"] { #expect(!AgentAccess.isLoopback(h), "\(h)") }
    }
}
