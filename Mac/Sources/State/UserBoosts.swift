import Foundation
import AppKit
import Observation
import BrowserCore
import BrowserEngine

/// A Boost you make yourself for one site, like Arc's: a font, a tint, things zapped away, and CSS and a
/// script if you want them. Stored on this Mac and never sent anywhere.
///
/// Ready-made Boosts (`Boost`, like LinkedIn Tidy Feed) sit beside these and are turned on by id. The engine
/// runs these through `BoostsConfigurable.userBoosts`: styles go in before the page draws, scripts after it
/// loads, both in their own world. That world keeps a Boost apart from the page's JavaScript, but a script
/// still reads and changes the whole page (what you type included) and can make requests to the site as you,
/// so an imported Boost with a script asks before it first runs (`awaitsScriptReview`).
struct SiteBoost: Codable, Identifiable, Equatable {
    enum Font: String, Codable, CaseIterable, Identifiable {
        case site, system, serif, rounded, mono
        var id: String { rawValue }
        var title: String {
            switch self {
            case .site: String(localized: "Original")
            case .system: String(localized: "System")
            case .serif: String(localized: "Serif")
            case .rounded: String(localized: "Rounded")
            case .mono: String(localized: "Mono")
            }
        }
        var family: String? {
            switch self {
            case .site: nil
            case .system: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif"
            case .serif: "'New York', ui-serif, Georgia, serif"
            case .rounded: "ui-rounded, 'SF Pro Rounded', -apple-system, sans-serif"
            case .mono: "ui-monospace, 'SF Mono', Menlo, monospace"
            }
        }
    }

    var id = UUID()
    /// "github.com" also covers its subdomains.
    var host: String
    var isOn = true
    var font: Font = .site
    /// The site's accent colour swapped for this hue (0–360). Nil keeps the site's own. Stored as
    /// "tint", its name when it was a wash over the page.
    var tint: Double?
    /// Dark or Muted, or the site as it comes.
    var look: BoostColour.Look = .original
    /// Elements picked with Zap, hidden on every visit.
    var zaps: [Zap] = []
    var css = ""
    var script = ""
    var created = Date()
    /// Imported with a script nobody here has looked at yet: turning it on shows the script and asks first.
    var awaitsScriptReview = false

    struct Zap: Codable, Equatable, Identifiable {
        var id = UUID()
        var selector: String
        /// What it was, in a few words, for the list ("div · Recommended for you").
        var label: String
    }

    init(host: String) { self.host = host }

    private enum CodingKeys: String, CodingKey {
        case id, host, isOn, font, tint, look, zaps, css, script, created, awaitsScriptReview
    }

    /// Boosts saved before a setting existed still load, with that setting at its default.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        host = try c.decode(String.self, forKey: .host)
        isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
        font = (try? c.decodeIfPresent(Font.self, forKey: .font)) ?? .site
        tint = try c.decodeIfPresent(Double.self, forKey: .tint)
        look = (try? c.decodeIfPresent(BoostColour.Look.self, forKey: .look)) ?? .original
        zaps = try c.decodeIfPresent([Zap].self, forKey: .zaps) ?? []
        css = try c.decodeIfPresent(String.self, forKey: .css) ?? ""
        script = try c.decodeIfPresent(String.self, forKey: .script) ?? ""
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        awaitsScriptReview = try c.decodeIfPresent(Bool.self, forKey: .awaitsScriptReview) ?? false
    }

    var hasScript: Bool { !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Everything the choices add up to, as one style sheet.
    var effectiveCSS: String {
        var parts: [String] = []
        if let family = font.family {
            parts.append(":where(body, p, li, h1, h2, h3, h4, h5, h6, a, td, th, dd, dt, blockquote, input, textarea, button, label, figcaption) { font-family: \(family) !important; }")
        }
        if let look = look.css { parts.append(look) }
        if !zaps.isEmpty {
            parts.append(zaps.map(\.selector).joined(separator: ",\n") + " { display: none !important; }")
        }
        if !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(css) }
        return parts.joined(separator: "\n")
    }

    /// The accent swap (it reads the page, so it's a script), then the script you wrote.
    var effectiveScript: String {
        var parts: [String] = []
        if let tint { parts.append(BoostColour.accentOnLoad(tint)) }
        if !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(script) }
        return parts.joined(separator: "\n")
    }

    var isEmpty: Bool {
        font == .site && tint == nil && look == .original && zaps.isEmpty
            && css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What it changes, in a few words, for lists: "Serif · Tint · 2 zapped".
    var summary: String {
        var parts: [String] = []
        if font != .site { parts.append(font.title) }
        if look != .original { parts.append(look.title) }
        if tint != nil { parts.append(String(localized: "Accent")) }
        if !zaps.isEmpty { parts.append(String(localized: "\(zaps.count) zapped")) }
        if !css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("CSS") }
        if !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(String(localized: "Script")) }
        return parts.isEmpty ? String(localized: "Nothing yet") : parts.joined(separator: " · ")
    }

    /// The part of the address a Boost is keyed by: the host without "www.".
    static func key(for url: URL?) -> String? {
        guard let url, url.scheme == "http" || url.scheme == "https", var host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    func matches(_ host: String) -> Bool { host == self.host || host.hasSuffix("." + self.host) }

    /// Whether `host` names one site rather than a whole domain ending. A Boost also covers subdomains, so
    /// one for "com" or "github.io" would run on every .com site or every GitHub Pages site.
    static func isSiteHost(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if host.lowercased() == "localhost" { return true }
        guard labels.count >= 2, !labels.contains(where: \.isEmpty) else { return false }
        if sharedSuffixes.contains(labels.suffix(2).joined(separator: ".")) && labels.count == 2 { return false }
        if sharedSuffixes.contains(labels.suffix(3).joined(separator: ".")) && labels.count == 3 { return false }
        // Country endings like co.uk and com.au: a second-level label that only ever groups sites.
        if labels.count == 2, labels[1].count == 2, countryGroupings.contains(labels[0]) { return false }
        return true
    }

    /// Endings where anyone can have a site of their own (from the public suffix list's private section).
    static let sharedSuffixes: Set<String> = [
        "github.io", "gitlab.io", "pages.dev", "workers.dev", "vercel.app", "netlify.app", "herokuapp.com",
        "web.app", "firebaseapp.com", "blogspot.com", "azurewebsites.net", "cloudfront.net", "appspot.com",
        "glitch.me", "fly.dev", "onrender.com", "ngrok.io", "ngrok-free.app", "s3.amazonaws.com", "myshopify.com",
        "wixsite.com", "substack.com", "neocities.org", "surge.sh", "repl.co", "replit.app", "duckdns.org",
    ]
    /// Second-level labels countries use to group sites: co.uk, com.au, org.nz, ac.jp…
    static let countryGroupings: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac", "or", "ne", "go", "gob", "mil", "nic", "id", "asn"]
}

/// The Boosts you've made, saved in `Browser/boosts.json`.
@MainActor @Observable
final class BoostStore {
    static let shared = BoostStore()

    private(set) var boosts: [SiteBoost] = []
    @ObservationIgnored private weak var engine: (any BoostsConfigurable)?
    @ObservationIgnored private let fileURL = AppFolders.support.appending(path: "Browser/boosts.json")
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The accent last previewed on each open page, so turning it off puts the page back.
    @ObservationIgnored private var lastPreviewAccent: [ObjectIdentifier: Double] = [:]
    @ObservationIgnored private var accentTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// The Library's Boosts switch is off: nothing applies, nothing is lost.
    var paused = false {
        didSet { if paused != oldValue { push() } }
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([SiteBoost].self, from: data) {
            boosts = saved
        }
    }

    /// Called once the engine exists. Pages loaded from now on get every Boost that's on.
    func attach(engine: (any BoostsConfigurable)?) {
        self.engine = engine
        push()
    }

    func boost(for url: URL?) -> SiteBoost? {
        guard let key = SiteBoost.key(for: url) else { return nil }
        return boosts.first { $0.host == key } ?? boosts.first { $0.matches(key) }
    }

    /// The Boost for this site, or a new empty one (not saved until it changes something).
    func boostOrNew(for url: URL?) -> SiteBoost? {
        if let b = boost(for: url) { return b }
        guard let key = SiteBoost.key(for: url) else { return nil }
        return SiteBoost(host: key)
    }

    /// Saves a change. A Boost that changes nothing isn't kept, so trying one out and undoing it leaves no trace.
    func save(_ boost: SiteBoost) {
        var boost = boost
        // An imported script runs only once it's been looked at (`approveScript`).
        if boost.isOn, boost.awaitsScriptReview, boost.hasScript { boost.isOn = false }
        if let i = boosts.firstIndex(where: { $0.id == boost.id }) {
            if boost.isEmpty { boosts.remove(at: i) } else { boosts[i] = boost }
        } else if !boost.isEmpty {
            boosts.append(boost)
        } else {
            return
        }
        changed()
    }

    func setOn(_ id: UUID, _ on: Bool) {
        guard let i = boosts.firstIndex(where: { $0.id == id }), boosts[i].isOn != on else { return }
        if on, !Self.approveScript(&boosts[i]) { return }
        boosts[i].isOn = on
        changed()
    }

    /// Before an imported Boost's script first runs: shows the site and the script and asks. True if it
    /// may run (it has no script waiting, or you said yes); the Boost then stops asking.
    static func approveScript(_ boost: inout SiteBoost) -> Bool {
        guard boost.awaitsScriptReview, boost.hasScript else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Run this Boost's script on \(boost.host)?")
        alert.informativeText = String(localized: "It came from a file someone shared. A Boost's script can read and change everything on \(boost.host) and its subdomains, including what you type, and can make requests there as you. Only turn it on if you trust where it came from.")
        let code = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 160))
        code.string = String(boost.script.prefix(4000)) + (boost.script.count > 4000 ? "\n…" : "")
        code.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        code.isEditable = false
        let scroll = NSScrollView(frame: code.frame)
        scroll.documentView = code
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.addButton(withTitle: String(localized: "Turn On"))
        alert.addButton(withTitle: String(localized: "Keep Off"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        boost.awaitsScriptReview = false
        return true
    }

    /// A new, empty Boost for a site you type in the Library. Kept once it changes something.
    func newBoost(forAddress address: String) -> SiteBoost? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let key = SiteBoost.key(for: URL(string: text)), SiteBoost.isSiteHost(key) else { return nil }
        return boostOrNew(for: URL(string: text))
    }

    /// A Boost as a file to share: what it changes, without this Mac's id or dates.
    struct SharedFile: Codable {
        var browsaBoost = 1
        var boost: SiteBoost
    }

    static func exportData(_ boost: SiteBoost) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var shared = boost
        shared.awaitsScriptReview = false
        return try? encoder.encode(SharedFile(boost: shared))
    }

    /// Reads a shared Boost. It comes in off, as a new Boost, so you see what it does before it runs.
    static func importBoost(from data: Data) -> SiteBoost? {
        guard let file = try? JSONDecoder().decode(SharedFile.self, from: data), file.browsaBoost == 1,
              let host = SiteBoost.key(for: URL(string: "https://" + file.boost.host)), SiteBoost.isSiteHost(host) else { return nil }
        var boost = file.boost
        boost.id = UUID()
        boost.host = host
        boost.isOn = false
        boost.created = Date()
        boost.awaitsScriptReview = boost.hasScript
        return boost
    }

    /// Adds an imported Boost, replacing yours for the same site.
    func add(imported boost: SiteBoost) {
        boosts.removeAll { $0.host == boost.host }
        boosts.append(boost)
        changed()
    }

    func remove(_ id: UUID) {
        boosts.removeAll { $0.id == id }
        changed()
    }

    private func changed() {
        push()
        saveTask?.cancel()
        let snapshot = boosts, url = fileURL
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(snapshot).write(to: url, options: .atomic)
        }
    }

    private func push() {
        engine?.userBoosts = paused ? [] : boosts.filter(\.isOn).map { PageBoost(host: $0.host, css: $0.effectiveCSS, script: $0.effectiveScript) }
    }

    /// Shows a Boost's style on a page now, without reloading. Its script runs on the next load.
    func preview(_ boost: SiteBoost?, on page: any EnginePage) async {
        let on = boost?.isOn == true
        let css = on ? boost?.effectiveCSS ?? "" : ""
        _ = try? await page.evaluate(PageBoost.previewSource(css: css), inWorld: PageBoost.world)
        // The accent swap reads the page; only worth running if it's on, or was.
        let hue = on ? boost?.tint : nil
        let key = ObjectIdentifier(page)
        guard hue != nil || lastPreviewAccent[key] != nil, hue != lastPreviewAccent[key] else { return }
        lastPreviewAccent[key] = hue
        // Dragging along the strip changes it every frame: recolour once it settles a moment.
        accentTasks[key]?.cancel()
        accentTasks[key] = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            _ = try? await page.evaluate(BoostColour.accentSource(hue) + "\nreturn true;", inWorld: PageBoost.world)
        }
    }
}

/// Zap: point at something on the page and click to hide it. Esc stops.
enum ZapPicker {
    /// Resolves with `{ selector, label }`, its frame and where it was clicked, or null on Esc. The element is still
    /// there then, kept in `__browsaZapped`: `hide` takes it away.
    static let script = picker(String(localized: "Click to zap · Esc to stop"), "255,59,48")

    private static func picker(_ tip: String, _ rgb: String) -> String { """
    window.__browsaStopZap?.();
    return await new Promise((resolve) => {
      const box = document.createElement('div');
      box.style.cssText = 'position:fixed;pointer-events:none;z-index:2147483647;border:2px solid rgb(\(rgb));background:rgba(\(rgb),.12);border-radius:6px;transition:all .06s ease-out;';
      const tip = document.createElement('div');
      tip.style.cssText = 'position:fixed;z-index:2147483647;pointer-events:none;font:600 11px -apple-system;color:#fff;background:rgb(\(rgb));padding:3px 8px;border-radius:999px;';
      tip.textContent = '\(tip)';
      document.documentElement.append(box, tip);
      let target = null;
      const describe = (el) => {
        const text = (el.getAttribute('aria-label') || el.innerText || el.alt || '').trim().replace(/\\s+/g, ' ').slice(0, 40);
        return el.tagName.toLowerCase() + (text ? ' · ' + text : '');
      };
      const selectorFor = (el) => {
        const esc = (s) => (window.CSS && CSS.escape) ? CSS.escape(s) : s;
        const parts = [];
        let node = el;
        while (node && node.nodeType === 1 && node !== document.documentElement && parts.length < 7) {
          if (node.id && document.querySelectorAll('#' + esc(node.id)).length === 1 && !/\\d{3,}/.test(node.id)) {
            parts.unshift('#' + esc(node.id));
            break;
          }
          let part = node.tagName.toLowerCase();
          const stable = [...node.classList].filter(c => c.length < 30 && !/\\d{3,}|^(css|sc|jsx|_)-?[a-z0-9]{4,}$/i.test(c)).slice(0, 2);
          if (stable.length) part += '.' + stable.map(esc).join('.');
          const parent = node.parentElement;
          if (parent) {
            const same = [...parent.children].filter(c => c.tagName === node.tagName);
            if (same.length > 1) part += ':nth-of-type(' + (same.indexOf(node) + 1) + ')';
          }
          parts.unshift(part);
          node = node.parentElement;
        }
        return parts.join(' > ');
      };
      const move = (e) => {
        const el = document.elementFromPoint(e.clientX, e.clientY);
        if (!el || el === box || el === tip) return;
        target = el;
        const r = el.getBoundingClientRect();
        Object.assign(box.style, { left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px' });
        Object.assign(tip.style, { left: Math.max(4, r.left) + 'px', top: Math.max(4, r.top - 24) + 'px' });
      };
      const finish = (value) => {
        removeEventListener('mousemove', move, true);
        removeEventListener('click', click, true);
        removeEventListener('keydown', key, true);
        box.remove(); tip.remove();
        delete window.__browsaStopZap;
        resolve(value);
      };
      window.__browsaStopZap = () => finish(null);
      const click = (e) => {
        e.preventDefault(); e.stopPropagation();
        if (!target) return finish(null);
        const r = target.getBoundingClientRect();
        window.__browsaZapped = target;
        target.__browsaStyle = target.getAttribute('style');
        finish({ selector: selectorFor(target), label: describe(target), x: r.left, y: r.top, w: r.width, h: r.height,
                 cx: e.clientX, cy: e.clientY });
      };
      const key = (e) => { if (e.key === 'Escape') { e.preventDefault(); finish(null); } };
      addEventListener('mousemove', move, true);
      addEventListener('click', click, true);
      addEventListener('keydown', key, true);
    });
    """ }

    /// Points at a part of the page without touching it, for Notify Me.
    @MainActor static func choose(on page: any EnginePage) async -> SiteBoost.Zap? {
        guard let raw = try? await page.evaluate(picker(String(localized: "Click the part to watch · Esc to stop"), "0,122,255"), inWorld: PageBoost.world) as? [String: Any],
              let selector = raw["selector"] as? String, !selector.isEmpty else { return nil }
        return SiteBoost.Zap(selector: selector, label: raw["label"] as? String ?? selector)
    }

    /// Takes the element away. With `slowly` it goes invisible at once, under its dust, and a moment later the page
    /// closes the gap it leaves: only where it's a block on a row of its own, since anything else would jump about.
    private static func hide(slowly: Bool) -> String {
        """
        const el = window.__browsaZapped;
        if (!el) return false;
        const set = (k, v) => el.style.setProperty(k, v, 'important');
        if (\(slowly)) {
          set('transition', 'none'); set('opacity', '0'); set('pointer-events', 'none');
          await new Promise(done => setTimeout(done, 420));
          const cs = getComputedStyle(el), up = el.parentElement ? getComputedStyle(el.parentElement) : null;
          const ownRow = /^(block|flex|grid|flow-root|list-item)$/.test(cs.display) && /^(static|relative|sticky)$/.test(cs.position)
            && cs.float === 'none' && up && (/^(block|flow-root|list-item)$/.test(up.display) || (up.display === 'flex' && up.flexDirection.startsWith('column')));
          const h = el.getBoundingClientRect().height;
          if (ownRow && h > 0 && h < innerHeight * 3) {
            set('overflow', 'hidden'); set('box-sizing', 'border-box'); set('min-height', '0'); set('max-height', 'none');
            const zero = { height: '0px', marginTop: '0px', marginBottom: '0px', paddingTop: '0px', paddingBottom: '0px', borderTopWidth: '0px', borderBottomWidth: '0px' };
            const closing = el.animate([{ height: el.offsetHeight + 'px' }, zero], { duration: 380, easing: 'cubic-bezier(.32,.0,.12,1)', fill: 'forwards' });
            await Promise.race([closing.finished.catch(() => {}), new Promise(done => setTimeout(done, 700))]);
            set('display', 'none');
            closing.cancel();
          }
        }
        set('display', 'none');
        return true;
        """
    }

    /// Once the Boost's own style sheet hides it, gives the element its own style back, so Bring It Back shows it
    /// without a reload. If the Boost isn't hiding it (it's off), it stays hidden until then.
    private static let release = """
    const el = window.__browsaZapped;
    delete window.__browsaZapped;
    if (!el) return false;
    const now = el.getAttribute('style');
    if (el.__browsaStyle === null) el.removeAttribute('style'); else el.setAttribute('style', el.__browsaStyle ?? '');
    delete el.__browsaStyle;
    if (getComputedStyle(el).display !== 'none') el.setAttribute('style', now ?? '');
    return true;
    """

    /// The page being pointed at now.
    @MainActor private static var picking: (any EnginePage)?
    /// Which go this is, so one that was stopped doesn't end the next.
    @MainActor private static var turn = 0

    /// Calls it off, from Browsa's side: the page only hears Escape while it has the keyboard, and it often hasn't
    /// (Zap starts from a panel, a menu or the command bar). False if nothing was being zapped, or not in `window`.
    @MainActor @discardableResult static func stop(in window: NSWindow? = nil) -> Bool {
        guard let page = picking, window == nil || page.view.window === window else { return false }
        picking = nil
        Task { _ = try? await page.evaluate("window.__browsaStopZap?.(); return true;", inWorld: PageBoost.world) }
        return true
    }

    /// Asking again while it's on turns it off.
    @MainActor static func pick(on page: any EnginePage) async -> SiteBoost.Zap? {
        let again = picking === page
        if stop(), again { return nil }
        ZapDust.prepare()
        picking = page
        turn += 1
        let mine = turn
        let answer = try? await page.evaluate(script, inWorld: PageBoost.world)
        if turn == mine { picking = nil }
        guard let raw = answer as? [String: Any],
              let selector = raw["selector"] as? String, !selector.isEmpty else { return nil }
        await remove(raw, on: page)
        Task {
            // The caller saves the Boost and puts its style sheet on the page first.
            try? await Task.sleep(for: .seconds(1))
            _ = try? await page.evaluate(release, inWorld: PageBoost.world)
        }
        return SiteBoost.Zap(selector: selector, label: raw["label"] as? String ?? selector)
    }

    /// The element comes apart into dust where you see it, and the page closes up behind it.
    @MainActor private static func remove(_ raw: [String: Any], on page: any EnginePage) async {
        var scattered = false
        let n = { (key: String) in raw[key] as? Double ?? 0 }
        let zoom = max(page.zoom, 0.1), view = page.view
        let frame = CGRect(x: n("x") * zoom, y: n("y") * zoom, width: n("w") * zoom, height: n("h") * zoom)
        let seen = frame.intersection(view.bounds)
        if !Motion.reduced, !seen.isNull, seen.width > 2, seen.height > 2 {
            let inView = view.isFlipped ? seen : CGRect(x: seen.minX, y: view.bounds.height - seen.maxY, width: seen.width, height: seen.height)
            if let image = await page.snapshot(rect: inView) {
                scattered = await ZapDust.scatter(image, at: seen, from: CGPoint(x: n("cx") * zoom, y: n("cy") * zoom), over: view)
            }
        }
        _ = try? await page.evaluate(hide(slowly: scattered), inWorld: PageBoost.world)
    }

    /// Zaps something on the current page into its site's Boost, from the site icon menu or ⌘K.
    @MainActor static func zapOnCurrentPage(in browser: Browser) {
        guard browser.currentTab?.isPrivate != true else {
            browser.showToast(String(localized: "Boosts aren't saved from private tabs")); return
        }
        // Behind an error page there's nothing to point at.
        guard let url = browser.currentTab?.url, browser.currentTab?.loadError == nil, let page = browser.currentController?.page,
              BoostStore.shared.boostOrNew(for: url) != nil else { return }
        Task {
            guard let zap = await pick(on: page), var boost = BoostStore.shared.boostOrNew(for: url) else { return }
            let wasOn = boost.isOn
            boost.zaps.append(zap)
            // An imported script still asks before it first runs; the zap is kept either way.
            if BoostStore.approveScript(&boost) { boost.isOn = true }
            BoostStore.shared.save(boost)
            await BoostStore.shared.preview(boost, on: page)
            browser.showToast(String(localized: "Zapped. It stays hidden on \(boost.host)"), actions: [
                ToastAction(title: String(localized: "Undo")) {
                    // Only this zap: the Boost may have changed since.
                    guard var now = BoostStore.shared.boosts.first(where: { $0.id == boost.id }) else { return }
                    now.zaps.removeAll { $0.id == zap.id }
                    if !wasOn { now.isOn = false }
                    BoostStore.shared.save(now)
                    if browser.currentController?.page === page { Task { await BoostStore.shared.preview(now, on: page) } }
                }
            ])
        }
    }
}
