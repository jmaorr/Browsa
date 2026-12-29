import Foundation

// Moving tabs between a Space's sections and between Spaces, as the Mac does it. These change the
// model only. The Mac wraps them with what only it has (which window a Today tab belongs to,
// windows that must move off a tab, split views, profiles); iOS calls them as they are.

@MainActor
public enum TabRules {
    public static func space(containing tab: BrowserTab, in spaces: [Space]) -> Space? {
        spaces.first { $0.allTabs.contains { $0.id == tab.id } }
    }

    /// Pin or unpin. Pinning puts the tab at the end of the pinned tabs; unpinning puts it at the
    /// top of Today. Private tabs never pin (pinned tabs outlive closing). Returns false when
    /// nothing changed.
    @discardableResult
    public static func togglePinned(_ tab: BrowserTab, in space: Space) -> Bool {
        guard !tab.isPrivate else { return false }
        if tab.isPinned {
            space.pinned.removeAll { $0.id == tab.id }
            space.today.insert(tab, at: 0)
        } else {
            space.today.removeAll { $0.id == tab.id }
            space.pinned.append(tab)
            tab.todayFolderID = nil
        }
        tab.isPinned.toggle()
        return true
    }

    /// Whether a drag can take `tab` to a section in `to`: never between a private and an ordinary
    /// Space, and a private tab never into the pinned section.
    public static func canPlace(_ tab: BrowserTab, pinned: Bool, from: Space, to: Space) -> Bool {
        !(tab.isPrivate && pinned) && from.isPrivate == to.isPrivate
    }

    /// Drag and drop: `tab` lands just before `target` in the pinned or Today section of `to`, or at
    /// the end of that section when there's no target. Returns false when the move isn't allowed.
    @discardableResult
    public static func move(_ tab: BrowserTab, before target: BrowserTab?, pinned: Bool, from: Space, to: Space) -> Bool {
        guard canPlace(tab, pinned: pinned, from: from, to: to) else { return false }
        from.pinned.removeAll { $0.id == tab.id }
        from.today.removeAll { $0.id == tab.id }
        tab.isPinned = pinned
        if pinned || from.id != to.id { tab.todayFolderID = nil }
        if pinned {
            let i = target.flatMap { t in to.pinned.firstIndex { $0.id == t.id } } ?? to.pinned.endIndex
            to.pinned.insert(tab, at: i)
        } else {
            let i = target.flatMap { t in to.today.firstIndex { $0.id == t.id } } ?? to.today.endIndex
            to.today.insert(tab, at: i)
        }
        return true
    }

    /// Whether "Move to <Space>" can take `tab` from `from` to `to`.
    public static func canMove(_ tab: BrowserTab, from: Space, to: Space) -> Bool {
        from.id != to.id && !to.isPrivate && !tab.isPrivate
    }

    /// "Move to <Space>": the tab leaves wherever it was (pinned or Today) and goes to the top of the
    /// other Space's Today, unpinned. Returns false when the move isn't allowed.
    @discardableResult
    public static func move(_ tab: BrowserTab, from: Space, to: Space) -> Bool {
        guard canMove(tab, from: from, to: to) else { return false }
        from.pinned.removeAll { $0.id == tab.id }
        from.today.removeAll { $0.id == tab.id }
        if from.selectedTabID == tab.id { from.selectedTabID = nil }
        tab.isPinned = false
        tab.todayFolderID = nil
        to.today.insert(tab, at: 0)
        return true
    }

    /// Moves `tab` to just before `target` within Today (the tab gallery's drag).
    public static func moveToday(_ tab: BrowserTab, before target: BrowserTab, in space: Space) {
        guard tab.id != target.id, let from = space.today.firstIndex(where: { $0.id == tab.id }),
              let to = space.today.firstIndex(where: { $0.id == target.id }) else { return }
        space.today = space.today.movingElements(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
    }

    /// Reorders Today by offsets into `listedToday` (the list people see, without the tabs favourite
    /// tiles hold). The favourite tabs keep their own slots.
    public static func moveListedToday(in space: Space, fromOffsets source: IndexSet, toOffset destination: Int) {
        var moved = space.listedToday.movingElements(fromOffsets: source, toOffset: destination).makeIterator()
        space.today = space.today.map { $0.favoriteID == nil ? moved.next()! : $0 }
    }

    /// A tab you name yourself; an empty name, or the page's own title, goes back to the page's title.
    public static func rename(_ tab: BrowserTab, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        tab.customTitle = name.isEmpty || name == tab.title ? nil : name
    }

    /// "Duplicate Tab": a fresh tab for the same address, as the Mac's menu makes it (the page loads
    /// again; its history and name aren't copied). The caller puts it in Today and loads it.
    public static func duplicate(_ tab: BrowserTab) -> BrowserTab {
        BrowserTab(url: tab.url, title: tab.title, isPrivate: tab.isPrivate)
    }
}
