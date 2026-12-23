import Foundation

/// Where a dragged item lands when it's dropped on another, for systems without their own drag to reorder.
public enum DropOrder {
    public enum Place: Equatable, Sendable { case before(UUID), end }

    /// Dropped on something further along, it goes after it, so an item can reach the last place. Nil when
    /// nothing should move: dropped on itself, or dragged in from somewhere else.
    public static func place(for dragged: UUID, droppedOn target: UUID, in order: [UUID]) -> Place? {
        guard dragged != target, let from = order.firstIndex(of: dragged), let to = order.firstIndex(of: target) else { return nil }
        guard from < to else { return .before(target) }
        return to + 1 < order.count ? .before(order[to + 1]) : .end
    }
}
