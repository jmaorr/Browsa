import SwiftUI
import BrowserCore

/// The items of a grid or stack, which you can drag into another order. Put `.reorders(…)` with the same
/// action on the grid or stack round it.
///
/// iOS 27 does this itself: the others move aside as you drag. iOS 26 can't, so there an item is dropped on
/// another to take its place.
struct ReorderableItems<Item: Identifiable, Row: View>: View where Item.ID == UUID {
    let items: [Item]
    let move: ReorderAction
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if #available(iOS 27.0, *) {
            ForEach(items) { row($0) }
                .reorderable()
        } else {
            ForEach(items) { item in
                row(item)
                    .draggable(item.id.uuidString)
                    .dropDestination(for: String.self) { dropped, _ in
                        guard let id = dropped.first.flatMap(UUID.init(uuidString:)),
                              let place = DropOrder.place(for: id, droppedOn: item.id, in: items.map(\.id)) else { return false }
                        switch place {
                        case .before(let next): move([id], next)
                        case .end: move([id], nil)
                        }
                        return true
                    }
            }
        }
    }
}

/// Moves the items with these IDs in front of another, or to the end when there's none.
typealias ReorderAction = (_ ids: [UUID], _ before: UUID?) -> Void

extension View {
    /// The container of some `ReorderableItems`.
    @ViewBuilder func reorders<Item: Identifiable>(_ type: Item.Type, move: @escaping ReorderAction) -> some View where Item.ID == UUID {
        if #available(iOS 27.0, *) {
            reorderContainer(for: type) { difference in
                switch difference.destination.position {
                case .before(let id): move(difference.sources, id)
                case .end: move(difference.sources, nil)
                }
            }
        } else {
            self
        }
    }
}
