import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Observation
import BrowserCore

/// Space Routing: some sites always open in a given Space (Arc called it Air Traffic Control; Zen
/// has Space Routing). With it on, a new Linear tab opens in Work and a new YouTube tab in Personal,
/// wherever you were.
///
/// Off until you turn it on (Settings › Routing), or until you add a rule from ⌘K. Then your routing
/// sets apply (Browsa adds its Work and Personal ones the first time), plus your custom rules.
/// Only new tabs and links from other apps are routed. Following a link inside a tab never moves it,
/// private tabs and Favourites never move, and sign-in and checkout pages stay next to the tab that opened them.
/// A rule or set can also open its sites in a little window, or in the Space you're in. The rules themselves, and how an
/// address matches one, are in BrowserCore (`SpaceRoutes`).

/// A list of sites Browsa routes for you, to the Space whose name fits ("Work", "Personal").
struct StarterSet: Identifiable {
    let id: String
    let title: String
    /// Space names this set goes to, lowercased, best first.
    let spaceNames: [String]
    let patterns: [String]
    let onByDefault: Bool

    var symbol: String {
        switch id {
        case "work": "briefcase"
        case "watching": "play.rectangle"
        default: "bag"
        }
    }

    /// A few names, for the Settings row.
    var sample: String {
        let names = patterns.prefix(4).map { RoutePattern.host(of: $0).split(separator: ".").first.map(String.init) ?? $0 }
        return names.joined(separator: ", ") + (patterns.count > 4 ? " +\(patterns.count - 4)" : "")
    }

    static let all: [StarterSet] = [
        StarterSet(id: "work", title: String(localized: "Work tools"), spaceNames: ["work", "office", "job", "business", "studio"], patterns: [
            "slack.com", "teams.microsoft.com", "teams.live.com", "zoom.us", "linear.app", "atlassian.net", "notion.so", "figma.com",
            "miro.com", "loom.com", "asana.com", "github.com", "gitlab.com", "vercel.com", "dash.cloudflare.com",
            "app.hubspot.com", "force.com", "localhost", "127.0.0.1",
        ], onByDefault: true),
        StarterSet(id: "watching", title: String(localized: "Watching and social"), spaceNames: ["personal", "home", "life", "me", "fun"], patterns: [
            "youtube.com", "netflix.com", "open.spotify.com", "music.apple.com", "twitch.tv", "reddit.com", "instagram.com",
            "facebook.com", "tiktok.com", "x.com", "bsky.app", "letterboxd.com",
        ], onByDefault: true),
        StarterSet(id: "shopping", title: String(localized: "Shopping and travel"), spaceNames: ["personal", "home", "life", "me"], patterns: [
            "amazon.com", "amazon.com.au", "amazon.co.uk", "amazon.de", "amazon.ca", "ebay.com", "ebay.com.au", "ebay.co.uk",
            "etsy.com", "airbnb.com", "airbnb.com.au", "airbnb.co.uk", "booking.com", "skyscanner.net", "skyscanner.com.au",
        ], onByDefault: false),
    ]

    /// Sign-ins and checkouts open next to the tab that asked for them, or the flow breaks.
    static let neverRouted: [String] = [
        "accounts.google.com", "login.microsoftonline.com", "login.live.com", "appleid.apple.com", "idmsa.apple.com",
        "okta.com", "auth0.com", "onelogin.com", "github.com/login", "github.com/sessions", "slack.com/signin",
        "checkout.stripe.com", "paypal.com", "pay.google.com",
    ]
}

extension RouteSet {
    var template: StarterSet? { templateID.flatMap { id in StarterSet.all.first { $0.id == id } } }
    var differsFromTemplate: Bool { template.map { $0.patterns != sites } ?? false }
}

@MainActor @Observable
final class SpaceRouter {
    static let shared = SpaceRouter()

    /// The Settings switch. Off by default: nothing moves until you ask. The first time it goes on,
    /// Browsa's Work and Personal sets are added for Spaces with those names.
    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: "spaceRoutingEnabled")
            if isEnabled { seedIfNeeded() }
        }
    }

    /// Your routing sets, in order.
    private(set) var sets: [RouteSet] = [] { didSet { save(sets, "spaceRoutingSetList") } }

    /// Custom rules: one address, one Space. These beat the sets.
    private(set) var rules: [RouteRule] = [] { didSet { save(rules, "spaceRoutes") } }

    /// Sites whose first move has been explained with a toast.
    private var announced: Set<String> = [] { didSet { defaults.set(Array(announced), forKey: "spaceRoutingAnnounced") } }

    private let defaults: UserDefaults
    /// The Spaces the seeding matches names against. Set by the Library at launch.
    @ObservationIgnored var spacesProvider: (() -> [Space])?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: "spaceRoutingEnabled")
        sets = Self.load(defaults, "spaceRoutingSetList") ?? []
        rules = Self.load(defaults, "spaceRoutes") ?? []
        announced = Set(defaults.stringArray(forKey: "spaceRoutingAnnounced") ?? [])
    }

    private static func load<T: Decodable>(_ d: UserDefaults, _ key: String) -> T? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    func seedIfNeeded() {
        guard !defaults.bool(forKey: "spaceRoutingSeeded") else { return }
        defaults.set(true, forKey: "spaceRoutingSeeded")
        let spaces = spacesProvider?() ?? []
        for template in StarterSet.all where template.onByDefault && !sets.contains(where: { $0.templateID == template.id }) {
            if let space = Self.namedSpace(for: template, in: spaces) { addSet(from: template, space: space) }
        }
    }

    /// Browsa's starting sets, shown greyed on the Library page before routing is first turned on.
    static var previewSets: [RouteSet] {
        StarterSet.all.filter(\.onByDefault).map { RouteSet(name: $0.title, sites: $0.patterns, destination: nil, templateID: $0.id) }
    }

    static func namedSpace(for set: StarterSet, in spaces: [Space]) -> Space? {
        for name in set.spaceNames {
            if let s = spaces.first(where: { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == name }) { return s }
        }
        return nil
    }

    // MARK: Sets

    @discardableResult
    func addSet(from template: StarterSet, space: Space?) -> RouteSet {
        let set = RouteSet(name: template.title, sites: template.patterns, destination: space.map { .space($0.id) }, templateID: template.id)
        sets.append(set)
        return set
    }

    @discardableResult
    func addEmptySet(name: String = String(localized: "New Set"), space: Space?) -> RouteSet {
        var name = name
        var n = 2
        while sets.contains(where: { $0.name == name }) { name = String(localized: "New Set \(n)"); n += 1 }
        let set = RouteSet(name: name, sites: [], destination: space.map { .space($0.id) })
        sets.append(set)
        return set
    }

    func hasSet(from template: StarterSet) -> Bool { sets.contains { $0.templateID == template.id } }

    func update(_ id: UUID, _ change: (inout RouteSet) -> Void) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        change(&sets[i])
    }

    func removeSet(_ id: UUID) { sets.removeAll { $0.id == id } }

    func duplicateSet(_ id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        var copy = sets[i]
        copy.id = UUID()
        copy.name += " Copy"
        copy.templateID = nil
        sets.insert(copy, at: i + 1)
    }

    func restoreTemplate(_ id: UUID) {
        update(id) { set in if let t = set.template { set.sites = t.patterns } }
    }

    func addSite(_ pattern: String, to setID: UUID) {
        let p = Self.clean(pattern)
        guard !p.isEmpty else { return }
        update(setID) { if !$0.sites.contains(p) { $0.sites.append(p) } }
    }

    func removeSite(_ pattern: String, from setID: UUID) { update(setID) { $0.sites.removeAll { $0 == pattern } } }

    func renameSite(_ old: String, to new: String, in setID: UUID) {
        let p = Self.clean(new)
        guard !p.isEmpty, p != old else { return }
        update(setID) { set in
            set.sites.removeAll { $0 == p }
            if let i = set.sites.firstIndex(of: old) { set.sites[i] = p }
        }
    }

    func moveSite(_ pattern: String, from: UUID, to: UUID) {
        removeSite(pattern, from: from)
        addSite(pattern, to: to)
    }

    func moveSiteToNewSet(_ pattern: String, from: UUID) {
        let destination = sets.first { $0.id == from }?.destination
        removeSite(pattern, from: from)
        let set = addEmptySet(name: RoutePattern.host(of: pattern), space: nil)
        update(set.id) { $0.sites = [pattern]; $0.destination = destination }
    }

    // MARK: Files

    func export(_ id: UUID) -> Data? {
        guard let set = sets.first(where: { $0.id == id }) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(RouteSet.File(name: set.name, sites: set.sites))
    }

    /// A set from a file Export wrote (or anyone wrote in that shape). It starts without a Space.
    func importSet(_ data: Data) -> Bool {
        guard let file = try? JSONDecoder().decode(RouteSet.File.self, from: data) else { return false }
        let sites = file.sites.map(Self.clean).filter { !$0.isEmpty }
        guard !sites.isEmpty else { return false }
        sets.append(RouteSet(name: file.name.isEmpty ? String(localized: "Imported Set") : file.name, sites: sites, destination: nil))
        return true
    }

    // MARK: Custom rules

    /// Adding a rule turns routing on: that's what you asked for.
    func add(pattern: String, to destination: RouteDestination) {
        let p = Self.clean(pattern)
        guard !p.isEmpty else { return }
        rules.removeAll { $0.pattern == p }
        rules.append(RouteRule(pattern: p, destination: destination))
        isEnabled = true
    }

    /// Rules from another browser, after yours and never over one you have. They turn routing on unless you'd turned it
    /// off, and without Browsa's own sets: only what you'd set up there comes along. Returns how many were new.
    func addImported(_ new: [RouteRule]) -> Int {
        var known = Set(rules.map(\.pattern))
        let added = new.filter { !$0.pattern.isEmpty && known.insert($0.pattern).inserted }
        guard !added.isEmpty else { return 0 }
        rules += added
        if !defaults.bool(forKey: "spaceRoutingSeeded") {
            defaults.set(true, forKey: "spaceRoutingSeeded")
            isEnabled = true
        }
        return added.count
    }

    func remove(_ id: UUID) { rules.removeAll { $0.id == id } }

    /// Spaces that took new ids (Browsa Sync's first join, matching Spaces by name): sets and rules follow.
    func repoint(_ remap: [UUID: UUID]) {
        let newSets = sets.map { set in
            var set = set
            if let id = set.destination?.spaceID, let new = remap[id] { set.destination = .space(new) }
            return set
        }
        if newSets != sets { sets = newSets }
        let newRules = rules.map { rule in
            var rule = rule
            if let id = rule.destination.spaceID, let new = remap[id] { rule.destination = .space(new) }
            return rule
        }
        if newRules != rules { rules = newRules }
    }

    func setDestination(_ destination: RouteDestination, ofRule id: UUID) {
        if let i = rules.firstIndex(where: { $0.id == id }) { rules[i].destination = destination }
    }

    func renameRule(_ id: UUID, to new: String) {
        let p = Self.clean(new)
        guard !p.isEmpty, let i = rules.firstIndex(where: { $0.id == id }), rules[i].pattern != p else { return }
        rules.removeAll { $0.pattern == p && $0.id != id }
        if let j = rules.firstIndex(where: { $0.id == id }) { rules[j].pattern = p }
    }

    static func clean(_ pattern: String) -> String { RoutePattern.clean(pattern) }

    // MARK: Routing

    typealias Match = SpaceRoutes.Match

    /// Where `url` belongs, if routing is on and a rule or set says so.
    func match(for url: URL?, in spaces: [Space]) -> Match? {
        guard isEnabled, let url else { return nil }
        if StarterSet.neverRouted.contains(where: { RoutePattern.matches($0, url) }) { return nil }
        return SpaceRoutes.match(for: url, rules: rules, sets: sets, spaces: Set(spaces.map(\.id)))
    }

    /// True the first time a site moves, so the toast explains it once.
    func shouldAnnounce(_ pattern: String) -> Bool {
        guard !announced.contains(pattern) else { return false }
        announced.insert(pattern)
        return true
    }

    /// Stop routing what `match` matched: a custom rule goes, a set's site leaves the set.
    func stop(_ match: Match) {
        if let id = match.setID { removeSite(match.pattern, from: id) } else { rules.removeAll { $0.pattern == match.pattern } }
    }

    /// Spaces that were deleted: their rules go, their sets wait for a new Space.
    func prune(keeping spaces: [Space]) {
        let ids = Set(spaces.map(\.id))
        func isGone(_ destination: RouteDestination?) -> Bool { destination?.spaceID.map { !ids.contains($0) } ?? false }
        if rules.contains(where: { isGone($0.destination) }) { rules.removeAll { isGone($0.destination) } }
        for set in sets where isGone(set.destination) { update(set.id) { $0.destination = nil } }
    }

    /// ⌘K rows for the site in front: always there, so ⌘K is where people find routing.
    static func register(in workbench: Workbench, library: Library) {
        shared.spacesProvider = { [weak library] in library?.regularSpaces ?? [] }
        // Turned on before sets existed (or before this build): add Browsa's sets once.
        if shared.isEnabled { shared.seedIfNeeded() }
        workbench.register(Tool(
            id: "routing", title: String(localized: "Space Routing"), symbol: "arrow.triangle.branch",
            summary: String(localized: "Sites that always open in a given Space"),
            liveCommands: { [weak library] in
                guard let library, let browser = library.activeWindow, let tab = browser.currentTab, !tab.isPrivate, let url = tab.url,
                      url.scheme == "http" || url.scheme == "https",
                      let host = RoutePattern.pattern(for: url, depth: 0) else { return [] }
                let spaces = library.regularSpaces
                let current = shared.match(for: url, in: spaces)
                var out: [ToolCommand] = []
                let currentSpace = spaces.first { $0.id == current?.destination.spaceID }
                if let current {
                    out.append(ToolCommand(id: "stop", title: currentSpace.map { String(localized: "Stop Routing \(current.pattern) to \($0.name)") } ?? String(localized: "Stop Routing \(current.pattern)"),
                                           symbol: "arrow.triangle.branch", keywords: ["route", "space", "air traffic"]) { b in
                        shared.stop(current)
                        b.showToast(String(localized: "\(current.pattern) opens wherever you are"))
                    })
                }
                for space in spaces where space.id != currentSpace?.id {
                    out.append(ToolCommand(id: "route-\(space.id.uuidString)", title: String(localized: "Always Open \(host) in \(space.name)"),
                                           symbol: space.symbol, keywords: ["route", "space", "routing", "air traffic"]) { b in
                        let wasOn = shared.isEnabled
                        shared.add(pattern: host, to: .space(space.id))
                        b.showToast(wasOn ? String(localized: "New \(host) tabs open in \(space.name)")
                                          : String(localized: "Space Routing is on: new \(host) tabs open in \(space.name)"))
                    })
                }
                if let deeper = RoutePattern.pattern(for: url, depth: 1), deeper != host,
                   let space = spaces.first(where: { $0.id == browser.currentSpace.id }) {
                    out.append(ToolCommand(id: "route-path", title: String(localized: "Always Open \(deeper) in \(space.name)"),
                                           symbol: space.symbol, keywords: ["route", "space", "routing", "path"]) { b in
                        shared.add(pattern: deeper, to: .space(space.id))
                        b.showToast(String(localized: "New \(deeper) tabs open in \(space.name)"))
                    })
                }
                return out
            }))
    }
}
