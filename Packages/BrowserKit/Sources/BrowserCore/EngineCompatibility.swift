import Foundation

/// Which sites open on which engine, for the Chromium Compatibility plugin. WebKit unless a site says otherwise.
public struct EngineRules: Codable, Equatable, Sendable {
    public enum Engine: String, Codable, Sendable { case webkit, chromium }

    /// For sites with no choice of their own.
    public var standard = Engine.webkit
    /// By site ("shop.nl" covers "www.shop.nl"). A site you sent back to WebKit is kept too, so Browsa doesn't
    /// move it again by itself.
    public private(set) var sites: [String: Engine] = [:]

    public init() {}

    /// A site's own choice, if it has one. The longest name that fits wins.
    public func choice(for host: String?) -> Engine? {
        guard let host = Self.bare(host) else { return nil }
        return sites.filter { host == $0.key || host.hasSuffix("." + $0.key) }.max { $0.key.count < $1.key.count }?.value
    }

    public func engine(for url: URL?) -> Engine {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .webkit }
        return choice(for: url.host()) ?? standard
    }

    public mutating func set(_ engine: Engine?, for host: String) {
        guard let host = Self.bare(host) else { return }
        sites[host] = engine
    }

    public static func bare(_ host: String?) -> String? {
        guard let h = host?.lowercased(), !h.isEmpty else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// Sign-in pages a site sends you through. A Chromium tab stays on Chromium for them, so the sign-in lands in the
    /// cookies of the engine that needs it.
    static let signIn = ["accounts.google.com", "login.microsoftonline.com", "login.live.com", "login.microsoft.com", "appleid.apple.com",
                         "idmsa.apple.com", "github.com/login", "auth0.com", "okta.com", "onelogin.com", "accounts.spotify.com"]

    /// Whether a link followed in a Chromium tab hands the tab back to WebKit: only one you clicked yourself, to
    /// another site that belongs there. Redirects and sign-ins stay, or the site would lose its place.
    public func leavesChromium(from page: URL?, to url: URL, clicked: Bool) -> Bool {
        guard clicked, engine(for: url) == .webkit, let to = Self.bare(url.host()) else { return false }
        if let from = Self.bare(page?.host()), to == from || to.hasSuffix("." + from) || from.hasSuffix("." + to) { return choice(for: to) == .webkit }
        let address = to + url.path()
        return !Self.signIn.contains { to == $0 || to.hasSuffix("." + $0) || address.hasPrefix($0) }
    }
}

/// Whether a page seems not to work in WebKit, judged from what it shows once loaded.
public enum PageTrouble: Equatable, Sendable {
    /// The page itself says it needs another browser. Sure enough to switch without asking.
    case asksForAnotherBrowser
    /// Nothing is on the page at all. Could be the site, so it's only offered.
    case blank

    /// - text: the page's visible words. - things: pictures, videos, fields, frames and the like on it.
    public static func judge(text: String, things: Int) -> PageTrouble? {
        let t = text.lowercased().replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if t.isEmpty { return things == 0 ? .blank : nil }
        // Only a page that's little more than the notice: an article about browsers says these things too.
        guard t.count < 1200 else { return nil }
        return phrases.contains { t.range(of: $0, options: .regularExpression) != nil } ? .asksForAnotherBrowser : nil
    }

    private static let phrases = [
        #"(browser|safari|webkit)( version)? (is not|isn't|is no longer|is currently not) (currently |yet |fully )?(supported|compatible)"#,
        #"(does not|doesn't|do not|don't) (currently |yet )?support (your|this) (web )?browser"#,
        #"(does not|doesn't|do not|don't) (currently |yet )?support safari"#,
        #"(unsupported|incompatible) (web )?browser"#,
        #"browser not supported"#,
        #"(please|must|need to|try) (use|using|switch to|switching to|open (this|it) in|install|download) (the latest (version of )?)?(google )?(chrome|chromium|a chromium|a supported browser)"#,
        #"only (works|available|supported|runs) (in|on) (google )?(chrome|chromium)"#,
        #"requires (google )?(chrome|a chromium)"#,
    ]
}
