import AppKit
import BrowserCore
import SwiftUI

extension Easel {
    static let snapsKey = "easelSnaps"
    /// ⌘ held down lets go for as long as you like.
    private var snaps: Bool { UserDefaults.standard.object(forKey: Self.snapsKey) as? Bool ?? true && !NSEvent.modifierFlags.contains(.command) }
    private var reach: CGFloat { 6 / scale }

    /// What's in view and stays where it is.
    private func around(_ moving: Set<UUID>) -> [CGRect] {
        let seen = CGRect(origin: canvas(.zero), size: CGSize(width: viewSize.width / scale, height: viewSize.height / scale))
        return cards.filter { !moving.contains($0.id) && $0.column == nil && ![.stamp, .comment].contains($0.kind) && !($0.kind == .drawing && $0.marker == true) }.map(\.box).filter(seen.intersects)
    }

    /// How much further to move them to line up. Shows the guides for it.
    func snap(_ box: CGRect, moving: Set<UUID>) -> CGSize {
        guard snaps else { show([]); return .zero }
        let s = SmartGuides.move(box, among: around(moving), within: reach)
        show(s.guides)
        return s.by
    }

    /// The same for a corner or a side that's pulled. Those that keep their shape follow the side that's closest.
    func snapSize(_ id: UUID, from: CGRect, w: inout Double, h: inout Double, sx: CGFloat, sy: CGFloat, keepsShape: Bool) -> [CGRect] {
        guard snaps else { return [] }
        let all = around([id])
        var x: CGFloat?, y: CGFloat?
        if sx != 0 {
            let at: CGFloat = sx > 0 ? from.minX + w : from.maxX - w
            if let d = SmartGuides.edge(at, isUpright: true, among: all, within: reach) { x = d * sx }
        }
        if sy != 0 {
            let at: CGFloat = sy > 0 ? from.minY + h : from.maxY - h
            if let d = SmartGuides.edge(at, isUpright: false, among: all, within: reach) { y = d * sy }
        }
        if keepsShape {
            let byX = (x ?? .infinity) / w, byY = (y ?? .infinity) / h, by = abs(byX) < abs(byY) ? byX : byY
            if by.isFinite { w *= 1 + by; h *= 1 + by }
        } else { w += x ?? 0; h += y ?? 0 }
        return all
    }

    func show(_ new: [SmartGuides.Guide]) {
        guard new != guides else { return }
        // A tick you can feel when it catches on something new.
        if !new.isEmpty, !new.allSatisfy({ n in guides.contains { $0.at == n.at && $0.isUpright == n.isUpright } }) { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        guides = new
    }
}

/// The lines while something is dragged: thin, and the same thickness however far you've zoomed.
struct EaselGuidesView: View {
    let easel: Easel
    private static let color = Color(red: 1, green: 0.27, blue: 0.42)

    var body: some View {
        let guides = easel.guides, scale = easel.scale, o = easel.offset
        ZStack {
            Canvas { c, _ in
                for g in guides {
                    let across = g.isUpright ? o.width : o.height, along = g.isUpright ? o.height : o.width
                    let at = (g.at * scale + across).rounded() + 0.5, a = g.from * scale + along, b = g.to * scale + along
                    func p(_ along: CGFloat, _ off: CGFloat = 0) -> CGPoint { g.isUpright ? CGPoint(x: at + off, y: along) : CGPoint(x: along, y: at + off) }
                    var l = Path()
                    l.move(to: p(a)); l.addLine(to: p(b))
                    if g.gap != nil { for e in [a, b] { l.move(to: p(e, -4)); l.addLine(to: p(e, 4)) } }
                    c.stroke(l, with: .color(Self.color), lineWidth: 1)
                }
            }
            ForEach(Array(guides.enumerated()), id: \.offset) { _, g in
                if let gap = g.gap, gap * scale > 30 {
                    let m = (g.from + g.to) / 2
                    Text(Int(gap.rounded()), format: .number).font(.system(size: 10, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 5).frame(height: 16).background(Self.color, in: .capsule).fixedSize()
                        .position(x: (g.isUpright ? g.at : m) * scale + o.width, y: (g.isUpright ? m : g.at) * scale + o.height)
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
