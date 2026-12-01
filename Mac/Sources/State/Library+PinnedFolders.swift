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
                         name: String = "New Folder") -> UUID? {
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
