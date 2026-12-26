import AppKit
import Observation
import BrowserCore
import BrowserEngine

/// Chromium Compatibility: a site that doesn't work in WebKit opens on Chromium instead, in the same tab. Browsa
/// does it by itself when a page says it needs another browser, or you do it from the puzzle piece. The choice is
/// kept per site, except from private tabs. Chromium is a separate add-on: without it (`engine` is nil) every page
/// stays on WebKit and nothing here shows.
@MainActor @Observable
final class Compatibility {
    static let shared = Compatibility()

    /// The add-on's engine, once it's there.
    private(set) var engine: (any BrowserEngine)?
    var rules = EngineRules() { didSet { save() } }
    @ObservationIgnored private weak var library: Library?
    /// Private tabs' choices, forgotten with the tab.
    @ObservationIgnored private var forTab: [UUID: EngineRules.Engine] = [:]
    /// Sites already offered this session, so a blank page asks once.
    @ObservationIgnored private var offered: Set<String> = []

    private static let key = "compatibility.rules"

    var isOn: Bool { engine != nil && library?.workbench.isEnabled("chromium") == true }

    func start(library: Library) {
        self.library = library
        if let data = UserDefaults.standard.data(forKey: Self.key), let kept = try? JSONDecoder().decode(EngineRules.self, from: data) { rules = kept }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// Called by the add-on once it has loaded.
    func use(_ chromium: any BrowserEngine) {
        engine = chromium
        library?.engineChooser = { [weak self] tab, url in
            guard let self, let library = self.library else { return chromium }
            guard self.isOn else { return library.engine }
            let wanted = self.forTab[tab.id] ?? self.rules.engine(for: url)
            if wanted == .chromium { return chromium }
            // A sign-in the site sent this tab through stays with it.
            if let current = library.existingController(for: tab), current.engineID == chromium.info.id, let url,
               !self.rules.leavesChromium(from: tab.url, to: url, clicked: true), self.rules.choice(for: url.host()) == nil { return chromium }
            return library.engine
        }
    }

    func isOnChromium(_ tab: BrowserTab, in library: Library) -> Bool {
        guard let engine else { return false }
        return library.existingController(for: tab)?.engineID == engine.info.id
    }

    /// Moves the tab and remembers it for the site.
    func move(_ tab: BrowserTab, url: URL, toChromium: Bool, in browser: Browser) {
        let to: EngineRules.Engine = toChromium ? .chromium : .webkit
        if tab.isPrivate { forTab[tab.id] = to } else if let host = url.host() { rules.set(to, for: host) }
        browser.library.swapEngine(of: tab, to: url, source: .reload)
    }

    /// Looks at a page that has just loaded in WebKit.
    func check(_ page: any EnginePage, of tab: BrowserTab, in browser: Browser?) {
        guard isOn, let browser, let url = page.state.url, let host = url.host(), url.scheme == "https" || url.scheme == "http",
              !isOnChromium(tab, in: browser.library), forTab[tab.id] == nil, rules.choice(for: host) == nil else { return }
        Task { [weak page] in
            // Web apps fill in after they load.
            try? await Task.sleep(for: .seconds(3))
            guard let page, page.state.url == url, tab.url == url, self.isOn,
                  let seen = try? await page.evaluate(Self.look, inWorld: "browsa.compat") as? [String: Any],
                  let trouble = PageTrouble.judge(text: seen["text"] as? String ?? "", things: seen["things"] as? Int ?? 1) else { return }
            switch trouble {
            case .asksForAnotherBrowser:
                self.move(tab, url: url, toChromium: true, in: browser)
                browser.showToast(String(localized: "\(host) asked for another browser, so it’s on Chromium"), actions: [
                    ToastAction(title: String(localized: "Switch Back")) { self.move(tab, url: url, toChromium: false, in: browser) }
                ])
            case .blank: self.offer(tab, url: url, because: String(localized: "\(host) looks empty"), in: browser)
            }
        }
    }

    /// For things that may be the site's own fault: asks rather than switching. Once per site.
    func offer(_ tab: BrowserTab, url: URL, because reason: String, in browser: Browser) {
        guard isOn, let host = url.host(), offered.insert(host).inserted, !isOnChromium(tab, in: browser.library) else { return }
        browser.showToast(reason, actions: [
            ToastAction(title: String(localized: "Try Chromium")) { self.move(tab, url: url, toChromium: true, in: browser) }
        ])
    }

    private static let look = """
    const b = document.body;
    return { text: (b?.innerText ?? '').slice(0, 1300),
             things: document.querySelectorAll('img,svg,canvas,video,audio,iframe,embed,object,input,textarea,button').length };
    """
}
