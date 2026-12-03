import Foundation

/// Building a note's anchor from what the page reported, and describing it to agents.
///
/// Two scripts report on a picked element. The picker runs in Browsa's own script world and collects
/// selectors and plain facts. The framework probe runs in the page's world, because that is the only
/// place React, Vue, Svelte and Angular leave their component data. A page controls its own world and
/// its own attributes, so everything from either script is checked here before it is kept: only strings
/// and numbers, every string capped, lists capped, unknown frameworks dropped.
extension MarginNote.Anchor {
    public enum Limit {
        public static let quote = 500
        public static let label = 80
        public static let text = 80
        public static let hook = 120
        public static let name = 80
        public static let file = 300
        public static let selector = 300
        public static let selectors = 6
        public static let chain = 6
        /// No real file has more lines or columns than this.
        public static let position = 10_000_000
        /// No real page is this many points wide or tall.
        public static let coordinate = 10_000_000.0
    }

    public static let frameworks: Set<String> = ["react", "vue", "svelte", "angular"]

    /// The anchor for a pick.
    ///
    /// - Parameters:
    ///   - picked: What the picker returned: `{quote}` for a text selection, else `{selector, selectors,
    ///     label, x, y, width, height, hooks, source, sourceComponent}`.
    ///   - probe: What the framework probe returned, if it ran: `{framework, name, chain, file, line, column}`.
    public init(picked: JSONValue?, probe: JSONValue? = nil) {
        self.init()
        guard let picked, picked.object != nil else { return }
        if let q = Self.text(picked["quote"], max: Limit.quote) {
            quote = q
            return
        }
        let list = Self.selectors(picked["selectors"])
        selector = list.first ?? Self.selectors(.array([picked["selector"] ?? .null])).first
        if !list.isEmpty { selectors = list }
        label = Self.text(picked["label"], max: Limit.label)
        x = Self.coordinate(picked["x"])
        y = Self.coordinate(picked["y"])
        width = Self.coordinate(picked["width"])
        height = Self.coordinate(picked["height"])

        let h = picked["hooks"]
        let found = Hooks(
            testID: Self.text(h?["testID"], max: Limit.hook), id: Self.text(h?["id"], max: Limit.hook),
            role: Self.text(h?["role"], max: Limit.hook), ariaLabel: Self.text(h?["ariaLabel"], max: Limit.hook),
            name: Self.text(h?["name"], max: Limit.hook), text: Self.text(h?["text"], max: Limit.text),
            tag: Self.text(h?["tag"], max: 40)?.lowercased(), classes: Self.text(h?["classes"], max: Limit.hook))
        if !found.isEmpty { hooks = found }

        // The framework's own answer first. Attributes a build plugin left on the element fill in what
        // it didn't give (React 19 no longer says which file an element came from, for one).
        var c = Component(probe: probe) ?? Component()
        if c.source == nil { c.source = Source(picked["source"]) }
        if c.name == nil { c.name = Self.text(picked["sourceComponent"], max: Limit.name) }
        if c.name != nil || c.source != nil { component = c }
    }

    /// The marker the picker left on the picked element so the framework probe can find it, if it looks
    /// like one the picker made. It is put into a script, so anything but short lowercase letters and
    /// digits is refused.
    public static func pickToken(_ picked: JSONValue?) -> String? {
        guard let token = picked?["token"]?.string, (6...32).contains(token.utf8.count),
              token.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) }) else { return nil }
        return token
    }

    /// How the target reads in the Notes panel: "Sign in button · LoginForm".
    public var targetLabel: String? {
        let parts = [label, component?.name].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Checking values

    /// A string, on one line, with nothing unprintable, trimmed and cut to `max`. Nil for anything else.
    static func text(_ value: JSONValue?, max: Int) -> String? {
        guard let raw = value?.string else { return nil }
        // Look at no more than a few times the limit, so a huge string costs nothing.
        let scalars = raw.unicodeScalars.prefix(max * 4).map { s -> Character in
            s.properties.generalCategory == .control || s.properties.isWhitespace ? " " : Character(s)
        }
        let words = String(scalars).split(separator: " ", omittingEmptySubsequences: true)
        let clean = String(words.joined(separator: " ").prefix(max)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : clean
    }

    /// Selectors as given, without the empty and the over-long ones (a selector cut short would be a
    /// different selector, or not one at all), at most `Limit.selectors`.
    public static func selectors(_ value: JSONValue?) -> [String] {
        var out: [String] = []
        for item in value?.array ?? [] {
            guard let s = item.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
                  s.utf8.count <= Limit.selector, !out.contains(s) else { continue }
            out.append(s)
            if out.count == Limit.selectors { break }
        }
        return out
    }

    static func coordinate(_ value: JSONValue?) -> Double? {
        guard let n = value?.double, n.isFinite, abs(n) <= Limit.coordinate else { return nil }
        return n
    }

    /// A line or column number: a whole number from 1 up.
    static func position(_ value: JSONValue?) -> Int? {
        guard let n = value?.double, n.isFinite, n >= 1, n <= Double(Limit.position) else { return nil }
        return Int(n)
    }
}

extension MarginNote.Anchor.Source {
    /// From `{file, line, column}`. Nil without a file; a column is kept only with a line.
    init?(_ value: JSONValue?) {
        guard let file = MarginNote.Anchor.text(value?["file"], max: MarginNote.Anchor.Limit.file) else { return nil }
        let line = MarginNote.Anchor.position(value?["line"])
        self.init(file: file, line: line, column: line == nil ? nil : MarginNote.Anchor.position(value?["column"]))
    }
}

extension MarginNote.Anchor.Component {
    /// From the framework probe's `{framework, name, chain, file, line, column}`. Nil when the framework
    /// isn't one Browsa knows, or when there is neither a name nor a file.
    public init?(probe: JSONValue?) {
        typealias Anchor = MarginNote.Anchor
        guard let probe, let framework = probe["framework"]?.string, Anchor.frameworks.contains(framework) else { return nil }
        var chain: [String] = []
        for item in probe["chain"]?.array ?? [] {
            guard let name = Anchor.text(item, max: Anchor.Limit.name), !chain.contains(name) else { continue }
            chain.append(name)
            if chain.count == Anchor.Limit.chain { break }
        }
        let name = Anchor.text(probe["name"], max: Anchor.Limit.name) ?? chain.first
        let source = Anchor.Source(probe)
        guard name != nil || source != nil else { return nil }
        self.init(framework: framework, name: name, chain: chain.isEmpty ? nil : chain, source: source)
    }
}

extension MarginNote {
    /// The note as agents get it from `notes_list`.
    ///
    /// Everything known about where the note points is included, strongest first for finding the code:
    /// `component.source` (a file and line), then names and text to search for (`component.name`,
    /// `hooks`), then `selectors` for finding the element on the live page. `selector` and `quote` are as
    /// they always were, for agents written before the rest existed.
    public var agentJSON: JSONValue {
        var o: [String: JSONValue] = [
            "id": .string(id.uuidString),
            "url": .string(url),
            "page": .string(pageTitle),
            "body": .string(body),
            "author": .string(author.name),
            "status": .string(status.rawValue),
            "created": .string(ISO8601DateFormatter().string(from: createdAt)),
        ]
        if let q = anchor.quote { o["quote"] = .string(q) }
        if let s = anchor.selector { o["selector"] = .string(s) }
        if let l = anchor.label { o["label"] = .string(l) }
        if let list = anchor.selectors, !list.isEmpty { o["selectors"] = .array(list.map(JSONValue.string)) }
        if let c = anchor.component {
            var json: [String: JSONValue] = [:]
            if let v = c.framework { json["framework"] = .string(v) }
            if let v = c.name { json["name"] = .string(v) }
            if let v = c.chain, !v.isEmpty { json["chain"] = .array(v.map(JSONValue.string)) }
            if let v = c.source?.description { json["source"] = .string(v) }
            if !json.isEmpty { o["component"] = .object(json) }
        }
        if let h = anchor.hooks {
            let pairs: [(String, String?)] = [
                ("testID", h.testID), ("id", h.id), ("role", h.role), ("ariaLabel", h.ariaLabel),
                ("name", h.name), ("text", h.text), ("tag", h.tag), ("classes", h.classes),
            ]
            var json: [String: JSONValue] = [:]
            for (key, value) in pairs { if let value { json[key] = .string(value) } }
            if !json.isEmpty { o["hooks"] = .object(json) }
        }
        if !replies.isEmpty {
            o["replies"] = .array(replies.map { ["author": .string($0.author.name), "body": .string($0.body)] })
        }
        return .object(o)
    }
}
