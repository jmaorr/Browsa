import Foundation

// Folders below New Tab, among Today's tabs. The tabs in one stay ordinary Today tabs: they're cleared and
// archived like the rest, and each just names its folder (`BrowserTab.todayFolderID`). The folder shows where the
// first of its tabs is; an empty one remembers what comes after it (`PinnedFolder.before`). Moving something in the
// sidebar goes through `placeToday` and `placeTodayFolder`, which leave everything else where it was.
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
    /// with nothing in it keeps its place, but one whose tabs are all in other windows shows only there. A closed
    /// folder still shows the tab on screen. `hiding` leaves out a dragged tab, or a folder with what it holds.
    public static func lines(_ tabs: [BrowserTab], all: [BrowserTab], folders: [PinnedFolder],
                             selected: UUID? = nil, hiding: UUID? = nil) -> [TodayLine] {
        let byID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let used = Set(all.compactMap(\.todayFolderID))
        var out: [TodayLine] = []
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
        var new = 0
        for folder in folders where !used.contains(folder.id) && folder.id != hiding {
            guard let before = folder.before else {
                out.insert(.folder(folder), at: new)
                new += 1
                continue
            }
            let place = before.lazy.compactMap { id in out.firstIndex { $0.id == id } }.first ?? out.count
            // Before a tab in a folder is before that folder.
            let around = out.indices.contains(place) ? out[place].folderID : nil
            out.insert(.folder(folder), at: around.flatMap { id in out.firstIndex { $0.id == id } } ?? place)
        }
        return out
    }

    /// The slot after a folder's last line, where a tab put in it goes.
    public static func end(of folder: UUID, in lines: [TodayLine]) -> Int {
        lines.lastIndex { $0.id == folder || $0.folderID == folder }.map { $0 + 1 } ?? lines.count
    }

    /// The tab a slot comes before; nil at the end. A folder's line stands for its first tab.
    static func tab(after index: Int, in lines: [TodayLine], of today: [BrowserTab]) -> BrowserTab? {
        for line in lines.dropFirst(index) {
            switch line {
            case .tab(let t, _): return t
            case .folder(let f): if let id = f.children.first?.id, let t = today.first(where: { $0.id == id }) { return t }
            }
        }
        return nil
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

// MARK: - Moving things

extension Space {
    /// Puts `tab`, with the rest of its split in `row`, in a slot among Today's lines, in `folder` or in none. Every
    /// other line stays where it is. `lines` is what the window shows without the tab, `isListed` which tabs it
    /// lists, and `move` takes a tab to just before another, or to the end.
    public func placeToday(_ tab: BrowserTab, row: [BrowserTab], at index: Int, folder: UUID?, lines: [TodayLine],
                           isListed: (BrowserTab) -> Bool = { _ in true }, move: (BrowserTab, BrowserTab?) -> Void) {
        gatherFolders(isListed)
        move(tab, TodayOutline.tab(after: index, in: lines, of: today))
        for t in row { t.todayFolderID = folder }
        var order = lines.map(\.id)
        order.insert(tab.id, at: min(index, order.count))
        holdEmptyFolders(in: order)
    }

    /// The same for a folder and what it holds.
    public func placeTodayFolder(_ id: UUID, at index: Int, lines: [TodayLine],
                                 isListed: (BrowserTab) -> Bool = { _ in true }, move: (BrowserTab, BrowserTab?) -> Void) {
        gatherFolders(isListed)
        let before = TodayOutline.tab(after: index, in: lines, of: today)
        for tab in tabs(inTodayFolder: id) { move(tab, before) }
        var order = lines.map(\.id)
        order.insert(id, at: min(index, order.count))
        holdEmptyFolders(in: order)
    }

    /// Brings each folder's tabs together in `today`, as the sidebar shows them, so one leaving doesn't show the
    /// folder at the next one's place. Tabs of other windows stay put.
    private func gatherFolders(_ isListed: (BrowserTab) -> Bool) {
        let slots = today.indices.filter { isListed(today[$0]) }
        let grouped = TodayOutline.grouped(slots.map { today[$0] }, folders: todayFolders)
        var all = today
        for (slot, tab) in zip(slots, grouped) { all[slot] = tab }
        if all.map(\.id) != today.map(\.id) { today = all }
    }

    /// Notes where the empty folders are, from the lines in the order they should have.
    func holdEmptyFolders(in order: [UUID]) {
        let used = Set(today.compactMap(\.todayFolderID))
        for i in todayFolders.indices where !used.contains(todayFolders[i].id) {
            guard let at = order.firstIndex(of: todayFolders[i].id) else { continue }
            todayFolders[i].before = Array(order[(at + 1)...].prefix(50))
        }
    }

    /// Tabs left Today, however that came about: a folder that lost its last one stays where it was, and an empty
    /// one no longer goes by a tab that's gone (or is on its way to another place).
    func holdFoldersEmptied(since old: [BrowserTab]) {
        guard !todayFolders.isEmpty else { return }
        let gone = Set(old.map(\.id)).subtracting(today.map(\.id))
        guard !gone.isEmpty else { return }
        let used = Set(today.compactMap(\.todayFolderID))
        for i in todayFolders.indices where !used.contains(todayFolders[i].id) {
            let id = todayFolders[i].id
            if let at = old.firstIndex(where: { $0.todayFolderID == id }) {
                let after = old[(at + 1)...].filter { $0.todayFolderID != id && !gone.contains($0.id) }
                todayFolders[i].before = Array(after.flatMap { t in [t.todayFolderID, t.id].compactMap { $0 } }.prefix(50))
            } else {
                todayFolders[i].before?.removeAll { gone.contains($0) }
            }
        }
    }
}
