import Foundation

/// Where the iOS tab gallery is scrolled when it opens, or when you switch Space inside it.
public enum GalleryTarget: Equatable, Sendable {
    /// Centred on this Today tab's card.
    case card(UUID)
    /// At the top, where the favourites and pinned rows are.
    case top
}

@MainActor
public enum GalleryRules {
    /// Only Today tabs have cards. The current tab, when it's one of them, is centred so the zoom
    /// lands on its card; a pinned tab or a favourite's own tab is lit at the top instead.
    public static func target(for space: Space) -> GalleryTarget {
        guard let id = space.selectedTabID, space.listedToday.contains(where: { $0.id == id }) else { return .top }
        return .card(id)
    }
}
