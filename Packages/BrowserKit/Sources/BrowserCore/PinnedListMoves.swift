import Foundation

// The pinned section as the iOS lists show it. The lists draw `PinnedRow`s (see `PinnedOutline.rows`);
// these answer the questions a row's menu and a list's reorder ask about them.

extension PinnedOutline {
    /// How many tabs a folder holds, nested folders included: the count a closed folder shows.
    public static func tabCount(inFolder id: UUID, in layout: [PinnedNode]) -> Int {
        folder(id, in: layout).map { tabIDs($0.children).count } ?? 0
    }

    /// The folders "Move to" offers for an entry: every ordinary folder except the one it's already
    /// in, and, for a folder, itself and the folders inside it.
    public static func moveTargets(for id: UUID, in layout: [PinnedNode]) -> [FolderEntry] {
        let parent = place(of: id, in: layout)?.parent
        return folders(layout).filter { entry in
            entry.folder.live == nil && entry.folder.id != id && entry.folder.id != parent && !entry.path.contains(id)
        }
    }

    /// A list's drag to reorder, turned into where the entry goes. `rows` are the rows as shown, the
    /// moved one included; `destination` is the list's offset into them (as `onMove` gives it). The
    /// entry keeps its own level: a move that would take it into or out of a folder returns nil, as
    /// does a row that isn't shown. Folders take what they hold with them.
    public static func listMove(_ id: UUID, toOffset destination: Int, rows: [PinnedRow],
                                layout: [PinnedNode]) -> PinnedPlace? {
        guard let moved = rows.first(where: { $0.id == id }),
              let from = place(of: id, in: layout) else { return nil }
        let isMoving = { (row: PinnedRow) in row.id == id || row.path.contains(id) }
        let remaining = rows.filter { !isMoving($0) }
        let index = rows.prefix(max(0, min(destination, rows.count))).filter { !isMoving($0) }.count
        let without = removing(id, from: layout).0
        let to = place(at: index, depth: moved.depth, rows: remaining, layout: without)
        return to.parent == from.parent ? to : nil
    }

    /// The same for a move that names the row it lands before (nil: the end), as a reorderable
    /// container reports it.
    public static func listMove(_ id: UUID, before target: UUID?, rows: [PinnedRow],
                                layout: [PinnedNode]) -> PinnedPlace? {
        let offset = target.flatMap { t in rows.firstIndex { $0.id == t } } ?? rows.count
        return listMove(id, toOffset: offset, rows: rows, layout: layout)
    }
}
