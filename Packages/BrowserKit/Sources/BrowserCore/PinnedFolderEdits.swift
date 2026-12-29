import Foundation

// Editing a Space's pinned folders. These were the Mac's `Library+PinnedFolders.swift`; they live
// here so iOS edits folders the same way. Every change goes through `setPinnedLayout`, which also
// puts `pinned` in the order the sidebar shows, so ⌘1…⌘9 and next/previous tab follow it.
// Callers save afterwards (and the Mac refreshes its Live Folder unread marks).
//
// Live Folders (`PinnedFolder.live`) are set up and filled only on the Mac. These functions don't
// stop you editing one, since the Mac uses them for that too; iOS checks `isLivePinned` first and
// only offers ordinary folders.

@MainActor
extension Space {
    /// Sets the layout, fitted to the pinned tabs, and orders `pinned` to match.
    public func setPinnedLayout(_ layout: [PinnedNode]) {
        let tree = PinnedOutline.reconciled(layout, tabs: pinned.map(\.id))
        pinnedLayout = tree
        let byID = Dictionary(pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered = PinnedOutline.tabIDs(tree).compactMap { byID[$0] }
        if ordered.map(\.id) != pinned.map(\.id) { pinned = ordered }
    }

    /// A new folder at `place` (the top of the pinned section by default). With `tab`, a tab already
    /// pinned in this Space, the folder takes the tab's place and holds it. Returns the folder's id,
    /// or nil in the Private Space.
    @discardableResult
    public func newPinnedFolder(at place: PinnedPlace? = nil, holding tab: UUID? = nil,
                                name: String = String(localized: "New Folder")) -> UUID? {
        guard !isPrivate else { return nil }
        var tree = pinnedTree
        var place = place ?? PinnedPlace(parent: nil, index: 0)
        if let tab, let at = PinnedOutline.place(of: tab, in: tree) {
            place = at
            tree = PinnedOutline.removing(tab, from: tree).0
        }
        let folder = PinnedFolder(name: name, isOpen: true, children: tab.map { [.tab($0)] } ?? [])
        setPinnedLayout(PinnedOutline.inserting(.folder(folder), at: place, in: tree))
        return folder.id
    }

    /// Renames a folder. A blank name is ignored (returns false).
    @discardableResult
    public func renamePinnedFolder(_ id: UUID, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        if isTodayFolder(id) { return editFolder(id) { $0.name = name } }
        setPinnedLayout(PinnedOutline.updating(id, in: pinnedTree) { $0.name = name })
        return true
    }

    /// Opens or closes a folder. Saved, so it stays that way on both devices.
    public func setPinnedFolder(_ id: UUID, open: Bool) {
        if isTodayFolder(id) { editFolder(id) { $0.isOpen = open }; return }
        setPinnedLayout(PinnedOutline.updating(id, in: pinnedTree) { $0.isOpen = open })
    }

    /// Takes the folder away. What it held stays pinned, where the folder was (or in Today, for a folder there).
    public func removePinnedFolder(_ id: UUID) {
        if isTodayFolder(id) { removeTodayFolder(id); return }
        setPinnedLayout(PinnedOutline.dissolving(id, in: pinnedTree))
    }

    /// Moves a pinned tab or folder already in this Space to `place` (counted with it taken out).
    /// Reordering within a level, into a folder and nesting a folder are all this.
    public func movePinned(_ id: UUID, to place: PinnedPlace) {
        setPinnedLayout(PinnedOutline.moving(id, to: place, in: pinnedTree))
    }

    /// "Move to" a folder: to the end of `folder`, or with nil, out to the top level just below the
    /// outermost folder it was in (where it already is if it's at the top level).
    public func movePinned(_ id: UUID, toFolder folder: UUID?) {
        guard let place = pinnedPlace(moving: id, toFolder: folder) else { return }
        movePinned(id, to: place)
    }

    /// Where `movePinned(_:toFolder:)` puts an entry, or nil when it stays put.
    public func pinnedPlace(moving id: UUID, toFolder folder: UUID?) -> PinnedPlace? {
        let tree = pinnedTree
        if let folder { return PinnedPlace(parent: folder, index: .max) }
        guard let outer = PinnedOutline.path(of: id, in: tree)?.first else { return nil }
        let at = PinnedOutline.place(of: outer, in: PinnedOutline.removing(id, from: tree).0)
        return PinnedPlace(parent: nil, index: (at?.index ?? -1) + 1)
    }

    /// Folders a tab can be moved into: every folder except Live Folders, which fill themselves.
    public var ordinaryPinnedFolders: [PinnedOutline.FolderEntry] {
        PinnedOutline.folders(pinnedTree).filter { $0.folder.live == nil }
    }

    /// Whether an entry is a Live Folder or sits inside one.
    public func isLivePinned(_ id: UUID) -> Bool {
        let tree = pinnedTree
        let chain = (PinnedOutline.path(of: id, in: tree) ?? []) + [id]
        return chain.contains { PinnedOutline.folder($0, in: tree)?.live != nil }
    }

    /// Whether a device may edit an entry, or put something into it (nil: the top level). Where Live
    /// Folders aren't shown (`showingLive` false, iOS for now), a Live Folder and the tabs in it are
    /// left exactly as the Mac set them.
    public func canEditPinned(_ id: UUID?, showingLive: Bool) -> Bool {
        showingLive || id.map { !isLivePinned($0) } ?? true
    }

    /// The tabs a device shows, in sidebar order (pinned, then Today), for next/previous tab and
    /// ⌘1…⌘9. With `showingLive` false, tabs in Live Folders are left out, as their rows are.
    public func shownTabs(showingLive: Bool) -> [BrowserTab] {
        (showingLive ? pinned : pinned.filter { !isLivePinned($0.id) }) + today
    }

    /// The pinned section's lines. With `showingLive` false (iOS, for now), Live Folders and the
    /// tabs in them are left out; they're still saved as they were.
    public func pinnedRows(selected: UUID?, hiding: UUID? = nil, showingLive: Bool) -> [PinnedRow] {
        let rows = PinnedOutline.rows(pinnedTree, selected: selected, hiding: hiding)
        guard !showingLive else { return rows }
        let tree = pinnedTree
        let live = Set(PinnedOutline.folders(tree).filter { $0.folder.live != nil }.map(\.folder.id))
        return rows.filter { !live.contains($0.id) && !$0.path.contains(where: live.contains) }
    }
}
