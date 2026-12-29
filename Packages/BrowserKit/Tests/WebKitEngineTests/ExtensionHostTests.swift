#if os(macOS)
import Foundation
import Testing
import JavaScriptCore
import WebKit
import BrowserEngine
@testable import WebKitEngine

@Suite struct ExtensionHostTests {
    @Test func extensionPageKeepsItsQuery() throws {
        guard #available(macOS 15.4, *) else { return }
        let base = URL(string: "chrome-extension://ldgfbffkinooeloadekpmfoklnobpien/")!
        #expect(WebKitExtensions.page("index.html?action", in: base)?.absoluteString
                == "chrome-extension://ldgfbffkinooeloadekpmfoklnobpien/index.html?action")
        #expect(WebKitExtensions.page("/panel/side.html#top", in: base)?.absoluteString
                == "chrome-extension://ldgfbffkinooeloadekpmfoklnobpien/panel/side.html#top")
    }

    @Test func recognisesChromeSignInRedirects() {
        guard #available(macOS 15.4, *) else { return }
        let id = "kbfnbcaeplbcioakkpcpgfkobkghlhen"
        #expect(ExtensionAuth.redirectOwner(URL(string: "https://\(id).chromiumapp.org/?code=x&state=y")) == id)
        #expect(ExtensionAuth.redirectOwner(URL(string: "https://evil.example/\(id).chromiumapp.org/")) == nil)
        #expect(ExtensionAuth.redirectOwner(URL(string: "http://\(id).chromiumapp.org/")) == nil)
        #expect(ExtensionAuth.redirectOwner(URL(string: "https://notanid.chromiumapp.org/")) == nil)
    }

    @MainActor @Test func aRestrictedExtensionSeesOnlyTheSiteItWasClickedOn() async throws {
        guard #available(macOS 15.4, *) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "ext-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"name":"T","version":"1","host_permissions":["*://*/*"],"content_scripts":[{"matches":["https://*.example.com/*"],"js":["c.js"]}]}"#.utf8)
            .write(to: folder.appending(path: "manifest.json"))
        try Data("1".utf8).write(to: folder.appending(path: "c.js"))
        let id = "test-\(UUID().uuidString)"
        defer { ExtensionAccess.forget(id) }
        let host = WebKitEngine(), extensions = try #require(host.webExtensions)
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
        let shop = URL(string: "https://shop.example.com/a")!, bank = URL(string: "https://bank.example/")!

        extensions.grant(context, id: id)   // nothing chosen: added before Browsa asked
        #expect(context.hasAccess(to: shop) && context.hasAccess(to: bank))

        ExtensionAccess.set(id, .whenClicked)
        extensions.grant(context, id: id)
        #expect(!context.hasAccess(to: shop) && !context.hasAccess(to: bank))

        #expect(extensions.allowClickedSite(id, context, url: shop, isPrivate: false))
        #expect(context.hasAccess(to: shop) && !context.hasAccess(to: bank))
        #expect(!extensions.allowClickedSite(id, context, url: shop, isPrivate: false))

        // A click in a private window counts, but isn't written down.
        #expect(extensions.allowClickedSite(id, context, url: bank, isPrivate: true))
        #expect(Array(ExtensionAccess.sites(id).keys) == ["shop.example.com"])
        #expect(ExtensionAccess.sites(id, now: .now.addingTimeInterval(25 * 3600)).isEmpty)
    }

    /// Something an extension only may ask for: not given at the start, asked about once, kept, and taken back.
    @MainActor @Test func optionalPermissionsWaitForYou() async throws {
        guard #available(macOS 15.4, *) else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "ext-optional-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"manifest_version":3,"name":"T","version":"1","permissions":["storage"],"optional_permissions":["cookies","nativeMessaging","proxy"],"optional_host_permissions":["https://*.example.com/*"]}"#.utf8)
            .write(to: folder.appending(path: "manifest.json"))
        let engine = WebKitEngine(), extensions = try #require(engine.webExtensions)
        let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
        let id = "test-\(UUID().uuidString)", shop = URL(string: "https://shop.example.com/a")!
        context.uniqueIdentifier = id
        extensions.declared[id] = DeclaredPermissions(folder: folder)
        defer { ExtensionGrants.set(id, []) }
        let person = Person()
        extensions.host = person
        extensions.grant(context, id: id)
        #expect(context.hasPermission(.storage) && !context.hasPermission(.cookies) && !context.hasAccess(to: shop))
        #expect(!extensions.holds("nativeMessaging", id) && !extensions.holds("proxy", id))

        // Without a click it isn't even asked; outside its manifest it can't be.
        #expect(try await !extensions.ask(context, permissions: ["cookies"], sites: [], gesture: false))
        #expect(person.asked.isEmpty)
        await #expect(throws: (any Error).self) { try await extensions.ask(context, permissions: ["history"], sites: [], gesture: true) }
        await #expect(throws: (any Error).self) { try await extensions.ask(context, permissions: [], sites: ["https://bank.example/*"], gesture: true) }
        await #expect(throws: (any Error).self) { try await extensions.ask(context, permissions: [], sites: ["<all_urls>"], gesture: true) }

        // No gives nothing, and it can't ask again at once.
        #expect(try await !extensions.ask(context, permissions: ["cookies"], sites: [], gesture: true))
        #expect(try await !extensions.ask(context, permissions: ["cookies"], sites: [], gesture: true))
        #expect(person.asked == [["cookies"]] && !context.hasPermission(.cookies))

        // Yes gives just what was asked, and lasts past the next launch.
        person.says = true
        extensions.refused[id] = nil
        #expect(try await extensions.ask(context, permissions: ["cookies", "proxy"], sites: ["https://*.example.com/*"], gesture: true))
        extensions.grant(context, id: id)
        #expect(context.hasPermission(.cookies) && extensions.holds("proxy", id) && !extensions.holds("nativeMessaging", id))
        #expect(context.hasAccess(to: shop) && !context.hasAccess(to: URL(string: "https://bank.example/")!))
        #expect(try await extensions.ask(context, permissions: ["cookies"], sites: [], gesture: true))
        #expect(person.asked.count == 2)

        ExtensionGrants.set(id, [])
        extensions.grant(context, id: id)
        #expect(!context.hasPermission(.cookies) && !context.hasAccess(to: shop) && !extensions.holds("proxy", id))
    }

    /// The `tabs` permission lists your tabs. It never opens a site, though WebKit asks as if it might.
    @MainActor @Test func listingTabsOpensNoSite() async throws {
        guard #available(macOS 15.4, *) else { return }
        for (permissions, listed) in [("\"tabs\",\"scripting\"", true), ("\"scripting\"", false)] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "ext-tabs-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{\"manifest_version\":3,\"name\":\"T\",\"version\":\"1\",\"permissions\":[\(permissions)]}".utf8).write(to: folder.appending(path: "manifest.json"))
            let id = "test-\(UUID().uuidString)"
            defer { ExtensionAccess.forget(id) }
            let host = WebKitEngine(), extensions = try #require(host.webExtensions)
            let context = WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder))
            context.uniqueIdentifier = id
            ExtensionAccess.set(id, .everySite)
            extensions.grant(context, id: id)
            let page = WebKitPage(configuration: WKWebViewConfiguration(), engine: host, profile: .standard)
            let site = URL(string: "https://bank.example/")!
            func ask(tab: (any WKWebExtensionTab)?) -> (given: Set<URL>, shown: Bool) {
                var given: Set<URL> = [site], shown = false
                extensions.webExtensionController(WKWebExtensionController(), promptForPermissionToAccess: [site], in: tab, for: context) { urls, _ in
                    given = urls
                    shown = page.shouldBypassPermissions(for: context)
                }
                return (given, shown)
            }
            let list = ask(tab: nil), one = ask(tab: page)
            #expect(list.given.isEmpty && list.shown == listed)
            // With a tab, WebKit may be about to run a script in it.
            #expect(one.given.isEmpty && !one.shown)
            #expect(!page.shouldBypassPermissions(for: context) && !context.hasAccess(to: site))
        }
    }

    @MainActor private final class Person: EngineExtensionHost {
        var says = false, asked: [Set<String>] = []
        func allowExtension(id: String, name: String, permissions: Set<String>, sites: Set<String>) async -> Bool {
            asked.append(permissions.union(sites))
            return says
        }
        var extensionWindows: [EngineWindowInfo] { [] }
        func focusExtensionWindow(_ id: UUID) {}
        func openExtensionTab(url: URL?, windowID: UUID?, active: Bool) -> (any EnginePage)? { nil }
        func activateExtensionTab(_ page: any EnginePage) {}
        func closeExtensionTab(_ page: any EnginePage) {}
    }

    @MainActor @Test func webKitsTrackingPreventionIsOn() {
        #expect(PrivacySwitches.preventsCrossSiteTracking(WebKitEngine().configuration(for: .standard).websiteDataStore) != false)
        #expect(PrivacySwitches.preventsCrossSiteTracking(WebKitEngine().configuration(for: .ephemeral).websiteDataStore) != false)
    }

    @MainActor @Test func externalPagesFollowChromesRules() throws {
        #expect(ExtensionExternal.allowed("https://claude.ai/*"))
        #expect(ExtensionExternal.allowed("https://*.claude.ai/*"))
        #expect(!ExtensionExternal.allowed("*://*/*"))
        // Google's pages are left out, except the one that is only a control panel for its extension.
        #expect(!ExtensionExternal.allowed("https://ads.google.com/*"))
        #expect(!ExtensionExternal.allowed("https://*.tagassistant.google.com/*"))
        #expect(ExtensionExternal.allowed("https://tagassistant.google.com/*"))
        #expect(!ExtensionExternal.allowed("https://*.com/*"))
        let script = try #require(ExtensionExternal.script(["fcoeoabgfenejglbffodgkkbkcdhcgfn": ["https://claude.ai/*", "*://*/*"]]))
        #expect(script.source.contains("claude.ai"))
        #expect(!script.source.contains("*://*/*"))
        #expect(ExtensionExternal.script(["x": ["*://*/*"]]) == nil)
        // The page script parses.
        let context = try #require(JSContext())
        var failure: String?
        context.exceptionHandler = { _, e in failure = e?.toString() }
        context.evaluateScript("var window = {}, location = { protocol: 'https:', hostname: 'claude.ai', port: '', pathname: '/', search: '' };")
        context.evaluateScript(script.source)
        #expect(failure == nil)
    }

    @Test func extensionFetchOnlyForSitesTheExtensionMayReach() {
        guard #available(macOS 15.4, *) else { return }
        let granted: (URL) -> Bool = { $0.host() == "claude.ai" }
        #expect(ExtensionFetch.allowed(URL(string: "https://claude.ai/api/account")!, hasAccess: granted))
        #expect(!ExtensionFetch.allowed(URL(string: "https://bank.example/api")!, hasAccess: granted))
        #expect(!ExtensionFetch.allowed(URL(string: "file:///etc/hosts")!, hasAccess: { _ in true }))
    }

    @Test func extensionFetchSendsTheSitesCookies() throws {
        guard #available(macOS 15.4, *) else { return }
        let url = URL(string: "https://claude.ai/api/account")!
        func cookie(_ domain: String, path: String = "/", secure: Bool = false) -> HTTPCookie {
            var p: [HTTPCookiePropertyKey: Any] = [.domain: domain, .path: path, .name: "k", .value: "v"]
            if secure { p[.secure] = "TRUE" }
            return HTTPCookie(properties: p)!
        }
        #expect(ExtensionFetch.matches(cookie(".claude.ai"), url))
        #expect(ExtensionFetch.matches(cookie("claude.ai", secure: true), url))
        #expect(!ExtensionFetch.matches(cookie("evil.ai"), url))
        #expect(!ExtensionFetch.matches(cookie(".notclaude.ai"), url))
        #expect(!ExtensionFetch.matches(cookie("claude.ai", path: "/other"), url))
        #expect(!ExtensionFetch.matches(cookie("claude.ai", secure: true), URL(string: "http://claude.ai/")!))
    }

    @Test func extensionFetchRedirectsDropWhatBelongsToTheFirstSite() {
        guard #available(macOS 15.4, *) else { return }
        var post = URLRequest(url: URL(string: "https://claude.ai/login")!)
        post.httpMethod = "POST"
        post.httpBody = Data("x".utf8)
        post.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        post.setValue("session=1", forHTTPHeaderField: "Cookie")
        let elsewhere = ExtensionFetch.redirected(post, to: URL(string: "https://other.example/")!, status: 302)
        #expect(elsewhere.httpMethod == "GET")
        #expect(elsewhere.httpBody == nil)
        #expect(elsewhere.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(elsewhere.value(forHTTPHeaderField: "Cookie") == nil)
        let same = ExtensionFetch.redirected(post, to: URL(string: "https://claude.ai/home")!, status: 307)
        #expect(same.httpMethod == "POST")
        #expect(same.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(same.value(forHTTPHeaderField: "Cookie") == nil)
    }

    @Test func clickIDsComeOffLinks() {
        let url = URL(string: "https://shop.example/item?id=7&gclid=abc&fbclid=x&utm_source=news")!
        #expect(PrivacySwitches.withoutClickIDs(url)?.absoluteString == "https://shop.example/item?id=7&utm_source=news")
        #expect(PrivacySwitches.withoutClickIDs(URL(string: "https://example.com/?msclkid=1")!)?.absoluteString == "https://example.com/")
        #expect(PrivacySwitches.withoutClickIDs(URL(string: "https://example.com/?q=gclid")!) == nil)
    }

    @Test func userAgentNamesTheInstalledSafari() {
        #expect(SafariUserAgent.applicationName.hasPrefix("Version/"))
        #expect(SafariUserAgent.applicationName.hasSuffix(" Safari/605.1.15"))
        #expect(!SafariUserAgent.safariVersion.isEmpty)
    }

    /// 1Password's helper refuses a browser whose host isn't in the browser's process group.
    @Test func hostStaysInBrowsersProcessGroup() throws {
        guard #available(macOS 15.4, *) else { return }
        let host = SpawnedHost(program: URL(filePath: "/bin/sleep"), arguments: ["2"], input: Pipe(), output: Pipe())
        try host.run()
        defer { host.terminate() }
        #expect(host.processIdentifier > 0)
        #expect(getpgid(host.processIdentifier) == getpgrp())
    }

    @Test func spotsAnAppRefusingBrowsa() {
        guard #available(macOS 15.4, *) else { return }
        #expect(ExtensionNativeHosts.isRefusal(["type": "error", "error": ["kind": "BrowserVerificationFailed", "reason": "UnknownBrowser"]]))
        #expect(ExtensionNativeHosts.isRefusal("UnknownBrowser"))
        #expect(!ExtensionNativeHosts.isRefusal(["type": "hello", "browser_state": "Known"]))
        #expect(!ExtensionNativeHosts.isRefusal(NSNumber(value: 3)))
    }

    @MainActor @Test func throttleHoldsOffRapidRestarts() throws {
        guard #available(macOS 15.4, *) else { return }
        do {
            let now = Date()
            for i in 0..<ExtensionNativeHosts.burst {
                try ExtensionNativeHosts.admit("test.host", origin: "chrome-extension://x/", now: now + Double(i) * 0.1)
            }
            #expect(throws: (any Error).self) {
                try ExtensionNativeHosts.admit("test.host", origin: "chrome-extension://x/", now: now + 1)
            }
            try ExtensionNativeHosts.admit("test.host", origin: "chrome-extension://x/", now: now + ExtensionNativeHosts.window + 1)
        }
    }
}
#endif
