import Foundation
import Observation

/// Margin: notes and comments pinned to web pages, which people and coding agents both read and act on.
///
/// You leave a note on a page (optionally on a quote or an element: "make this button bigger").
/// An agent connected over MCP lists the open ones, makes the change, replies and resolves them.
/// It's a to-do list that lives where the work is seen.
public struct MarginNote: Codable, Identifiable, Hashable, Sendable {
    public enum Author: Codable, Hashable, Sendable {
        case you
        /// A connected agent, by the name it gave when it connected ("Claude Code").
        case agent(String)

        public var name: String {
            switch self {
            case .you: String(localized: "You")
            case .agent(let name): name
            }
        }
    }

    public enum Status: String, Codable, Hashable, Sendable { case open, resolved }

    public struct Reply: Codable, Hashable, Sendable, Identifiable {
        public var id = UUID()
        public var author: Author
        public var body: String
        public var createdAt = Date()

        public init(author: Author, body: String) {
            self.author = author
            self.body = body
        }
    }

    /// Where on the page the note points. All optional: a note can be about the whole page.
    ///
    /// Saved in `margin.json`, which is read with `try?`: a file that fails to decode would be replaced by an
    /// empty list on the next save. So every field here, and in the types below, must stay optional, and a
    /// file written by an older build (with only `quote`, `selector`, `x`, `y`) must keep decoding.
    public struct Anchor: Codable, Hashable, Sendable {
        /// Plain facts about the element that tend to survive a redesign, and that an agent can search the
        /// code for: its test id, its accessible name, its text.
        public struct Hooks: Codable, Hashable, Sendable {
            /// `data-testid` (or `data-test`, `data-cy`, `data-qa`).
            public var testID: String?
            public var id: String?
            public var role: String?
            public var ariaLabel: String?
            public var name: String?
            /// The start of the element's visible text, at most 80 characters.
            public var text: String?
            /// The tag name, lowercase ("button").
            public var tag: String?
            /// The start of its `class` attribute.
            public var classes: String?

            public init(testID: String? = nil, id: String? = nil, role: String? = nil, ariaLabel: String? = nil,
                        name: String? = nil, text: String? = nil, tag: String? = nil, classes: String? = nil) {
                self.testID = testID
                self.id = id
                self.role = role
                self.ariaLabel = ariaLabel
                self.name = name
                self.text = text
                self.tag = tag
                self.classes = classes
            }

            public var isEmpty: Bool { self == Hooks() }
        }

        /// Where in the source code the element comes from.
        public struct Source: Codable, Hashable, Sendable {
            public var file: String?
            public var line: Int?
            public var column: Int?

            public init(file: String? = nil, line: Int? = nil, column: Int? = nil) {
                self.file = file
                self.line = line
                self.column = column
            }

            /// "src/Login.tsx:42:7", "src/Login.tsx:42" or "src/Login.tsx". Nil without a file.
            public var description: String? {
                guard let file else { return nil }
                guard let line else { return file }
                return column.map { "\(file):\(line):\($0)" } ?? "\(file):\(line)"
            }
        }

        /// The framework component that drew the element, read from the page when the note was made.
        /// A hint for finding the code: it comes from the page's own scripts, so it is never relied on
        /// for anything but showing it and passing it to agents.
        public struct Component: Codable, Hashable, Sendable {
            /// "react", "vue", "svelte" or "angular". Nil when the name or source came from attributes
            /// on the element (a build plugin's `data-source`, say) rather than from a framework.
            public var framework: String?
            /// The nearest component with a real name ("LoginForm").
            public var name: String?
            /// That component and the ones around it, nearest first, at most six.
            public var chain: [String]?
            public var source: Source?

            public init(framework: String? = nil, name: String? = nil, chain: [String]? = nil, source: Source? = nil) {
                self.framework = framework
                self.name = name
                self.chain = chain
                self.source = source
            }
        }

        /// The text it's about, as selected.
        public var quote: String?
        /// A CSS selector for the element, from the page's own picker. The best of `selectors`; kept as
        /// its own field because builds from before `selectors` read only this.
        public var selector: String?
        /// Where it was on screen when made, in page coordinates, for drawing a pin if the selector fails.
        public var x: Double?
        public var y: Double?
        /// How the element reads to a person ("Sign in button").
        public var label: String?
        /// Its size when the note was made.
        public var width: Double?
        public var height: Double?
        public var hooks: Hooks?
        public var component: Component?
        /// Several CSS selectors for the element, most reliable first (a test id before a path of tags).
        public var selectors: [String]?

        public init(quote: String? = nil, selector: String? = nil, x: Double? = nil, y: Double? = nil,
                    label: String? = nil, width: Double? = nil, height: Double? = nil, hooks: Hooks? = nil,
                    component: Component? = nil, selectors: [String]? = nil) {
            self.quote = quote
            self.selector = selector
            self.x = x
            self.y = y
            self.label = label
            self.width = width
            self.height = height
            self.hooks = hooks
            self.component = component
            self.selectors = selectors
        }

        public var isEmpty: Bool { quote == nil && selector == nil && x == nil }
    }

    public var id = UUID()
    /// `MarginStore.pageKey(_:)` of the page.
    public var page: String
    public var url: String
    public var pageTitle: String
    public var anchor: Anchor
    public var body: String
    public var author: Author
    public var status: Status = .open
    public var replies: [Reply] = []
    public var createdAt = Date()
    public var resolvedAt: Date?
    public var resolvedBy: Author?

    public init(url: URL, pageTitle: String, anchor: Anchor = .init(), body: String, author: Author = .you) {
        self.page = MarginStore.pageKey(url)
        self.url = url.absoluteString
        self.pageTitle = pageTitle
        self.anchor = anchor
        self.body = body
        self.author = author
    }
}

@MainActor @Observable
public final class MarginStore {
    public private(set) var notes: [MarginNote] = []
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder.iso.decode([MarginNote].self, from: data) {
            notes = saved
        }
    }

    /// Notes match a page by origin and path; the fragment and query are ignored, except on
    /// localhost, where the query often is the state being reviewed. "www." doesn't count.
    nonisolated public static func pageKey(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.fragment = nil
        let host = (c.host ?? "").lowercased()
        c.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if !(host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".localhost")) { c.query = nil }
        if c.path.count > 1, c.path.hasSuffix("/") { c.path.removeLast() }
        c.scheme = c.scheme?.lowercased()
        return c.string ?? url.absoluteString
    }

    // MARK: Reading

    public func notes(on url: URL) -> [MarginNote] {
        let key = Self.pageKey(url)
        return notes.filter { $0.page == key }.sorted { $0.createdAt < $1.createdAt }
    }

    /// Every note on the same site, newest first: "you have 3 older notes from this site".
    public func notes(onSiteOf url: URL) -> [MarginNote] {
        guard let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host?.lowercased() else { return [] }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        return notes.filter { URL(string: $0.url)?.host()?.lowercased().hasSuffix(site) == true }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// For agents: open notes, optionally only those on pages under `prefix` (e.g. "http://localhost:4322").
    public func openNotes(under prefix: String? = nil) -> [MarginNote] {
        notes.filter { note in
            guard note.status == .open else { return false }
            guard let prefix else { return true }
            return note.url.hasPrefix(prefix) || note.page.hasPrefix(prefix)
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    public func note(_ id: UUID) -> MarginNote? { notes.first { $0.id == id } }

    // MARK: Changing

    @discardableResult
    public func add(_ note: MarginNote) -> MarginNote {
        notes.append(note)
        scheduleSave()
        return note
    }

    public func reply(to id: UUID, author: MarginNote.Author, body: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].replies.append(.init(author: author, body: body))
        scheduleSave()
    }

    public func resolve(_ id: UUID, by author: MarginNote.Author, comment: String? = nil) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        if let comment, !comment.isEmpty { notes[i].replies.append(.init(author: author, body: comment)) }
        notes[i].status = .resolved
        notes[i].resolvedAt = .now
        notes[i].resolvedBy = author
        scheduleSave()
    }

    public func reopen(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].status = .open
        notes[i].resolvedAt = nil
        notes[i].resolvedBy = nil
        scheduleSave()
    }

    public func edit(_ id: UUID, body: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].body = body
        scheduleSave()
    }

    public func delete(_ id: UUID) {
        notes.removeAll { $0.id == id }
        scheduleSave()
    }

    // MARK: Export

    /// The page's notes as Markdown, for pasting into an issue, a PR or a notes app.
    public func markdown(for url: URL) -> String {
        let list = notes(on: url)
        guard let first = list.first else { return "" }
        var out = "## Notes on [\(first.pageTitle.isEmpty ? first.url : first.pageTitle)](\(first.url))\n"
        for n in list {
            out += "\n- [\(n.status == .resolved ? "x" : " ")] \(n.body)"
            if let q = n.anchor.quote { out += "\n  > \(q)" }
            for r in n.replies { out += "\n  - \(r.author.name): \(r.body)" }
        }
        return out + "\n"
    }

    // MARK: Saving

    public func saveNow() {
        saveTask?.cancel()
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.iso.encode(notes).write(to: fileURL, options: .atomic)
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }
}
