import Foundation

public enum SearchEngine: Hashable, Sendable, Codable {
    case google
    case duckDuckGo
    case ecosia
    case bing
    /// Brave uses its official Suggest API when a key is stored, and its anonymous web endpoint otherwise.
    case brave(apiKey: String)
    case kagi
    case startpage
    case qwant
    case swisscows

    /// Picker order. The empty Brave key is only a placeholder; identifier-based selection preserves a stored key.
    public static let allCases: [SearchEngine] = [
        .google, .duckDuckGo, .ecosia, .bing, .brave(apiKey: ""), .kagi, .startpage, .qwant, .swisscows,
    ]

    /// Stable value used by the picker and sync, independent of a Brave credential.
    public var identifier: String {
        switch self {
        case .google: "google"
        case .duckDuckGo: "duckDuckGo"
        case .ecosia: "ecosia"
        case .bing: "bing"
        case .brave: "brave"
        case .kagi: "kagi"
        case .startpage: "startpage"
        case .qwant: "qwant"
        case .swisscows: "swisscows"
        }
    }

    /// Resolves a picker/sync identifier, retaining this device's Brave key when appropriate.
    public static func named(_ identifier: String, preserving current: SearchEngine? = nil) -> SearchEngine? {
        switch identifier {
        case "google": return .google
        case "duckDuckGo": return .duckDuckGo
        case "ecosia": return .ecosia
        case "bing": return .bing
        case "brave":
            if let current, case .brave(let key) = current { return .brave(apiKey: key) }
            return .brave(apiKey: "")
        case "kagi": return .kagi
        case "startpage": return .startpage
        case "qwant": return .qwant
        case "swisscows": return .swisscows
        default: return nil
        }
    }

    public var name: String {
        switch self {
        case .google: "Google"
        case .duckDuckGo: "DuckDuckGo"
        case .ecosia: "Ecosia"
        case .bing: "Bing"
        case .brave: "Brave"
        case .kagi: "Kagi"
        case .startpage: "Startpage"
        case .qwant: "Qwant"
        case .swisscows: "Swisscows"
        }
    }

    public func searchURL(for query: String) -> URL {
        var c: URLComponents
        switch self {
        case .google: c = URLComponents(string: "https://www.google.com/search")!
        case .duckDuckGo: c = URLComponents(string: "https://duckduckgo.com/")!
        case .ecosia: c = URLComponents(string: "https://www.ecosia.org/search")!
        case .bing: c = URLComponents(string: "https://www.bing.com/search")!
        case .brave: c = URLComponents(string: "https://search.brave.com/search")!
        case .kagi: c = URLComponents(string: "https://kagi.com/search")!
        case .startpage: c = URLComponents(string: "https://www.startpage.com/do/dsearch")!
        case .qwant: c = URLComponents(string: "https://www.qwant.com/")!
        case .swisscows: c = URLComponents(string: "https://swisscows.com/web")!
        }
        let queryParameter: String
        switch self {
        case .startpage, .swisscows: queryParameter = "query"
        default: queryParameter = "q"
        }
        var items = [URLQueryItem(name: queryParameter, value: query)]
        if case .qwant = self { items.append(URLQueryItem(name: "t", value: "web")) }
        c.queryItems = items
        return c.url!
    }

    func suggestRequest(for query: String) -> URLRequest {
        var c: URLComponents
        switch self {
        case .google:
            // Unofficial endpoint used by most third-party browsers. The "chrome" client adds
            // suggestion types (QUERY / NAVIGATION) and relevance scores to ["q", [s...]].
            c = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
            c.queryItems = [.init(name: "client", value: "chrome"), .init(name: "q", value: query)]
        case .duckDuckGo:
            // Unofficial. With type=list returns ["q", ["s1", ...]].
            c = URLComponents(string: "https://duckduckgo.com/ac/")!
            c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "list")]
        case .ecosia:
            c = URLComponents(string: "https://ac.ecosia.org/autocomplete")!
            c.queryItems = [.init(name: "q", value: query), .init(name: "type", value: "list")]
        case .bing:
            c = URLComponents(string: "https://www.bing.com/osjson.aspx")!
            c.queryItems = [.init(name: "query", value: query), .init(name: "form", value: "QBLH")]
        case .brave(let key):
            if key.isEmpty {
                c = URLComponents(string: "https://search.brave.com/api/suggest")!
                c.queryItems = [.init(name: "q", value: query)]
            } else {
                c = URLComponents(string: "https://api.search.brave.com/res/v1/suggest/search")!
                c.queryItems = [.init(name: "q", value: query), .init(name: "count", value: "8")]
            }
        case .kagi:
            c = URLComponents(string: "https://kagi.com/api/autosuggest")!
            c.queryItems = [.init(name: "q", value: query)]
        case .startpage:
            c = URLComponents(string: "https://www.startpage.com/osuggestions")!
            c.queryItems = [.init(name: "q", value: query)]
        case .qwant:
            c = URLComponents(string: "https://api.qwant.com/api/suggest")!
            c.queryItems = [.init(name: "q", value: query)]
        case .swisscows:
            c = URLComponents(string: "https://api.swisscows.com/suggest")!
            let language = Locale.current.language.languageCode?.identifier ?? "en"
            let region = Locale.current.language.region?.identifier
            let locale = region.map { "\(language)-\($0)" } ?? language
            c.queryItems = [
                .init(name: "query", value: query), .init(name: "locale", value: locale),
                .init(name: "itemsCount", value: "8"),
            ]
        }
        var req = URLRequest(url: c.url!, timeoutInterval: 2)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        switch self {
        case .bing, .startpage, .qwant, .swisscows:
            // These endpoints reject requests or return empty responses for non-browser user agents.
            req.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        default:
            break
        }
        if case .brave(let key) = self, !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
        }
        return req
    }

    /// Parses a suggest response body into plain query strings.
    public func parseSuggestions(_ data: Data) -> [String] {
        parseHits(data).filter { $0.url == nil }.map(\.text)
    }

    /// Parses a suggest response into queries and, where the engine offers them, site links.
    public func parseHits(_ data: Data) -> [RemoteHit] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        switch self {
        case .google:
            guard let arr = json as? [Any], arr.count >= 2, let list = arr[1] as? [Any] else { return [] }
            let texts = list.compactMap { $0 as? String }
            let meta = arr.count >= 5 ? arr[4] as? [String: Any] : nil
            let types = meta?["google:suggesttype"] as? [String] ?? []
            let rel = (meta?["google:suggestrelevance"] as? [Any] ?? []).map { ($0 as? NSNumber)?.doubleValue }
            return texts.enumerated().compactMap { i, text in
                let type = i < types.count ? types[i] : "QUERY"
                let relevance = i < rel.count ? rel[i] : nil
                if type == "NAVIGATION" {
                    guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
                    return RemoteHit(text: URLNormalizer.displayHost(url), url: url, relevance: relevance)
                }
                // Skip calculator/entity/personal rows we can't render faithfully.
                guard type == "QUERY" || type.isEmpty else { return nil }
                return RemoteHit(text: text, url: nil, relevance: relevance)
            }
        default:
            return legacyParse(json).map { RemoteHit(text: $0, url: nil, relevance: nil) }
        }
    }

    private func legacyParse(_ json: Any) -> [String] {
        switch self {
        case .google, .duckDuckGo, .ecosia, .bing, .kagi:
            return Self.openSearchStrings(json) ?? []
        case .startpage:
            if let values = Self.openSearchStrings(json) { return values }
            guard let object = json as? [String: Any], let suggestions = object["suggestions"] as? [Any] else { return [] }
            return suggestions.compactMap { value in
                if let string = value as? String { return string }
                return (value as? [String: Any])?["query"] as? String
            }
        case .brave:
            if let values = Self.openSearchStrings(json) { return values }
            guard let object = json as? [String: Any],
                  let results = object["results"] as? [[String: Any]] else { return [] }
            return results.compactMap { $0["query"] as? String }
        case .qwant:
            guard let object = json as? [String: Any], let data = object["data"] as? [String: Any],
                  let items = data["items"] as? [Any] else { return [] }
            return items.compactMap { ($0 as? [String: Any])?["value"] as? String }
        case .swisscows:
            if let values = json as? [String] { return values }
            return Self.openSearchStrings(json) ?? []
        }
    }

    /// OpenSearch responses are ["query", ["first suggestion", ...]].
    private static func openSearchStrings(_ json: Any) -> [String]? {
        guard let array = json as? [Any], array.count >= 2, let values = array[1] as? [Any] else { return nil }
        return values.compactMap { $0 as? String }
    }

    private static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
}

public struct RemoteHit: Hashable, Sendable {
    public let text: String
    public let url: URL?
    /// Engine-provided relevance (Google: roughly 0...1500), if any.
    public let relevance: Double?
}
