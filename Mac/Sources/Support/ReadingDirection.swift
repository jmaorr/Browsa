import SwiftUI

/// Arabic reads from right to left, and the whole window mirrors: the sidebar is on the right, the panel on the left.
///
/// SwiftUI mirrors what it draws (offsets, positions, shapes and rotations included), but what it measures and where the
/// pointer is stay in the screen's own left-to-right terms. Code that puts something where the pointer is has to
/// turn the one into the other, and does it once, where the measurement or the pointer comes in: from there on, x runs from
/// the leading edge, and nothing else needs to know.
enum ReadingDirection {
    static let isRightToLeft: Bool = {
        // The switches Xcode's right-to-left test languages use.
        if UserDefaults.standard.bool(forKey: "NSForceRightToLeftWritingDirection") { return true }
        return languageIsRightToLeft
    }()

    private static var languageIsRightToLeft: Bool {
        guard let language = Bundle.main.preferredLocalizations.first else { return false }
        return Locale.Language(identifier: language).characterDirection == .rightToLeft
    }

    /// Call before the app object exists. macOS mirrors windows by these two settings, which it only turns on when the
    /// whole Mac is in such a language, not when Browsa alone is. They go where launch arguments go: above the Mac's
    /// own settings, and never saved, so the next language starts clean.
    static func mirrorWindowsIfNeeded() {
        guard languageIsRightToLeft else { return }
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleTextDirection"] = true
        arguments["NSForceRightToLeftWritingDirection"] = true
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// A distance along x: 1 in the reading direction, -1 against it.
    static var sign: CGFloat { isRightToLeft ? -1 : 1 }

    /// `x` counted from the leading edge of something `width` wide.
    static func x(_ x: CGFloat, in width: CGFloat) -> CGFloat { isRightToLeft ? width - x : x }

    static func point(_ p: CGPoint, in width: CGFloat) -> CGPoint { CGPoint(x: x(p.x, in: width), y: p.y) }

    static func rect(_ r: CGRect, in width: CGFloat) -> CGRect {
        isRightToLeft ? CGRect(x: width - r.maxX, y: r.minY, width: r.width, height: r.height) : r
    }
}

extension GeometryProxy {
    /// This view's frame in the sidebar's space, with x from the leading edge.
    var sidebarFrame: CGRect {
        let space = NamedCoordinateSpace.named(SidebarDragging.coordinateSpace)
        let frame = frame(in: space)
        guard ReadingDirection.isRightToLeft, let whole = bounds(of: space) else { return frame }
        return ReadingDirection.rect(frame, in: whole.width)
    }
}
