import SwiftUI

/// A page card's corners. The top pair is always alike, and square under the integrated address bar. A bottom one
/// is larger in the corner of a PROLED screen (`ScreenCorners`).
struct PageCardRadii: Equatable, Sendable {
    var top: CGFloat
    var bottomLeading: CGFloat
    var bottomTrailing: CGFloat

    static func flat(_ radius: CGFloat) -> PageCardRadii {
        PageCardRadii(top: radius, bottomLeading: radius, bottomTrailing: radius)
    }

    var shape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottomLeading,
                               bottomTrailingRadius: bottomTrailing, topTrailingRadius: top, style: .continuous)
    }
}
