import Foundation

/// Where Space Routing opens a site.
public enum RouteDestination: Hashable, Sendable {
    case space(UUID)
    /// The Space you're in. For a link from another app, that's instead of the Space such links usually go to.
    case currentSpace
    /// A small window with one page. Only for links from other apps: a tab you open yourself stays where you are.
    case littleWindow

    public var spaceID: UUID? { if case .space(let id) = self { id } else { nil } }
}

/// How rules and sets keep a destination that isn't a Space. It sits beside their Space id, so what earlier versions
/// saved still reads, and they can read what this one saves.
public enum RouteElsewhere: String, Codable, Sendable {
    case currentSpace, littleWindow

    init?(_ destination: RouteDestination?) {
        switch destination {
        case .currentSpace: self = .currentSpace
        case .littleWindow: self = .littleWindow
        case .space, nil: return nil
        }
    }

    var destination: RouteDestination { self == .currentSpace ? .currentSpace : .littleWindow }
}

/// An address a rule or a set is about: "github.com" (and its subdomains), optionally with a path, "github.com/acme".
///
/// It's checked against the link's own site and path, never the rest of the address. A Space can have its own
/// sign-ins, so "example.com/?next=meet.google.com" mustn't open where meet.google.com does.
public enum RoutePattern {
    public static func host(of pattern: String) -> String { String(pattern.split(separator: "/", maxSplits: 1).first ?? "") }

    public static func pathPrefix(of pattern: String) -> String? {
        let parts = pattern.split(separator: "/", maxSplits: 1)
        return parts.count == 2 ? "/" + parts[1] : nil
    }

    /// More specific addresses (with a path, longer host) win.
    public static func specificity(of pattern: String) -> Int { pattern.count + (pathPrefix(of: pattern) == nil ? 0 : 1000) }

    public static func matches(_ pattern: String, _ url: URL) -> Bool {
        guard let h = url.host()?.lowercased() else { return false }
        let bare = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        let host = host(of: pattern)
        guard !host.isEmpty, bare == host || bare.hasSuffix("." + host) else { return false }
        guard let prefix = pathPrefix(of: pattern) else { return true }
        let path = url.path().lowercased()
        return path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
    }

    /// "github.com/acme/web" from a page's address, for a rule that covers just that path.
    public static func pattern(for url: URL, depth: Int) -> String? {
        guard let h = url.host()?.lowercased() else { return nil }
        let host = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        let segments = url.pathComponents.dropFirst().prefix(depth).map { $0.lowercased() }
        return ([host] + segments).joined(separator: "/")
    }

    /// An address as people type it: no "https://", no "www.", no slash at either end, and capitals don't matter.
    public static func clean(_ typed: String) -> String {
        var p = typed.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www."] where p.hasPrefix(prefix) { p.removeFirst(prefix.count) }
        return p.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }
}

/// One address and where it opens. These beat the sets.
public struct RouteRule: Codable, Identifiable, Equatable, Sendable {
    /// In `spaceID` when the rule opens somewhere other than a Space.
    private static let noSpace = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    public var id: UUID
    public var pattern: String
    private var spaceID: UUID
    private var elsewhere: RouteElsewhere?

    public init(id: UUID = UUID(), pattern: String, destination: RouteDestination) {
        self.id = id
        self.pattern = pattern
        spaceID = destination.spaceID ?? Self.noSpace
        elsewhere = RouteElsewhere(destination)
    }

    public var destination: RouteDestination {
        get { elsewhere?.destination ?? .space(spaceID) }
        set { spaceID = newValue.spaceID ?? Self.noSpace; elsewhere = RouteElsewhere(newValue) }
    }
}

/// A routing set: a list of sites and where they open. Made from one of Browsa's sets, empty, or imported from a file
/// someone shared.
public struct RouteSet: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var sites: [String]
    private var spaceID: UUID?
    private var elsewhere: RouteElsewhere?
    /// The Browsa set it was made from, for "Restore Browsa's Version".
    public var templateID: String?

    public init(id: UUID = UUID(), name: String, sites: [String], destination: RouteDestination?, templateID: String? = nil) {
        self.id = id
        self.name = name
        self.sites = sites
        self.templateID = templateID
        spaceID = destination?.spaceID
        elsewhere = RouteElsewhere(destination)
    }

    /// nil until it's given one; a set without one routes nothing.
    public var destination: RouteDestination? {
        get { elsewhere?.destination ?? spaceID.map { .space($0) } }
        set { spaceID = newValue?.spaceID; elsewhere = RouteElsewhere(newValue) }
    }

    /// What Export writes and Import reads.
    public struct File: Codable {
        public var browsaRoutingSet = 1
        public var name: String
        public var sites: [String]

        public init(name: String, sites: [String]) {
            self.name = name
            self.sites = sites
        }
    }
}

public enum SpaceRoutes {
    public struct Match: Equatable, Sendable {
        public let destination: RouteDestination
        /// The address that matched, e.g. "linear.app".
        public let pattern: String
        /// The set it came from; nil for a custom rule.
        public var setID: UUID?
    }

    /// What claims `url`: the most specific rule, else the most specific site in a set. One to a Space that's gone
    /// claims nothing, so its links still land.
    public static func match(for url: URL, rules: [RouteRule], sets: [RouteSet], spaces: Set<UUID>) -> Match? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        func isThere(_ destination: RouteDestination) -> Bool { destination.spaceID.map(spaces.contains) ?? true }
        let rule = rules.filter { isThere($0.destination) && RoutePattern.matches($0.pattern, url) }
            .max { RoutePattern.specificity(of: $0.pattern) < RoutePattern.specificity(of: $1.pattern) }
        if let rule { return Match(destination: rule.destination, pattern: rule.pattern) }
        var best: Match?
        for set in sets {
            guard let destination = set.destination, isThere(destination) else { continue }
            for site in set.sites where RoutePattern.matches(site, url) {
                if best.map({ RoutePattern.specificity(of: site) > RoutePattern.specificity(of: $0.pattern) }) ?? true {
                    best = Match(destination: destination, pattern: site, setID: set.id)
                }
            }
        }
        return best
    }
}

/// Arc's routes ("Air Traffic Control"), from `StorableLinkRouting.json` beside its sidebar file:
///
///     {"rules": [{"destination": {"space": {"_0": {"space": {"_0": "<Arc's space id>"}}}},
///                 "sourceComponents": [{"componentType": {"urlMatch": {"_0": {"contains": {}}, "_1": "meet.google.com"}}}]}]}
///
/// The outer destination is `space` or `littleArc`, the inner one `space` or `mostRecent`. The layout isn't documented,
/// so anything that doesn't look like this is left out rather than guessed at.
public struct ArcRoute: Equatable, Sendable {
    public enum Destination: Equatable, Sendable {
        case currentSpace
        /// By Arc's own id for the space.
        case space(String)
        case littleWindow
    }

    public var pattern: String
    public var destination: Destination

    public init(pattern: String, destination: Destination) {
        self.pattern = pattern
        self.destination = destination
    }

    public static func read(_ data: Data) -> [ArcRoute] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (root["rules"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.flatMap { rule -> [ArcRoute] in
            guard let destination = destination(rule["destination"]) else { return [] }
            // A rule with several addresses fits when any of them does, so each becomes a rule of its own.
            return (rule["sourceComponents"] as? [Any] ?? []).compactMap { part in
                guard let type = (part as? [String: Any])?["componentType"] as? [String: Any],
                      let url = type["urlMatch"] as? [String: Any],
                      let kind = (url["_0"] as? [String: Any])?.keys.first, ["contains", "matches"].contains(kind),
                      let text = url["_1"] as? String, let pattern = pattern(text) else { return nil }
                return ArcRoute(pattern: pattern, destination: destination)
            }
        }
    }

    /// Arc looks for the text anywhere in an address. Browsa goes by site, so only text that names one comes along:
    /// "meet.google.com" and "github.com/acme" do, "figma" and "/invoices" don't.
    static func pattern(_ text: String) -> String? {
        let address = RoutePattern.clean(String(text.prefix { $0 != "?" && $0 != "#" }))
        let host = RoutePattern.host(of: address).prefix { $0 != ":" }.trimmingCharacters(in: CharacterSet(charactersIn: ".*"))
        let isName = host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        // Text that starts with a slash is a path, whatever it looks like once that's off.
        guard !text.trimmingCharacters(in: .whitespaces).hasPrefix("/"), isName, host == "localhost" || host.contains(".") else { return nil }
        return host + (RoutePattern.pathPrefix(of: address) ?? "")
    }

    private static func destination(_ value: Any?) -> Destination? {
        guard let outer = value as? [String: Any] else { return nil }
        if outer["littleArc"] != nil { return .littleWindow }
        guard let inner = (outer["space"] as? [String: Any])?["_0"] as? [String: Any] else { return nil }
        if inner["mostRecent"] != nil { return .currentSpace }
        return ((inner["space"] as? [String: Any])?["_0"] as? String).map { .space($0) }
    }
}
