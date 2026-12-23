import Foundation

/// Air Traffic Control: where a link from another app lands. Routes are read from the top and the first one that
/// fits wins; a link no route claims goes where "Everything else" says. Only links from other apps use these:
/// `Space Routing` is about the tabs you open yourself.
public struct LinkRoute: Codable, Identifiable, Equatable, Sendable {
    public enum Match: String, Codable, CaseIterable, Sendable {
        case contains
        case equals

        public var title: String {
            switch self {
            case .contains: String(localized: "Contains")
            case .equals: String(localized: "Is Equal To")
            }
        }
    }

    public var id: UUID
    public var match: Match
    /// What you typed: "meet.google.com", "github.com/acme".
    public var text: String
    public var destination: LinkDestination

    public init(id: UUID = UUID(), match: Match = .contains, text: String = "", destination: LinkDestination) {
        self.id = id
        self.match = match
        self.text = text
        self.destination = destination
    }

    /// An empty route claims nothing, so one you've just added doesn't catch every link.
    public func matches(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        let wanted = Self.bare(text)
        guard !wanted.isEmpty else { return false }
        let address = Self.bare(url.absoluteString)
        return switch match {
        case .contains: address.contains(wanted)
        case .equals: address == wanted
        }
    }

    /// An address as people write it: no "https://", no "www.", no slash at the end, and capitals don't matter.
    static func bare(_ address: String) -> String {
        var s = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://", "www."] where s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

public enum LinkDestination: Codable, Hashable, Sendable {
    /// The Space you're in when the link arrives.
    case currentSpace
    case space(UUID)
    case littleWindow
}

public enum LinkRoutes {
    /// The first route that claims `url`. A route to a Space that's gone claims nothing, so its links still land.
    public static func route(for url: URL, in routes: [LinkRoute], spaces: Set<UUID>) -> LinkRoute? {
        routes.first { route in
            if case .space(let id) = route.destination, !spaces.contains(id) { return false }
            return route.matches(url)
        }
    }

    /// Spaces that took new ids (Browsa Sync's first join): their routes follow.
    public static func repointed(_ routes: [LinkRoute], _ remap: [UUID: UUID]) -> [LinkRoute] {
        routes.map { route in
            guard case .space(let id) = route.destination, let new = remap[id] else { return route }
            var route = route
            route.destination = .space(new)
            return route
        }
    }

    /// `new` added after `routes`, without the ones already there and without empty ones.
    public static func adding(_ new: [LinkRoute], to routes: [LinkRoute]) -> [LinkRoute] {
        var out = routes
        for route in new where !LinkRoute.bare(route.text).isEmpty {
            let isThere = out.contains { $0.match == route.match && LinkRoute.bare($0.text) == LinkRoute.bare(route.text) }
            if !isThere { out.append(route) }
        }
        return out
    }
}

/// Arc's Air Traffic Control, from `StorableLinkRouting.json` beside its sidebar file:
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

    public var match: LinkRoute.Match
    public var text: String
    public var destination: Destination

    public static func read(_ data: Data) -> [ArcRoute] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (root["rules"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }.flatMap { rule -> [ArcRoute] in
            guard let destination = destination(rule["destination"]) else { return [] }
            // A rule with several addresses fits when any of them does, so each becomes a route of its own.
            return (rule["sourceComponents"] as? [Any] ?? []).compactMap { part in
                guard let type = (part as? [String: Any])?["componentType"] as? [String: Any],
                      let url = type["urlMatch"] as? [String: Any],
                      let kind = (url["_0"] as? [String: Any])?.keys.first,
                      let text = url["_1"] as? String, !LinkRoute.bare(text).isEmpty else { return nil }
                switch kind {
                case "contains": return ArcRoute(match: .contains, text: text, destination: destination)
                case "matches": return ArcRoute(match: .equals, text: text, destination: destination)
                default: return nil
                }
            }
        }
    }

    private static func destination(_ value: Any?) -> Destination? {
        guard let outer = value as? [String: Any] else { return nil }
        if outer["littleArc"] != nil { return .littleWindow }
        guard let inner = (outer["space"] as? [String: Any])?["_0"] as? [String: Any] else { return nil }
        if inner["mostRecent"] != nil { return .currentSpace }
        return ((inner["space"] as? [String: Any])?["_0"] as? String).map { .space($0) }
    }
}
