import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// The Scratchpad plugin: pages to write on that open as tabs. Off until it's turned on in the Library. Turning it off
/// takes away the ways to make a page; one already open stays, so nothing written is lost.
@MainActor @Observable
final class Scratchpad {
    static let shared = Scratchpad()
    static let id = "scratchpad"

    var isOn = UserDefaults.standard.bool(forKey: "scratchpad") {
        didSet { UserDefaults.standard.set(isOn, forKey: "scratchpad") }
    }

    /// Pages whose text was just deleted: a view going away doesn't write its page back.
    @ObservationIgnored fileprivate var deleted: Set<URL> = []

    /// Every page, with the tabs that show them.
    func deleteAll(in library: Library) {
        let open = library.allTabs.filter { NotePage.isNote($0.url) }
        deleted.formUnion(open.compactMap(\.url))
        for tab in open { library.close(tab, removingPinned: true) }
        library.archive.removeAll { NotePage.isNote($0.url) }
        try? FileManager.default.removeItem(at: NotePage.folder)
        library.scheduleSave()
    }
}

/// One of its pages: browsa://note/<its id>. Plain text, kept on this Mac.
enum NotePage {
    static var folder: URL { AppFolders.support.appending(path: "Pages", directoryHint: .isDirectory) }
    static var isEmpty: Bool { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).allSatisfy { !$0.hasSuffix(".md") } }
    static func isNote(_ url: URL?) -> Bool { url?.scheme == "browsa" && url?.host() == "note" }
    static func url(_ id: UUID) -> URL { URL(string: "browsa://note/\(id.uuidString)")! }
    static func file(_ url: URL?) -> URL? {
        guard isNote(url), let id = url.flatMap({ UUID(uuidString: $0.lastPathComponent) }) else { return nil }
        return folder.appending(path: id.uuidString + ".md")
    }
    static func read(_ url: URL?) -> String { file(url).flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
    /// Its first line, as the tab's name.
    static func title(of text: String) -> String {
        let first = text.split(separator: "\n").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) } ?? ""
        return first.isEmpty ? String(localized: "Scratchpad") : String(first.prefix(80))
    }
    static func write(_ text: String, _ url: URL?) {
        guard let file = file(url) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data(text.utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

extension Browser {
    /// Open tabs and visited pages about the same thing as the page beside this tab.
    func related(to tab: BrowserTab) async -> [(title: String, url: URL, tab: BrowserTab?)] {
        let beside = (library.splitTabs(of: tab) ?? []).filter { $0.id != tab.id }
        let common: Set<String> = ["with", "from", "that", "this", "your", "home", "page", "http", "https", "about", "what", "have", "voor", "naar", "over"]
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 && !common.contains($0) })
        }
        let wanted = beside.reduce(into: Set<String>()) { $0.formUnion(words($1.displayTitle)) }
        guard !wanted.isEmpty, !tab.isPrivate else { return [] }
        let here = Set(beside.compactMap(\.url))
        var out: [(title: String, url: URL, tab: BrowserTab?, score: Int)] = []
        for t in library.allTabs where !t.isPrivate && t.id != tab.id {
            guard let u = t.url, !here.contains(u), ["http", "https"].contains(u.scheme) else { continue }
            let n = wanted.intersection(words(t.displayTitle)).count
            if n > 0 { out.append((t.displayTitle, u, t, n * 2 + 1)) }
        }
        for w in wanted.sorted(by: { $0.count > $1.count }).prefix(4) {
            for h in await library.history.candidates(matching: w, limit: 12) where !here.contains(h.url) && !out.contains(where: { $0.url == h.url || $0.title == h.title }) {
                out.append((h.title, h.url, nil, wanted.intersection(words(h.title)).count * 2))
            }
        }
        return out.filter { $0.score > 1 && !$0.title.isEmpty }.sorted { $0.score > $1.score }.prefix(6).map { ($0.title, $0.url, $0.tab) }
    }
}

/// A scratchpad page filling its tab.
struct NoteTabView: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    @State private var text = ""
    @State private var isLoaded = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            RelatedStrip(tab: tab) { item in
                text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + "[\(item.title)](\(item.url.absoluteString))\n"
            }
            .padding(.top, 8)
            TextEditor(text: $text)
                .font(.system(size: 15))
                .lineSpacing(4)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text("Write something…").font(.system(size: 15)).foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false) }
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(maxWidth: 760)
                .accessibilityLabel("Scratchpad")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { if let url = tab.url { Scratchpad.shared.deleted.remove(url) }; text = NotePage.read(tab.url); isLoaded = true; if text.isEmpty { focused = true } }
        .onDisappear { if isLoaded, tab.url.map(Scratchpad.shared.deleted.contains) != true { NotePage.write(text, tab.url) } }
        // Quitting doesn't take the view away first, so the last words typed are kept here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            if isLoaded { NotePage.write(text, tab.url) }
        }
        .task(id: text) {
            guard isLoaded else { return }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            NotePage.write(text, tab.url)
            let title = NotePage.title(of: text)
            if tab.title != title { tab.title = title; browser.library.scheduleSave() }
        }
    }
}

/// Pages about the same thing as what's beside this one, ready to add. Only in a split.
struct RelatedStrip: View {
    typealias Item = (title: String, url: URL, tab: BrowserTab?)
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let pick: (Item) -> Void
    @State private var items: [Item] = []

    var body: some View {
        let beside = (browser.library.splitTabs(of: tab) ?? []).filter { $0.id != tab.id }.map { $0.displayTitle }
        Group {
            if !items.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        Text("Related").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(items, id: \.url) { item in
                            Button { pick(item) } label: {
                                HStack(spacing: 5) {
                                    FaviconView(url: item.url, size: 14)
                                    Text(item.title).font(.caption).lineLimit(1).frame(maxWidth: 160)
                                }
                                .padding(.leading, 5).padding(.trailing, 8).frame(height: 24)
                                .background(.primary.opacity(0.07), in: .capsule).contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .help(item.url.absoluteString)
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .task(id: beside) { items = beside.isEmpty ? [] : await browser.related(to: tab) }
    }
}
