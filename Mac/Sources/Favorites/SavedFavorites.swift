import BrowserCore
import Foundation
import Suggest
import SwiftUI

/// A site kept out of the sidebar: one you like but don't open every day.
struct SavedFavorite: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
    var note = ""
    var tags: [String] = []
    var folderID: UUID?
    var added = Date.now
}

struct SavedFavoriteFolder: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var isOpen = true
    /// An SF Symbol and a `FolderColor`; nil is a plain folder.
    var symbol: String?
    var color: String?
    var tint: Color? { color.flatMap(FolderColor.init)?.color }
}

/// How a tag looks, wherever it's shown.
struct SavedTagLook: Codable, Equatable {
    var symbol: String?
    var color: String?
    var tint: Color? { color.flatMap(FolderColor.init)?.color }
}

/// More Favourites: as many as you like, in folders, with tags and notes. Separate from the sidebar's favourites
/// (`FavoriteRules`, at most 20), which this never changes. Kept in a file on this Mac; not synced.
@MainActor @Observable
final class SavedFavorites {
    static let shared = SavedFavorites()

    private(set) var items: [SavedFavorite] = []
    private(set) var folders: [SavedFavoriteFolder] = []
    /// The one whose editor is open in the panel.
    var editing: UUID?
    @ObservationIgnored private let file: URL

    /// By the tag. Only those that were given one.
    private(set) var tagLooks: [String: SavedTagLook] = [:]

    private struct Saved: Codable { var items: [SavedFavorite]; var folders: [SavedFavoriteFolder]; var tagLooks: [String: SavedTagLook]? }

    init(file: URL = AppFolders.support.appending(path: "more-favourites.json")) {
        self.file = file
        guard let data = try? Data(contentsOf: file) else { return }
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            // Never write over a file that can't be read: set it aside first.
            try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(Int(Date.now.timeIntervalSince1970))"))
            return
        }
        items = saved.items
        folders = saved.folders
        tagLooks = saved.tagLooks ?? [:]
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(items: items, folders: folders, tagLooks: tagLooks.isEmpty ? nil : tagLooks)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    // MARK: Looking

    func contains(_ url: URL) -> Bool { item(for: url) != nil }
    func item(for url: URL) -> SavedFavorite? {
        let key = URLNormalizer.key(for: url)
        return items.first { URLNormalizer.key(for: $0.url) == key }
    }

    func items(in folder: UUID?) -> [SavedFavorite] { items.filter { $0.folderID == folder } }

    /// Every tag in use, the most used first.
    var tags: [String] {
        Dictionary(grouping: items.flatMap(\.tags), by: { $0 }).sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.map(\.key)
    }

    /// Those with every word of `text` in their name, address, note, tags or folder, and with `tag` if one is picked.
    func matching(_ text: String, tag: String?) -> [SavedFavorite] {
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.hasPrefix("#") ? $0.dropFirst() : $0 }.filter { !$0.isEmpty }
        return items.filter { f in
            if let tag, !f.tags.contains(tag) { return false }
            let all = ([f.title, URLNormalizer.displayHost(f.url), f.url.path, f.note] + f.tags + [folders.first { $0.id == f.folderID }?.name ?? ""]).joined(separator: " ")
            return words.allSatisfy { all.localizedStandardContains($0) }
        }
    }

    // MARK: Changing

    @discardableResult
    func add(_ url: URL, title: String, to folder: UUID? = nil) -> SavedFavorite {
        if let had = item(for: url) { return had }
        let new = SavedFavorite(url: url, title: title.isEmpty ? URLNormalizer.displayHost(url) : title, folderID: folder)
        items.insert(new, at: 0)
        save()
        return new
    }

    func change(_ id: UUID, _ edit: (inout SavedFavorite) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[i])
        save()
    }

    /// Takes it out, and returns what puts it back where it was.
    func remove(_ id: UUID) -> (() -> Void)? {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return nil }
        let gone = items.remove(at: i)
        save()
        return { [weak self] in
            guard let self, !contains(gone.url) else { return }
            var back = gone
            if !folders.contains(where: { $0.id == back.folderID }) { back.folderID = nil }
            items.insert(back, at: min(i, items.count))
            save()
        }
    }

    @discardableResult
    func addFolder(_ name: String = String(localized: "New Folder")) -> UUID {
        let new = SavedFavoriteFolder(name: name)
        folders.append(new)
        save()
        return new.id
    }

    func changeFolder(_ id: UUID, _ edit: (inout SavedFavoriteFolder) -> Void) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        edit(&folders[i])
        save()
    }

    func changeTag(_ tag: String, _ edit: (inout SavedTagLook) -> Void) {
        var look = tagLooks[tag] ?? SavedTagLook()
        edit(&look)
        tagLooks[tag] = look == SavedTagLook() ? nil : look
        save()
    }

    /// The folder goes; what was in it stays, outside any folder.
    func removeFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        for i in items.indices where items[i].folderID == id { items[i].folderID = nil }
        save()
    }

    /// "work, Reading  list" → ["work", "reading list"], each once.
    static func tags(from text: String) -> [String] {
        var out: [String] = []
        for part in text.split(whereSeparator: { ",\n#".contains($0) }) {
            let tag = part.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            if !tag.isEmpty, !out.contains(tag) { out.append(tag) }
        }
        return out
    }
}

extension Browser {
    /// Adds a page to More Favourites; the one in front when none is given.
    func keepForLater(_ url: URL? = nil, title: String? = nil) {
        guard let url = url ?? currentTab?.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url == currentTab?.url ? currentTab?.isPrivate != true : true else {
            showToast(String(localized: "Open a web page first")); return
        }
        let had = SavedFavorites.shared.contains(url)
        withAnimation(Motion.snappy) { _ = SavedFavorites.shared.add(url, title: title ?? currentTab?.displayTitle ?? "") }
        showToast(had ? String(localized: "Already in More Favourites") : String(localized: "Added to More Favourites"),
                  actions: panel == "favorites" ? [] : [ToastAction(title: String(localized: "Show")) { [weak self] in self?.showPanel("favorites") }])
    }

    /// Goes to the tab it's open in, or opens it.
    func open(_ saved: SavedFavorite) {
        let key = URLNormalizer.key(for: saved.url)
        if let tab = currentSpace.allTabs.first(where: { $0.url.map(URLNormalizer.key(for:)) == key }) { select(tab) }
        else { newTab(url: saved.url, in: currentSpace, source: .bookmark) }
    }
}
