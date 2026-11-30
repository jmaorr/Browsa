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
/// picture; each display frame the gallery reports where the target card is and where its scroll view
/// stands, and this says what to do.
///
/// The picture flies only to a card whose frame has settled (the same on two frames running) and that
/// is where the scroll will leave it: centred in the viewport, or, when it can't be centred because the
/// scroll view is at an end of its range, wherever it sits. A card in the first or last rows is the
/// second case. A card that is merely on screen and still isn't enough: the scroll may not have been
/// applied yet, and the grid would move after the picture landed.
public enum GalleryLanding {
    public enum Step: Equatable, Sendable {
        /// Fly to this frame now.
        case fly(CGRect)
        /// Look again next frame.
        case wait
        /// The card has settled somewhere it shouldn't stay, or hasn't appeared: ask the scroll view
        /// again, once.
        case rescroll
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

        public init(viewport: CGRect, offset: CGFloat, minOffset: CGFloat, maxOffset: CGFloat) {
            self.viewport = viewport
            self.offset = offset
            self.minOffset = minOffset
            self.maxOffset = max(minOffset, maxOffset)
        }
    }

    /// How long to wait for the card before fading instead, in seconds.
    public static let timeLimit: TimeInterval = 0.25
    /// Before this long, a card in the wrong place is given time for the scroll to arrive rather than
    /// asked for again.
    public static let rescrollAfter: TimeInterval = 0.06
    /// Frames this close (in points) count as the same.
    static let tolerance: CGFloat = 0.5
    /// A card's centre this close to the viewport's (in points) counts as centred.
    static let centreTolerance: CGFloat = 4

    /// `frame` is the card's frame this display frame (nil: not laid out), `previous` the last one's;
    /// `scroll` is the scroll view now (nil: not measured yet); `elapsed` is the time since the gallery
    /// was shown; `rescrolled` says a rescroll was already asked for.
    public static func next(frame: CGRect?, previous: CGRect?, scroll: Scroll?, elapsed: TimeInterval,
                            rescrolled: Bool) -> Step {
        let settled = frame.flatMap { f in previous.map { same(f, $0) } } ?? false
        if let frame, let scroll, settled, isWhereItBelongs(frame, in: scroll) { return .fly(frame) }
        if elapsed >= timeLimit { return .giveUp }
        guard !rescrolled, elapsed >= rescrollAfter else { return .wait }
        if settled { return .rescroll }                                 // settled in the wrong place
        if frame == nil, elapsed >= timeLimit / 2 { return .rescroll }  // never laid out
        return .wait
    }

    /// On screen and either centred, or as near the centre as the scroll view's ends allow.
    public static func isWhereItBelongs(_ frame: CGRect, in scroll: Scroll) -> Bool {
        guard !frame.isEmpty, scroll.viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        let off = frame.midY - scroll.viewport.midY
        if abs(off) <= centreTolerance { return true }
        // Above the centre, centring needs a smaller offset: impossible at the top. Below it, a larger
        // one: impossible at the bottom.
        if off < 0 { return scroll.offset <= scroll.minOffset + tolerance }
        return scroll.offset >= scroll.maxOffset - tolerance
    }

    private static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
