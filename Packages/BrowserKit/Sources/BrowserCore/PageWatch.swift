import Foundation

/// Notify Me: one page Browsa looks at now and then, and what you asked to hear about.
public struct PageWatch: Codable, Identifiable, Equatable, Sendable {
    public enum Condition: Codable, Equatable, Sendable {
        /// The text is different from last time.
        case changes
        /// Some words appear.
        case appears(String)
        /// Some words go away ("Sold out").
        case disappears(String)
        /// The first number in the watched part drops to this or lower.
        case atMost(Double)
        /// The first number in the watched part rises to this or higher.
        case atLeast(Double)
        /// Your own question, answered yes or no by Apple Intelligence on this Mac.
        case asked(String)
    }

    public var id = UUID()
    public var url: URL
    public var title: String
    /// Whose sign-ins to look with.
    public var spaceID: UUID
    /// The part of the page picked, as a CSS selector. Nil is the whole page.
    public var selector: String?
    /// What that part was called when picked.
    public var partName: String?
    public var condition: Condition
    public var everyMinutes: Int
    public var isOn = true
    public var lastChecked: Date?
    public var lastNotified: Date?
    /// What the page said last time.
    public var lastText: String?
    /// Whether the condition held last time, so it tells you once, not at every look.
    public var held: Bool?
    /// Looks in a row that didn't work, and why the last one didn't.
    public var failures = 0
    public var problem: String?

    public init(url: URL, title: String, spaceID: UUID, selector: String? = nil, partName: String? = nil,
                condition: Condition, everyMinutes: Int) {
        self.url = url
        self.title = title
        self.spaceID = spaceID
        self.selector = selector
        self.partName = partName
        self.condition = condition
        self.everyMinutes = everyMinutes
    }

    /// Failing pages are looked at less and less, down to once a day.
    public func isDue(at now: Date) -> Bool {
        guard isOn else { return false }
        guard let lastChecked else { return true }
        let wait = min(Double(everyMinutes) * pow(2, Double(min(failures, 10))), max(1440, Double(everyMinutes)))
        return now.timeIntervalSince(lastChecked) >= wait * 60 - 5
    }

    /// Takes in what the page says now. Returns what to tell the person, or nil for nothing.
    /// The first look only learns how things are. `answer` is the yes or no to `.asked`; nil means it couldn't be
    /// answered this time, which changes nothing.
    public mutating func look(_ page: String, answer: Bool? = nil, at now: Date) -> String? {
        let text = Self.tidy(page)
        let isFirst = lastText == nil
        let before = lastText ?? ""
        lastChecked = now
        failures = 0
        problem = nil
        lastText = text

        if case .changes = condition {
            guard !isFirst, text != before else { return nil }
            lastNotified = now
            return Self.difference(from: before, to: text)
        }
        let holds: Bool
        let news: String
        switch condition {
        case .changes: return nil
        case .appears(let words):
            holds = Self.contains(text, words)
            news = String(localized: "“\(words)” is on the page now.")
        case .disappears(let words):
            holds = !Self.contains(text, words)
            news = String(localized: "“\(words)” is no longer on the page.")
        case .atMost(let limit):
            guard let n = Self.firstNumber(in: text) else { problem = String(localized: "No number there"); return nil }
            holds = n <= limit
            news = String(localized: "It’s now \(Self.show(n)).")
        case .atLeast(let limit):
            guard let n = Self.firstNumber(in: text) else { problem = String(localized: "No number there"); return nil }
            holds = n >= limit
            news = String(localized: "It’s now \(Self.show(n)).")
        case .asked(let question):
            guard let answer else { return nil }
            holds = answer
            news = question
        }
        defer { held = holds }
        guard holds, held == false else { return nil }
        lastNotified = now
        return news
    }

    public mutating func failed(_ why: String, at now: Date) {
        lastChecked = now
        failures += 1
        problem = why
    }

    // MARK: Reading text

    /// One space between words, at most 20,000 characters: enough to compare, small enough to keep.
    public static func tidy(_ s: String) -> String {
        String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(20_000))
    }

    static func contains(_ text: String, _ words: String) -> Bool {
        let w = tidy(words)
        return !w.isEmpty && text.range(of: w, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// "€ 1.299,00", "$1,299.00", "1 299 kr" and "49" as numbers. The last dot or comma is the decimal mark when
    /// one or two digits follow it; otherwise it separates thousands.
    public static func firstNumber(in text: String) -> Double? {
        guard let r = text.range(of: #"\d(?:[\d.,]|[\u{00A0}\u{202F} '’](?=\d{3}(?!\d)))*"#, options: .regularExpression) else { return nil }
        var s = String(text[r]).filter { $0.isNumber || $0 == "." || $0 == "," }
        while let last = s.last, !last.isNumber { s.removeLast() }
        guard let mark = s.lastIndex(where: { $0 == "." || $0 == "," }) else { return Double(s) }
        let after = s.distance(from: mark, to: s.endIndex) - 1
        let whole = s[..<mark].filter(\.isNumber), rest = s[s.index(after: mark)...]
        return after <= 2 ? Double(whole + "." + rest) : Double(whole + rest)
    }

    static func show(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...2))) }

    /// The new words, from the first that differs, or what went if nothing was added.
    static func difference(from old: String, to new: String) -> String {
        let a = old.split(separator: " "), b = new.split(separator: " ")
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        let added = b[start..<endB].joined(separator: " ")
        if !added.isEmpty { return String(localized: "Now: ") + clip(added) }
        return String(localized: "Gone: ") + clip(a[start..<endA].joined(separator: " "))
    }

    private static func clip(_ s: String) -> String { s.count > 140 ? String(s.prefix(139)) + "…" : s }
}
