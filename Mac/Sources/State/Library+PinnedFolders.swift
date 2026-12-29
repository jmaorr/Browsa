import Foundation
import BrowserCore

/// Folders among a space's pinned tabs, like Arc's (see `PinnedOutline`). The edits themselves are
/// shared with iOS (`Space.setPinnedLayout` and friends in BrowserCore); these wrappers add what only
/// the Mac does after each one: refresh Live Folder unread marks and save.
extension Library {
    func setPinnedLayout(_ layout: [PinnedNode], in space: Space) {
        space.setPinnedLayout(layout)
        pinnedLayoutChanged()
    }

    /// A new folder, at `place` (the top of the pinned section by default), holding `tab` if given.
    /// Returns its id so the sidebar can start renaming it.
    @discardableResult
    func newPinnedFolder(in space: Space, at place: PinnedPlace? = nil, holding tab: BrowserTab? = nil,
                         name: String = String(localized: "New Folder")) -> UUID? {
        guard !space.isPrivate else { return nil }
        if let tab, !tab.isPinned || self.space(containing: tab)?.id != space.id {
            pin(tab, in: space, at: PinnedPlace(parent: nil, index: 0))
        }
        let id = space.newPinnedFolder(at: place, holding: tab?.id, name: name)
        pinnedLayoutChanged()
        return id
    }

    func renamePinnedFolder(_ id: UUID, to name: String, in space: Space) {
        guard space.renamePinnedFolder(id, to: name) else { return }
        pinnedLayoutChanged()
    }

    func setPinnedFolder(_ id: UUID, open: Bool, in space: Space) {
        space.setPinnedFolder(id, open: open)
        pinnedLayoutChanged()
    }

    /// Takes the folder away. What it held stays pinned, where the folder was.
    func removePinnedFolder(_ id: UUID, in space: Space) {
        space.removePinnedFolder(id)
        pinnedLayoutChanged()
    }

    /// Changes a folder's name, colour or icon, pinned or in Today.
    func editFolder(_ id: UUID, in space: Space, _ change: (inout PinnedFolder) -> Void) {
        guard space.editFolder(id, change) else { return }
        pinnedLayoutChanged()
    }

    /// Pins a folder that's in Today, with what's in it.
    func pinFolder(_ id: UUID, in space: Space, at place: PinnedPlace? = nil) {
        guard let old = space.folder(id), space.isTodayFolder(id) else { return }
        let tabs = space.tabs(inTodayFolder: id)
        guard let new = space.newPinnedFolder(at: place ?? PinnedPlace(parent: nil, index: .max), name: old.name) else { return }
        space.editFolder(new) { $0.color = old.color; $0.symbol = old.symbol; $0.strength = old.strength }
        space.removeTodayFolder(id)
        for tab in tabs { pin(tab, in: space, at: PinnedPlace(parent: new, index: .max)) }
        space.setPinnedFolder(new, open: old.isOpen)
        pinnedLayoutChanged()
    }

    /// Takes a pinned folder down into Today, first, and gives its new id. Folders inside it dissolve into it:
    /// Today's folders are one level deep.
    @discardableResult
    func unpinFolder(_ id: UUID, in space: Space) -> UUID? {
        guard let old = PinnedOutline.folder(id, in: space.pinnedTree), old.live == nil else { return nil }
        let ids = PinnedOutline.tabIDs(old.children)
        let tabs = ids.compactMap { id in space.pinned.first { $0.id == id } }
        let before = space.today.first
        guard let new = space.newTodayFolder(name: old.name, color: old.color, symbol: old.symbol) else { return nil }
        for tab in tabs {
            move(tab, before: before, pinned: false, fallback: space)
            tab.todayFolderID = new
        }
        space.editFolder(new) { $0.isOpen = old.isOpen }
        for entry in PinnedOutline.folders(old.children) { space.removePinnedFolder(entry.folder.id) }
        space.removePinnedFolder(id)
        pinnedLayoutChanged()
        return new
    }

    /// Moves a pinned tab or folder that's already in `space` to `place`.
    func movePinned(_ id: UUID, to place: PinnedPlace, in space: Space) {
        space.movePinned(id, to: place)
        pinnedLayoutChanged()
    }

    /// Pins `tab` in `space` at `place`, from wherever it was: Today, a favourite's tile, another
    /// space, or elsewhere among the pinned. Goes through `move`, which keeps windows, splits and
    /// profiles right when the tab changes space.
    func pin(_ tab: BrowserTab, in space: Space, at place: PinnedPlace) {
        guard !tab.isPrivate, !space.isPrivate else { return }
        if !tab.isPinned || self.space(containing: tab)?.id != space.id {
            tab.favoriteID = nil
            move(tab, before: nil, pinned: true, fallback: space)
        }
        guard self.space(containing: tab)?.id == space.id else { return }
        movePinned(tab.id, to: place, in: space)
    }

    private func pinnedLayoutChanged() {
        updateLiveUnread()
        scheduleSave()
    }
}
