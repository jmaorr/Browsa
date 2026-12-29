import Foundation

// The rules for the list of Spaces, shared by the Mac (`Library`) and iOS (`BrowserState`).
// The Mac was the reference: these are its rules, moved here unchanged. Callers do their own
// clean-up around them (unloading pages, moving windows off a deleted Space) and save.

@MainActor
public enum SpaceRules {
    /// A new Space: "Space N" after the regular Spaces, the first palette colour no Space uses yet
    /// (or, once all are used, the number of Spaces so far), and a plain circle for its symbol.
    public static func makeSpace(for spaces: [Space]) -> Space {
        // Private is grey and never uses up a colour.
        let regular = spaces.filter { !$0.isPrivate }
        let used = Set(regular.map(\.colorIndex))
        let color = (0..<SpaceColors.paletteCount).first { !used.contains($0) } ?? regular.count
        return Space(name: String(localized: "Space \(regular.count + 1)"), symbol: "circle.fill", colorIndex: color)
    }

    /// Puts a Space at the end of the list, but before Private, which always stays last.
    public static func insert(_ space: Space, into spaces: inout [Space]) {
        spaces.insert(space, at: spaces.firstIndex { $0.isPrivate } ?? spaces.endIndex)
    }

    /// Makes a new Space and adds it. Callers usually switch to it next, as the Mac does.
    @discardableResult
    public static func add(to spaces: inout [Space]) -> Space {
        let space = makeSpace(for: spaces)
        insert(space, into: &spaces)
        return space
    }

    /// The Private Space, which is never saved or synced.
    public static func makePrivateSpace() -> Space {
        Space(name: String(localized: "Private"), symbol: "eye.slash", colorIndex: 0, isPrivate: true)
    }

    /// Adds or takes away the empty Private Space (iOS). It's always there, last in the list, unless the
    /// user hides it while it's empty. One with tabs in it stays either way.
    public static func fitPrivateSpace(in spaces: inout [Space], showsWhenEmpty: Bool) {
        if let i = spaces.firstIndex(where: \.isPrivate) {
            if !showsWhenEmpty, spaces[i].allTabs.isEmpty { spaces.remove(at: i) }
        } else if showsWhenEmpty {
            spaces.append(makePrivateSpace())
        }
    }

    /// Takes a regular Space out of the list, unless it's the last one. A Space that was where links
    /// from other apps open is forgotten there, so those links go to the current Space again.
    /// Returns false when nothing was deleted. Private isn't handled here: closing it has its own
    /// clean-up in each app.
    @discardableResult
    public static func delete(_ space: Space, from spaces: inout [Space], settings: inout BrowserSettings) -> Bool {
        guard !space.isPrivate, spaces.filter({ !$0.isPrivate }).count > 1,
              let i = spaces.firstIndex(where: { $0.id == space.id }) else { return false }
        spaces.remove(at: i)
        if settings.externalLinksSpaceID == space.id { settings.externalLinksSpaceID = nil }
        return true
    }

    /// The same for an app with one window (iOS): if the deleted Space was the one shown, the first
    /// ordinary Space is shown instead. Never leaves the list without an ordinary Space.
    @discardableResult
    public static func delete(_ space: Space, from spaces: inout [Space], settings: inout BrowserSettings,
                              selected: inout UUID) -> Bool {
        guard delete(space, from: &spaces, settings: &settings) else { return false }
        ensureRegularSpace(in: &spaces)
        if selected == space.id, let first = spaces.first(where: { !$0.isPrivate }) { selected = first.id }
        return true
    }

    /// Moves a Space to where another one is (dragging Spaces into order). Neither may be Private,
    /// which stays last. Returns false when nothing moved.
    @discardableResult
    public static func move(_ id: UUID, to target: UUID, in spaces: inout [Space]) -> Bool {
        guard id != target, let from = spaces.firstIndex(where: { $0.id == id }), !spaces[from].isPrivate,
              let to = spaces.firstIndex(where: { $0.id == target }), !spaces[to].isPrivate else { return false }
        let space = spaces.remove(at: from)
        spaces.insert(space, at: to)
        return true
    }

    /// Both apps assume at least one ordinary Space (`regularSpaces[0]`). A saved state with none,
    /// however it came about, gets a default "Personal" Space instead of crashing. Call it after
    /// loading and after taking a Space away. Returns the Space it made, if it had to.
    @discardableResult
    public static func ensureRegularSpace(in spaces: inout [Space]) -> Space? {
        guard !spaces.contains(where: { !$0.isPrivate }) else { return nil }
        let space = Space(name: String(localized: "Personal"), symbol: "house.fill", colorIndex: 0)
        spaces.insert(space, at: 0)
        return space
    }

    /// Reorders the regular Spaces by offsets into the regular list (as a SwiftUI list's onMove gives
    /// them). Private keeps its place.
    public static func move(fromOffsets source: IndexSet, toOffset destination: Int, in spaces: inout [Space]) {
        let regular = spaces.filter { !$0.isPrivate }.movingElements(fromOffsets: source, toOffset: destination)
        var next = regular.makeIterator()
        spaces = spaces.map { $0.isPrivate ? $0 : next.next()! }
    }
}

extension Array {
    /// The array with the elements at `offsets` moved to `destination`, counted before the move,
    /// as SwiftUI's `move(fromOffsets:toOffset:)` does. Here so code without SwiftUI can use it.
    public func movingElements(fromOffsets offsets: IndexSet, toOffset destination: Int) -> [Element] {
        let valid = offsets.filter { indices.contains($0) }
        let moving = valid.map { self[$0] }
        var rest = self
        for i in valid.reversed() { rest.remove(at: i) }
        let at = Swift.min(Swift.max(destination - valid.filter { $0 < destination }.count, 0), rest.count)
        rest.insert(contentsOf: moving, at: at)
        return rest
    }
}
