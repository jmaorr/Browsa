#if os(iOS)
import Foundation
import UIKit
import WebKit
import Suggest

extension BrowserState {
    // MARK: Website data

    /// Forgets cookies and site storage from regular tabs. Private tabs have their own store.
    public func clearWebsiteData() async {
        await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                      modifiedSince: .distantPast)
        HTTPCookieStorage.shared.removeCookies(since: .distantPast)
        // The open page still looks signed in until it's loaded again.
        if currentTab?.isPrivate == false { reload() }
    }

    // MARK: Spaces

    /// A new Space (`SpaceRules`), which becomes the current one, as on the Mac.
    @discardableResult
    public func addSpace() -> Space {
        let space = SpaceRules.add(to: &spaces)
        selectSpace(space)
        scheduleSave()
        return space
    }

    public func deleteSpace(_ space: Space) {
        if space.isPrivate { closePrivateTabs(); return }
        let tabs = space.allTabs
        guard SpaceRules.delete(space, from: &spaces, settings: &settings, selected: &selectedSpaceID) else { return }
        favorites.removeAll { $0.spaceID == space.id }
        tabs.forEach { pool.remove($0.id) }
        onIntendedBulkRemoval?()
        scheduleSave()
    }

    public func renameSpace(_ space: Space, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        space.name = name
        scheduleSave()
    }

    /// The Space's icon, from the shared list (`SpaceSymbols`).
    public func setSymbol(_ symbol: String, of space: Space) {
        guard !space.isPrivate else { return }
        space.symbol = symbol
        scheduleSave()
    }

    /// One of the eight hue presets (`SpaceColors.presets`), as the Mac's theme editor sets it. The
    /// shade, and a light or dark appearance the Mac set, are kept.
    public func setHue(_ hue: Double, of space: Space) {
        guard !space.isPrivate else { return }
        space.themeHue = hue
        scheduleSave()
    }

    /// Drags a Space to where another is (Private stays last).
    public func moveSpace(_ id: UUID, to target: UUID) {
        if SpaceRules.move(id, to: target, in: &spaces) { scheduleSave() }
    }

    /// Reorders Spaces by offsets into `regularSpaces`, for a list's drag to reorder in Settings.
    public func moveSpaces(fromOffsets source: IndexSet, toOffset destination: Int) {
        SpaceRules.move(fromOffsets: source, toOffset: destination, in: &spaces)
        scheduleSave()
    }

    /// A link opened from another app (once this is the default browser).
    public func openExternal(_ url: URL) {
        // Never into Private: links from other apps belong with your normal tabs.
        let target = regularSpaces.first { $0.id == settings.externalLinksSpaceID } ?? regularTargetSpace
        isNewTabSheetPresented = false
        newTab(url: url, in: target, source: .link)
    }

    // MARK: Archive

    public func restoreFromArchive(_ tab: BrowserTab) {
        archive.removeAll { $0.id == tab.id }
        tab.lastActive = .now
        regularTargetSpace.today.insert(tab, at: 0)
        select(tab)
    }

    public func clearArchive() {
        archive.removeAll()
        onIntendedBulkRemoval?()
        scheduleSave()
    }

    // MARK: Saved sites

    public func isSaved(_ url: URL) -> Bool {
        let key = URLNormalizer.key(for: url)
        return saved.contains { URLNormalizer.key(for: $0.url) == key }
    }

    /// The page menu's Save / Unsave for the current page. Keeps a picture of the page for the list.
    public func toggleSavedForCurrentTab() {
        guard let tab = currentTab, let url = tab.url else { return }
        let key = URLNormalizer.key(for: url)
        if let existing = saved.first(where: { URLNormalizer.key(for: $0.url) == key }) {
            removeSaved(existing)
            showToast(String(localized: "Removed from Saved"))
            return
        }
        let site = SavedSite(url: url, title: tab.displayTitle)
        saved.insert(site, at: 0)
        if let image = pool.existingSession(for: tab.id)?.renderThumbnail() ?? thumbnails[tab.id] {
            thumbnails[site.id] = image
            // A private page's picture stays in memory, like private tabs' own.
            if !tab.isPrivate, let thumbnailStore, let data = image.jpegData(compressionQuality: 0.7) {
                let id = site.id
                Task.detached(priority: .utility) { thumbnailStore.save(data, for: id) }
            }
        }
        showToast(String(localized: "Saved"))
        scheduleSave()
    }

    public func removeSaved(_ site: SavedSite) {
        saved.removeAll { $0.id == site.id }
        thumbnails[site.id] = nil
        if let thumbnailStore {
            let id = site.id
            Task.detached(priority: .utility) { thumbnailStore.remove(id) }
        }
        scheduleSave()
    }

    // MARK: Favourites

    public func isFavorite(_ url: URL) -> Bool { FavoriteRules.isFavorite(url, in: FavoriteRules.shown(favorites, in: currentSpace.id, of: spaces)) }

    public var sortedFavorites: [Favorite] { FavoriteRules.sorted(FavoriteRules.shown(favorites, in: currentSpace.id, of: spaces)) }

    public func addFavorite(url: URL, title: String) {
        guard FavoriteRules.add(url: url, title: title, to: &favorites, in: currentSpace.id) != nil else {
            if !isFavorite(url), FavoriteRules.isFull(sortedFavorites) { showToast(FavoriteRules.fullMessage) }
            return
        }
        Task { await history.setBookmarked(url, true) }
        scheduleSave()
    }

    /// Removes the tile. Tabs it owned go back to being ordinary Today tabs.
    public func removeFavorite(_ fav: Favorite) {
        FavoriteRules.remove(fav, from: &favorites, tabs: spaces.flatMap(\.allTabs))
        Task { await history.setBookmarked(fav.url, false) }
        scheduleSave()
    }

    public func renameFavorite(_ fav: Favorite, to name: String) {
        FavoriteRules.rename(fav.id, to: name, in: &favorites)
        scheduleSave()
    }

    public func moveFavorites(fromOffsets: IndexSet, toOffset: Int) {
        FavoriteRules.move(fromOffsets: fromOffsets, toOffset: toOffset, in: &favorites, shownIn: currentSpace.id)
        scheduleSave()
    }

    public func moveFavorite(_ fav: Favorite, before target: Favorite?) {
        FavoriteRules.move(fav, before: target, in: &favorites)
        scheduleSave()
    }

    /// A tap on a favourite tile, by the Mac's rule: the tab the tile owns in this Space, else a tab
    /// already on that address, else a new tab owned by the tile (kept out of the Today list).
    public func open(_ favorite: Favorite) {
        isNewTabSheetPresented = false
        switch FavoriteRules.opening(favorite, in: currentSpace) {
        case .select(let tab):
            select(tab)
        case .openNew:
            let tab = newTab(url: favorite.url, in: currentSpace, source: .bookmark)
            tab.favoriteID = favorite.id
            scheduleSave()
        }
    }

    /// "Move to Pinned" / "Move to Today" on a tile: it stops being a favourite, and its tab in this
    /// Space becomes a pinned or Today tab (`FavoriteRules.moveOut`). With no tab of its own here,
    /// one is opened first. Not in the Private Space, where favourites open private tabs.
    public func moveOut(_ fav: Favorite, toPinned: Bool) {
        let space = currentSpace
        guard !space.isPrivate else { return }
        if FavoriteRules.ownedTab(of: fav, in: space) == nil {
            let tab = newTab(url: fav.url, in: space, source: .bookmark)
            tab.favoriteID = fav.id
        }
        guard FavoriteRules.moveOut(fav, toPinned: toPinned, in: space, favorites: &favorites,
                                    tabs: spaces.flatMap(\.allTabs)) != nil else { return }
        Task { await history.setBookmarked(fav.url, false) }
        scheduleSave()
    }

    /// Whether a tile should be lit: its own tab is the one on screen.
    public func isLit(_ favorite: Favorite) -> Bool { FavoriteRules.isLit(favorite, current: currentTab) }

    /// Whether "Add to Favourites" is offered for a tab.
    public func canMakeFavorite(_ tab: BrowserTab) -> Bool { FavoriteRules.canMakeFavorite(tab, in: sortedFavorites) }

    /// "Add to Favourites" from a tab's menu: the tab becomes the new tile's own tab (a pinned one goes
    /// to the end of Today first), by the Mac's rule (`FavoriteRules.makeFavorite`).
    public func makeFavorite(_ tab: BrowserTab, at index: Int? = nil) {
        guard canMakeFavorite(tab), let url = tab.url, let space = TabRules.space(containing: tab, in: spaces),
              let made = FavoriteRules.makeFavorite(tab, at: index, in: &favorites, space: space) else { return }
        if made.isNew { Task { await history.setBookmarked(url, true) } }
        scheduleSave()
    }

    // MARK: Tabs

    /// "Clear Tabs": closes the other Today tabs in the current Space, keeping the one on screen.
    public func clearToday() {
        let keep = currentTab?.id
        onIntendedBulkRemoval?()
        for t in currentSpace.listedToday where t.id != keep { close(t) }
    }

    /// A name you give a tab; empty goes back to the page's title.
    public func rename(_ tab: BrowserTab, to name: String) {
        TabRules.rename(tab, to: name)
        scheduleSave()
    }

    /// "Duplicate Tab": the same address in a new tab, as on the Mac.
    public func duplicate(_ tab: BrowserTab) {
        guard let url = tab.url else { return }
        newTab(url: url, in: TabRules.space(containing: tab, in: spaces), source: .link)
    }

    /// "Move to <Space>". The tab lands at the top of that Space's Today.
    public func move(_ tab: BrowserTab, to space: Space) {
        let wasCurrent = currentTab?.id == tab.id
        guard OneWindowRules.move(tab, to: space, in: spaces, selection: &selection) else { return }
        if wasCurrent { currentTab?.lastActive = .now }
        scheduleSave()
    }

    // MARK: Pinned folders
    // Ordinary folders only: Live Folders are set up and filled on the Mac, and iOS leaves them as they are.

    /// The pinned section's lines for the current window, without Live Folders.
    public func pinnedRows(in space: Space, hiding: UUID? = nil) -> [PinnedRow] {
        space.pinnedRows(selected: space.selectedTabID, hiding: hiding, showingLive: Self.showsLiveFolders)
    }

    /// Pins `tab` in `space` at `place`, from wherever it was: Today, a favourite's tile, another Space,
    /// or elsewhere among the pinned.
    public func pin(_ tab: BrowserTab, in space: Space, at place: PinnedPlace) {
        let wasCurrent = currentTab?.id == tab.id
        guard OneWindowRules.pin(tab, in: space, at: place, spaces: spaces, selection: &selection,
                                 showingLive: Self.showsLiveFolders) else { return }
        if wasCurrent { currentTab?.lastActive = .now }
        scheduleSave()
    }

    /// A new folder at the top of the pinned section, holding `tab` if given (pinning it first).
    /// Returns its id so the view can start renaming it.
    @discardableResult
    public func newPinnedFolder(in space: Space, holding tab: BrowserTab? = nil) -> UUID? {
        let id = OneWindowRules.newPinnedFolder(in: space, holding: tab, spaces: spaces, selection: &selection,
                                                showingLive: Self.showsLiveFolders)
        if id != nil { scheduleSave() }
        return id
    }

    public func renamePinnedFolder(_ id: UUID, to name: String, in space: Space) {
        guard canEdit(id, in: space), space.renamePinnedFolder(id, to: name) else { return }
        scheduleSave()
    }

    public func setPinnedFolder(_ id: UUID, open: Bool, in space: Space) {
        guard canEdit(id, in: space) else { return }
        space.setPinnedFolder(id, open: open)
        scheduleSave()
    }

    /// Takes the folder away; what it held stays pinned where it was.
    public func removePinnedFolder(_ id: UUID, in space: Space) {
        guard canEdit(id, in: space) else { return }
        space.removePinnedFolder(id)
        scheduleSave()
    }

    /// Reorders within a level, or moves into another folder (nesting included).
    public func movePinned(_ id: UUID, to place: PinnedPlace, in space: Space) {
        guard canEdit(id, in: space), canEdit(place.parent, in: space) else { return }
        space.movePinned(id, to: place)
        scheduleSave()
    }

    /// "Move to" a folder, or with nil out of the one it's in.
    public func movePinned(_ id: UUID, toFolder folder: UUID?, in space: Space) {
        guard let place = space.pinnedPlace(moving: id, toFolder: folder) else { return }
        movePinned(id, to: place, in: space)
    }

    private func canEdit(_ id: UUID?, in space: Space) -> Bool {
        space.canEditPinned(id, showingLive: Self.showsLiveFolders)
    }
}
#endif
