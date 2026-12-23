import AppKit
import BrowserCore
import BrowserEngine

/// Loads a page out of sight, reads its words and closes it.
@MainActor
enum PageReader {
    struct Problem: Error { let message: String }

    static func read(_ url: URL, selector: String?, profile: BrowsingProfile, engine: any BrowserEngine) async -> Result<String, Problem> {
        let delegate = Delegate(host: url.host())
        let page = engine.makePage(options: PageOptions(profile: profile, url: url, skipsCache: true), delegate: delegate)
        // Laid out at an ordinary width, so sites don't serve their phone page.
        page.view.frame = CGRect(x: 0, y: 0, width: 1280, height: 900)
        defer { page.close() }
        let deadline = Date.now.addingTimeInterval(30)
        while !delegate.finished, delegate.error == nil, Date.now < deadline { try? await Task.sleep(for: .milliseconds(200)) }
        if let error = delegate.error { return .failure(Problem(message: error)) }
        guard delegate.finished else { return .failure(Problem(message: String(localized: "The page took too long"))) }
        // Signed out, most likely: the sign-in page isn't what you wanted to watch.
        if let now = page.state.url?.host(), let then = url.host(), site(now) != site(then) {
            return .failure(Problem(message: String(localized: "The page went to \(now). You may need to sign in again.")))
        }
        // Pages fill in after loading: wait until the words hold still, for up to 8 seconds.
        var last: String?
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(1))
            let text = try? await page.evaluate(script(selector), inWorld: "browsa.notify") as? String
            if let text, !text.isEmpty, text == last { return .success(text) }
            last = text
        }
        if let last, !last.isEmpty { return .success(last) }
        return .failure(Problem(message: selector == nil ? String(localized: "The page is empty") : String(localized: "That part of the page is gone")))
    }

    /// Loads a page out of sight and takes a picture of it, once it has had a moment to fill in. Nil when signed out or broken.
    static func picture(of url: URL, width: CGFloat = 640, profile: BrowsingProfile, engine: any BrowserEngine) async -> NSImage? {
        let delegate = Delegate(host: url.host())
        let page = engine.makePage(options: PageOptions(profile: profile, url: url), delegate: delegate)
        page.view.frame = CGRect(x: 0, y: 0, width: 1280, height: 900)
        page.isMuted = true
        // WebKit only draws pages that are in a window. This one is never put on screen.
        let window = NSWindow(contentRect: page.view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        defer { page.close(); window.close() }
        let deadline = Date.now.addingTimeInterval(20)
        while !delegate.finished, delegate.error == nil, Date.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
        guard delegate.finished, let now = page.state.url?.host(), now == url.host() || site(now) == site(url.host() ?? "") && !now.hasPrefix("accounts.") else { return nil }
        // Web apps draw themselves after loading: wait until the amount of text holds still, for up to 6 seconds.
        var last = -1
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(500))
            let count = (try? await page.evaluate("return document.body?.innerText.length ?? 0;", inWorld: "browsa.notify") as? NSNumber)?.intValue ?? 0
            if count > 40, count == last { break }
            last = count
        }
        guard let shot = await page.snapshot(snapshotWidth: width) else { return nil }
        return NSImage(cgImage: shot, size: NSSize(width: shot.width, height: shot.height))
    }

    /// "www.shop.nl" and "shop.nl" are the same place; so are two hosts that end alike.
    static func site(_ host: String) -> String { host.lowercased().split(separator: ".").suffix(2).joined(separator: ".") }

    static func script(_ selector: String?) -> String {
        guard let selector else { return "return (document.querySelector('main') || document.body)?.innerText ?? '';" }
        return "return document.querySelector(\(PageBoost.jsString(selector)))?.innerText ?? '';"
    }

    private final class Delegate: EnginePageDelegate {
        var finished = false
        var error: String?
        let host: String?
        init(host: String?) { self.host = host }

        func page(_ page: any EnginePage, didFinish url: URL, title: String) { finished = true }
        func page(_ page: any EnginePage, didFailWith error: NSError) { self.error = error.localizedDescription }
        func pageContentProcessDidTerminate(_ page: any EnginePage) { error = String(localized: "The page stopped working") }
        /// Only web pages: an unseen page never opens an app or saves a file.
        func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
            ["http", "https", "about", "blob", "data"].contains(request.url.scheme?.lowercased() ?? "") && !request.wantsNewTab ? .allow : .cancel
        }
    }
}
