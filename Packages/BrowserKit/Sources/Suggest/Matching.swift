import Foundation

public enum URLNormalizer {
    /// "https://www.GitHub.com/foo/" -> "github.com/foo"
    public static func key(for url: URL) -> String {
        var host = (url.host() ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path()
        while path.hasSuffix("/") { path.removeLast() }
        var key = host + path
        if let q = url.query(), !q.isEmpty { key += "?" + q }
        return key
    }

    public static func displayHost(_ url: URL) -> String {
        var host = url.host() ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Turns what the user typed into a URL if it plausibly is one, else nil (= search).
    public static func urlIfNavigable(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https", "about", "file", "browsa"].contains(scheme) {
            return url
        }
        // "localhost:3000", "github.com", "192.168.1.1/admin", "homeassistant:8123"
        let hostPart = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let looksLikeHost = hostPart.contains(".") || hostPart.hasPrefix("localhost") || isNameWithPort(hostPart)
        guard looksLikeHost, !hostPart.hasSuffix("."), !hostPart.hasPrefix(".") else { return nil }
        return URL(string: "https://" + text)
    }

    /// What opening the typed text does, or nil if it isn't an address (= search).
    public static func openAction(for raw: String) -> SuggestionAction? {
        guard let url = urlIfNavigable(raw), let scheme = url.scheme else { return nil }
        let typed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return typed.hasPrefix(scheme.lowercased() + ":") ? .open(url) : .openAddress(url)
    }

    /// A device's one-word name with a port. Only ports of four or five digits, which is what devices and
    /// dev servers use, so "postgres:16" and "john:3" are still searches.
    private static func isNameWithPort(_ text: String) -> Bool {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (4...5).contains(parts[1].count), parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(parts[1]), (1000...65535).contains(port) else { return false }
        return parts[0].contains(where: \.isLetter) && parts[0].allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
}

/// How well a typed query matches a candidate. Higher is better; 0 = no match.
public enum MatchQuality: Double, Comparable, Sendable {
    case none = 0
    case substring = 0.35
    case wordPrefix = 0.6
    case hostPrefix = 1.0

    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
}

public enum Matcher {
    /// Strips scheme and "www." so "git", "github", "https://github" all match "github.com".
    static func stripForMatching(_ s: String) -> String {
        var t = s.lowercased()
        for prefix in ["https://", "http://"] where t.hasPrefix(prefix) {
            t.removeFirst(prefix.count)
        }
        if t.hasPrefix("www.") { t.removeFirst(4) }
        return t
    }

    /// For things with no URL (commands): prefix of the title, any word, or any keyword.
    public static func titleQuality(query: String, title: String, keywords: [String] = []) -> MatchQuality {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return .none }
        let t = title.lowercased()
        if t.hasPrefix(q) { return .hostPrefix }
        let words = (t + " " + keywords.joined(separator: " ").lowercased())
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let tokens = q.split(separator: " ")
        if tokens.allSatisfy({ tok in words.contains(where: { $0.hasPrefix(tok) }) }) { return .wordPrefix }
        return .none
    }

    public static func quality(query: String, url: URL, title: String) -> MatchQuality {
        let q = stripForMatching(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return .none }
        let key = URLNormalizer.key(for: url)
        if key.hasPrefix(q) { return .hostPrefix }

        let lowerTitle = title.lowercased()
        let words = (lowerTitle + " " + key)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        // Multi-word queries: every query token must prefix some word.
        let tokens = q.split(separator: " ")
        if tokens.allSatisfy({ tok in words.contains(where: { $0.hasPrefix(tok) }) }) {
            return .wordPrefix
        }
        if key.contains(q) || lowerTitle.contains(q) { return .substring }
        return .none
    }
}

/// One page's words, ready to be searched on every keystroke. `Matcher.quality` lowercases, cuts and joins
/// strings for each page each time, which took 30 to 40 ms over 6,000 pages; looking through these bytes takes
/// about a millisecond.
public struct SearchText: Sendable {
    private let bytes: [UInt8]

    public init(url: URL, title: String) {
        // Accents in one form, so "café" typed either way is the same bytes.
        bytes = Array((title.lowercased() + " " + URLNormalizer.key(for: url)).precomposedStringWithCanonicalMapping.utf8)
    }

    public struct Query: Sendable {
        fileprivate let text: String
        fileprivate let tokens: [[UInt8]]

        /// Nil for a query that matches nothing.
        public init?(_ query: String) {
            let q = Matcher.stripForMatching(query.trimmingCharacters(in: .whitespaces))
            guard !q.isEmpty else { return nil }
            text = query
            tokens = q.precomposedStringWithCanonicalMapping.split(separator: " ").map { Array($0.utf8) }
        }
    }

    /// Whether `Matcher.quality` would give anything but `.none`. Every kind of match has each typed word
    /// somewhere in the text. For one word that settles it; for more, the few pages left are checked in full.
    public func matches(_ query: Query, url: URL, title: String) -> Bool {
        let hasAll = bytes.withUnsafeBytes { hay in
            query.tokens.allSatisfy { token in
                token.withUnsafeBytes { memmem(hay.baseAddress!, hay.count, $0.baseAddress!, $0.count) != nil }
            }
        }
        guard hasAll else { return false }
        return query.tokens.count == 1 || Matcher.quality(query: query.text, url: url, title: title) != .none
    }
}
