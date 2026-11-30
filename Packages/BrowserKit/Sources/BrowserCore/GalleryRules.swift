import Foundation
import CoreGraphics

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

/// When the gallery's zoom may take off for a card. The grid is laid out invisibly under the flying
/// picture; each display frame the gallery reports where the target card is, and this says what to do.
/// The picture flies only to a frame that has settled (the same on two frames running) and whose centre
/// is on screen, so it can't land where a card was before the scroll reached it. A card in the first or
/// last rows can't be centred (a scroll view can't go past its ends), so on screen, where it sits, is
/// right for it too.
public enum GalleryLanding {
    public enum Step: Equatable, Sendable {
        /// Fly to this frame now.
        case fly(CGRect)
        /// Look again next frame.
        case wait
        /// The card is settled off screen, or hasn't appeared: ask the scroll view again, once.
        case rescroll
        /// It isn't coming: fade the gallery in instead.
        case giveUp
    }

    /// How long to wait for the card before fading instead, in seconds.
    public static let timeLimit: TimeInterval = 0.25
    /// Frames this close (in points) count as the same.
    static let tolerance: CGFloat = 0.5

    /// `frame` is the card's frame this display frame (nil: not laid out), `previous` the last one's;
    /// `visible` is the gallery's area on screen, in the same coordinates; `elapsed` is the time since
    /// the gallery was shown; `rescrolled` says a rescroll was already asked for.
    public static func next(frame: CGRect?, previous: CGRect?, visible: CGRect, elapsed: TimeInterval,
                            rescrolled: Bool) -> Step {
        let settled = frame.flatMap { f in previous.map { same(f, $0) } } ?? false
        if let frame, settled, !frame.isEmpty, visible.contains(CGPoint(x: frame.midX, y: frame.midY)) {
            return .fly(frame)
        }
        if elapsed >= timeLimit { return .giveUp }
        guard !rescrolled else { return .wait }
        if settled { return .rescroll }                                 // settled, but off screen
        if frame == nil, elapsed >= timeLimit / 2 { return .rescroll }  // never laid out
        return .wait
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
