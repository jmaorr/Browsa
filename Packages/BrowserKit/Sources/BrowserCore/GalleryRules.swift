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

/// When the gallery's zoom may take off for a card, and where the grid should be scrolled first. The
/// grid is laid out invisibly under the flying picture; each display frame the gallery reports where
/// the target card is and where its scroll view stands, and this says what to do.
///
/// The gallery asks SwiftUI to open scrolled to the card, but that request can arrive late, land a row
/// out, or be applied again on the next redraw, which moved the grid after the picture had landed (and
/// before that, left the picture waiting until it gave up and the gallery snapped in). So once the card
/// has a frame, the gallery places it itself, sideways too (centring a card also moves the grid past its
/// side margin, against the edge of the screen): this works out the offset that centres the card, or gets
/// as near as the ends of the scroll view allow, the gallery scrolls there, and the picture flies when
/// the card has settled at that offset.
public enum GalleryLanding {
    public enum Step: Equatable, Sendable {
        /// Fly to this frame now.
        case fly(CGRect)
        /// Look again next frame.
        case wait
        /// The card isn't laid out: ask the scroll view to bring it in.
        case rescroll
        /// Scroll the grid to this vertical offset, which puts the card where it belongs.
        case scroll(to: CGFloat)
        /// It isn't coming: fade the gallery in instead.
        case giveUp
    }

    /// Where the gallery's scroll view stands, in the cards' coordinates.
    public struct Scroll: Equatable, Sendable {
        /// The area content shows in, with the scroll view's insets taken off.
        public var viewport: CGRect
        /// The vertical content offset, and the least and most it can be.
        public var offset: CGFloat
        public var minOffset: CGFloat
        public var maxOffset: CGFloat
        /// How far the grid is scrolled sideways, which should be not at all.
        public var sideways: CGFloat

        public init(viewport: CGRect, offset: CGFloat, minOffset: CGFloat, maxOffset: CGFloat, sideways: CGFloat = 0) {
            self.sideways = sideways
            self.viewport = viewport
            self.offset = offset
            self.minOffset = minOffset
            self.maxOffset = max(minOffset, maxOffset)
        }
    }

    /// How long to wait for the card before giving up on placing it, in seconds of `counted` time.
    public static let timeLimit: TimeInterval = 0.3
    /// The most one display frame counts towards the limit.
    static let longestFrame: TimeInterval = 1.0 / 30

    /// How much of the time since the last display frame counts towards the limit. A phone busy drawing the
    /// page pictures can take most of the limit over one frame. Counted in full, that used up the time before
    /// the grid had been placed, so the zoom was dropped, or landed on a grid still scrolled sideways.
    public static func counted(_ sinceLastFrame: TimeInterval) -> TimeInterval { min(sinceLastFrame, longestFrame) }

    /// A card still not laid out this long after it was asked for is asked for again. The grid only guesses
    /// the height of rows it hasn't laid out, so the first answer can stop well short of the card.
    public static let rescrollAfter: TimeInterval = 0.06
    /// Frames this close (in points) count as the same.
    static let tolerance: CGFloat = 0.5
    /// An offset this close (in points) to the one wanted counts as there.
    static let offsetTolerance: CGFloat = 1

    /// The offset that centres `frame` in the viewport, kept within what the scroll view can reach. A
    /// card in the first or last rows can't be centred, and stays as near as the end allows.
    public static func offset(centring frame: CGRect, in scroll: Scroll) -> CGFloat {
        min(max(scroll.offset + frame.midY - scroll.viewport.midY, scroll.minOffset), scroll.maxOffset)
    }

    /// `frame` is the card's frame this display frame (nil: not laid out), `previous` the last one's;
    /// `scroll` is the scroll view now (nil: not measured yet); `elapsed` is the `counted` time since the gallery
    /// was shown; `asked` is what it was when the card was last asked for, and `placed` says the gallery
    /// has scrolled to an offset this gave. A card found inside `area` is left where it is, not centred: a
    /// favourite's tile or a pinned row, in a gallery that opens at the top.
    public static func next(frame: CGRect?, previous: CGRect?, scroll: Scroll?, elapsed: TimeInterval,
                            asked: TimeInterval, placed: Bool, leftAloneIn area: CGRect? = nil) -> Step {
        let settled = frame.flatMap { f in previous.map { same(f, $0) } } ?? false
        if let frame, let scroll, settled, !frame.isEmpty {
            let wanted = area?.contains(frame) == true ? scroll.offset : offset(centring: frame, in: scroll)
            if placed, abs(wanted - scroll.offset) <= offsetTolerance, abs(scroll.sideways) <= offsetTolerance {
                return .fly(frame)
            }
            if elapsed < timeLimit { return .scroll(to: wanted) }
            // Out of time and not quite where it was sent. A still card on screen is a fine place to land.
            return scroll.viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) ? .fly(frame) : .giveUp
        }
        if elapsed >= timeLimit { return .giveUp }
        if frame == nil, elapsed - asked >= rescrollAfter { return .rescroll }
        return .wait
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
