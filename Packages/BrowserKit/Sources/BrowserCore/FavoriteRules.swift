import Foundation
import Suggest

// Favourites, as the Mac has them (like Arc's): one list, shown as tiles. A tile shows in every Space, or only in
// the one it was kept to (`Favorite.spaceID`); `shown(_:in:)` is what one Space's grid holds.
// A tile can own a tab (`BrowserTab.favoriteID`), which stays out of the Today list and comes back
// when the tile is clicked. Keeping history's bookmark flag in step is left to callers, since it
// needs the history store.

@MainActor
public enum FavoriteRules {
    /// The favourites one Space shows: the ones for every Space, and its own. With `spaces`, also any kept to a
    /// Space that's gone (deleted on a device with an older Browsa, say), which would show nowhere otherwise.
    public static func shown(_ favorites: [Favorite], in space: UUID?, of spaces: [Space]? = nil) -> [Favorite] {
        favorites.filter { fav in
            guard let own = fav.spaceID, own != space else { return true }
            return spaces.map { !$0.contains { $0.id == own } } ?? false
        }
    }

    /// Keeps a tile to one Space, or with nil shows it in all of them. Tabs it owned in other Spaces go back to
    /// being ordinary Today tabs. Showing it everywhere takes over from the same address kept to other Spaces.
    public static func keep(_ id: UUID, to space: Space?, in favorites: inout [Favorite], spaces: [Space]) {
        guard let i = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[i].spaceID = space?.id
        if let space {
            for s in spaces where s.id != space.id { for t in s.allTabs where t.favoriteID == id { t.favoriteID = nil } }
        } else {
            let key = URLNormalizer.key(for: favorites[i].url)
            let same = favorites.filter { $0.id != id && URLNormalizer.key(for: $0.url) == key }
            for fav in same { remove(fav, from: &favorites, tabs: spaces.flatMap(\.allTabs)) }
        }
    }

    public static func favorite(for url: URL, in favorites: [Favorite]) -> Favorite? {
        let key = URLNormalizer.key(for: url)
        return favorites.first { URLNormalizer.key(for: $0.url) == key }
    }

    public static func isFavorite(_ url: URL, in favorites: [Favorite]) -> Bool {
        favorite(for: url, in: favorites) != nil
    }

    /// The most favourites you can add. Favourites are shared by every Space and, with Sync, every device, so
    /// without a limit the tiles crowd out the tabs below them. Josh chose 20 on 2 Dec 2026.
    ///
    /// The limit is on adding. A first sync that merges two devices' favourites can leave more than this;
    /// they are all kept and shown, and nothing more can be added until some are removed.
    public static let limit = 20

    public static func isFull(_ favorites: [Favorite]) -> Bool { favorites.count >= limit }

    /// What to tell someone who tries to add one more.
    public static let fullMessage = String(localized: "You have \(limit) favourites, which is the most Browsa keeps. Remove one to add another.")

    /// The tiles in the order they show.
    public static func sorted(_ favorites: [Favorite]) -> [Favorite] {
        favorites.sorted { $0.order < $1.order }
    }

    /// Adds a tile at the end, unless that address is already a favourite or the list is full (`limit`).
    /// Returns the new one.
    ///
    /// `space` is the Space whose grid it's added from: only what that shows counts. With `onlyThere`, it's kept to it.
    @discardableResult
    public static func add(url: URL, title: String, to favorites: inout [Favorite], in space: UUID? = nil,
                           onlyThere: Bool = false) -> Favorite? {
        let there = space == nil ? favorites : shown(favorites, in: space)
        guard !isFavorite(url, in: there), !isFull(there) else { return nil }
        // For every Space: the ones that had it to themselves don't show it twice.
        if !onlyThere, let i = favorites.firstIndex(where: { URLNormalizer.key(for: $0.url) == URLNormalizer.key(for: url) }) {
            favorites[i].spaceID = nil
            let kept = favorites[i]
            favorites.removeAll { $0.id != kept.id && URLNormalizer.key(for: $0.url) == URLNormalizer.key(for: url) }
            return kept
        }
        let fav = Favorite(url: url, title: title, order: (favorites.map(\.order).max() ?? -1) + 1, spaceID: onlyThere ? space : nil)
        favorites.append(fav)
        return fav
    }

    /// Removes a tile. The tabs it owned go back to being ordinary Today tabs.
    public static func remove(_ fav: Favorite, from favorites: inout [Favorite], tabs: [BrowserTab]) {
        favorites.removeAll { $0.id == fav.id }
        for tab in tabs where tab.favoriteID == fav.id { tab.favoriteID = nil }
    }

    /// Gives a tile its own name; an empty one goes back to the site's.
    public static func rename(_ id: UUID, to name: String, in favorites: inout [Favorite]) {
        guard let i = favorites.firstIndex(where: { $0.id == id }) else { return }
        favorites[i].customName = name.isEmpty ? nil : name
    }

    /// Drag a tile to just before another one, or to the end. The list comes back in order, numbered 0, 1, 2…
    public static func move(_ fav: Favorite, before target: Favorite?, in favorites: inout [Favorite]) {
        var list = sorted(favorites)
        list.removeAll { $0.id == fav.id }
        let i = target.flatMap { t in list.firstIndex { $0.id == t.id } } ?? list.endIndex
        list.insert(fav, at: i)
        renumber(&list)
        favorites = list
    }

    /// The same, by offsets into the sorted list (a SwiftUI list's onMove).
    public static func move(fromOffsets source: IndexSet, toOffset destination: Int, in favorites: inout [Favorite],
                            shownIn space: UUID? = nil) {
        guard let space else {
            var list = sorted(favorites).movingElements(fromOffsets: source, toOffset: destination)
            renumber(&list)
            favorites = list
            return
        }
        // The ones other Spaces keep to themselves hold their places.
        var moved = sorted(shown(favorites, in: space)).movingElements(fromOffsets: source, toOffset: destination).makeIterator()
        var list = sorted(favorites).map { $0.spaceID == nil || $0.spaceID == space ? moved.next()! : $0 }
        renumber(&list)
        favorites = list
    }

    private static func renumber(_ list: inout [Favorite]) {
        for i in list.indices { list[i].order = i }
    }

    /// What clicking a tile does.
    public enum Opening: Equatable {
        /// Go to this tab.
        case select(BrowserTab)
        /// Open the favourite in a new tab, marked as the tile's own (`favoriteID`).
        case openNew

        public static func == (a: Opening, b: Opening) -> Bool {
            switch (a, b) {
            case (.select(let x), .select(let y)): x.id == y.id
            case (.openNew, .openNew): true
            default: false
            }
        }
    }

    /// The tab the tile owns in this Space; else a tab already on that address that the window lists
    /// (`isListed`: the Mac lists other windows' Today tabs only in those windows); else a new tab.
    /// Favourites belong to every Space, so they always open in the one you're in.
    public static func opening(_ fav: Favorite, in space: Space,
                               isListed: (BrowserTab) -> Bool = { _ in true }) -> Opening {
        if let owned = space.today.first(where: { $0.favoriteID == fav.id }) { return .select(owned) }
        let key = URLNormalizer.key(for: fav.url)
        if let existing = space.allTabs.first(where: { isListed($0) && $0.url.map(URLNormalizer.key(for:)) == key }) {
            return .select(existing)
        }
        return .openNew
    }

    /// Whether a tab can be made a favourite: it has an address that isn't one already, isn't private, and
    /// there is room (`limit`).
    public static func canMakeFavorite(_ tab: BrowserTab, in favorites: [Favorite]) -> Bool {
        guard !tab.isPrivate, let url = tab.url, !isFull(favorites) else { return false }
        return !isFavorite(url, in: favorites)
    }

    /// Makes a tab a favourite, and the favourite's own tab, so it leaves the list and lives in its tile,
    /// as in Arc (the Mac's drag onto the tiles). The tile goes at `index` among the tiles (the end when
    /// nil or past the end); an address that's already a favourite keeps its tile, moved there, and takes
    /// the tab. A pinned tab is unpinned first, by `unpin`, which on the Mac puts it at the end of Today.
    ///
    /// The new list is handed to `setFavorites` before `unpin` runs, so callers can apply it to their own
    /// store. `isNew` says a tile was added, for callers that keep history's bookmark flag in step.
    @discardableResult
    public static func makeFavorite(_ tab: BrowserTab, at index: Int? = nil, favorites: [Favorite], in space: UUID? = nil, onlyThere: Bool = false,
                                    setFavorites: ([Favorite]) -> Void,
                                    unpin: (BrowserTab) -> Void) -> (favorite: Favorite, isNew: Bool)? {
        guard let url = tab.url else { return nil }
        var list = favorites
        func here(_ l: [Favorite]) -> [Favorite] { space == nil ? l : shown(l, in: space) }
        let others = sorted(here(list))
        let isNew = add(url: url, title: tab.displayTitle, to: &list, in: space, onlyThere: onlyThere) != nil
        guard let fav = favorite(for: url, in: here(list)) else { return nil }
        if let index, index < others.count { move(fav, before: others[index], in: &list) }
        setFavorites(list)
        if tab.isPinned { unpin(tab) }
        tab.favoriteID = fav.id
        tab.todayFolderID = nil
        return (fav, isNew)
    }

    /// The same, for one Space's tabs and a plain list: a pinned tab goes to the end of that Space's Today.
    @discardableResult
    public static func makeFavorite(_ tab: BrowserTab, at index: Int? = nil, in favorites: inout [Favorite],
                                    space: Space) -> (favorite: Favorite, isNew: Bool)? {
        var list = favorites
        let made = makeFavorite(tab, at: index, favorites: favorites, in: space.id, setFavorites: { list = $0 },
                                unpin: { TabRules.move($0, before: nil, pinned: false, from: space, to: space) })
        favorites = list
        return made
    }

    /// The tab a tile owns in this Space, if it has one open here.
    public static func ownedTab(of fav: Favorite, in space: Space) -> BrowserTab? {
        space.today.first { $0.favoriteID == fav.id }
    }

    /// "Move to Pinned" and "Move to Today" on a tile: it stops being a favourite and its own tab in
    /// `space` becomes an ordinary pinned tab (at the end of the pinned, as pinning does) or Today tab
    /// (at the top of Today, as unpinning does). Tabs it owned in other Spaces become Today tabs where
    /// they are, as when a tile is removed. Returns the tab, or nil when the tile owns no tab in `space`
    /// (the caller opens one first) or the move isn't allowed (pinning in the Private Space).
    @discardableResult
    public static func moveOut(_ fav: Favorite, toPinned: Bool, in space: Space, favorites: inout [Favorite],
                               tabs: [BrowserTab]) -> BrowserTab? {
        guard let tab = ownedTab(of: fav, in: space), !(toPinned && (space.isPrivate || tab.isPrivate)) else { return nil }
        remove(fav, from: &favorites, tabs: tabs)
        if toPinned {
            TabRules.move(tab, before: nil, pinned: true, from: space, to: space)
        } else {
            space.today.removeAll { $0.id == tab.id }
            space.today.insert(tab, at: 0)
        }
        return tab
    }

    /// A tile is lit while the tab it owns is the one on screen.
    public static func isLit(_ fav: Favorite, current: BrowserTab?) -> Bool {
        current?.favoriteID == fav.id
    }
}
