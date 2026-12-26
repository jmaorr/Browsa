import Foundation

// Folders below New Tab, among Today's tabs. The tabs in one stay ordinary Today tabs: they're cleared and
// archived like the rest, and each just names its folder (`BrowserTab.todayFolderID`). The folder shows where the
// first of its tabs is, so nothing else that reorders Today has to know about folders.
//
// They stay on this Mac. The sync server keeps folders in Pinned only (sync/PROTOCOL.md), so on other devices
// these tabs show in Today without a folder.

/// A line of Today in the sidebar: a folder, or a tab with the folder it's in.
@MainActor
public enum TodayLine: @MainActor Identifiable {
    /// `children` holds the folder's tabs as this window lists them.
    case folder(PinnedFolder)
    case tab(BrowserTab, folder: UUID?)

    public var id: UUID {
        switch self {
        case .folder(let f): f.id
        case .tab(let t, _): t.id
        }
    }
    public var folderID: UUID? {
        switch self {
        case .folder: nil
        case .tab(_, let f): f
        }
    }
    public var isFolder: Bool { if case .folder = self { true } else { false } }
}

@MainActor
public enum TodayOutline {
    /// Today's tabs with each folder's tabs brought together, where the first of them is.
    public static func grouped(_ tabs: [BrowserTab], folders: [PinnedFolder]) -> [BrowserTab] {
        guard !folders.isEmpty else { return tabs }
        let known = Set(folders.map(\.id))
        var done = Set<UUID>()
        return tabs.flatMap { tab -> [BrowserTab] in
            guard let f = tab.todayFolderID, known.contains(f) else { return [tab] }
            return done.insert(f).inserted ? tabs.filter { $0.todayFolderID == f } : []
        }
    }

    /// The lines the sidebar shows. `tabs` is what this window lists, `all` every Today tab in the Space: a folder
    /// with nothing in it comes first, but one whose tabs are all in other windows shows only there. A closed
    /// folder still shows the tab on screen. `hiding` leaves out a dragged tab, or a folder with what it holds.
    public static func lines(_ tabs: [BrowserTab], all: [BrowserTab], folders: [PinnedFolder],
                             selected: UUID? = nil, hiding: UUID? = nil) -> [TodayLine] {
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let used = Set(all.compactMap(\.todayFolderID))
        var out = folders.filter { !used.contains($0.id) && $0.id != hiding }.map { TodayLine.folder($0) }
        var current: UUID?
        for tab in grouped(tabs, folders: folders) {
            guard let id = tab.todayFolderID, var folder = byID[id] else {
                current = nil
                if tab.id != hiding { out.append(.tab(tab, folder: nil)) }
                continue
            }
            guard id != hiding else { continue }
            if current != id {
                current = id
                folder.children = tabs.filter { $0.todayFolderID == id && $0.id != hiding }.map { .tab($0.id) }
                out.append(.folder(folder))
            }
            if tab.id != hiding, folder.isOpen || tab.id == selected { out.append(.tab(tab, folder: id)) }
        }
        return out
    }
}

extension Space {
    public func isTodayFolder(_ id: UUID) -> Bool { todayFolders.contains { $0.id == id } }

    /// A folder of either kind. One in Today comes with its tabs.
    public func folder(_ id: UUID) -> PinnedFolder? {
        guard var folder = todayFolders.first(where: { $0.id == id }) else { return PinnedOutline.folder(id, in: pinnedTree) }
        folder.children = tabs(inTodayFolder: id).map { .tab($0.id) }
        return folder
    }

    public func tabs(inTodayFolder id: UUID) -> [BrowserTab] { today.filter { $0.todayFolderID == id } }

    /// Changes a folder of either kind. False when it isn't there.
    @discardableResult
    public func editFolder(_ id: UUID, _ edit: (inout PinnedFolder) -> Void) -> Bool {
        if let i = todayFolders.firstIndex(where: { $0.id == id }) {
            edit(&todayFolders[i])
            return true
        }
        guard PinnedOutline.folder(id, in: pinnedTree) != nil else { return false }
        setPinnedLayout(PinnedOutline.updating(id, in: pinnedTree, edit))
        return true
    }

    /// A new folder in Today holding `tabs`, which must be Today tabs of this Space.
    @discardableResult
    public func newTodayFolder(name: String, color: String? = nil, symbol: String? = nil, holding tabs: [BrowserTab] = []) -> UUID? {
        guard !isPrivate else { return nil }
        let folder = PinnedFolder(name: name, color: color, symbol: symbol)
        todayFolders.append(folder)
        for tab in tabs where !tab.isPinned { tab.todayFolderID = folder.id }
        return folder.id
    }

    /// Takes a Today folder away; its tabs stay in Today.
    public func removeTodayFolder(_ id: UUID) {
        todayFolders.removeAll { $0.id == id }
        for tab in today where tab.todayFolderID == id { tab.todayFolderID = nil }
    }

    /// Folders nothing is in any more, after Today was cleared.
    public func removeEmptyTodayFolders() {
        let used = Set(today.compactMap(\.todayFolderID))
        if todayFolders.contains(where: { !used.contains($0.id) }) { todayFolders.removeAll { !used.contains($0.id) } }
    }
}
