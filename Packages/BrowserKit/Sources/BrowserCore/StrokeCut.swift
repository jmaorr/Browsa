import CoreGraphics
import Foundation

/// What's left of a drawn line after an eraser went over it.
public enum StrokeCut {
    /// The pieces outside a round eraser of `radius` that moved from `a` to `b`, in order, or nil when it didn't
    /// touch the line. A line between two far-apart points is cut where the eraser crossed it, not at its points.
    public static func pieces(of points: [CGPoint], erasing a: CGPoint, to b: CGPoint, radius: CGFloat) -> [[CGPoint]]? {
        guard radius > 0, let first = points.first else { return nil }
        let reach = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -radius, dy: -radius)
        func isErased(_ p: CGPoint) -> Bool { distance(p, a, b) <= radius }

        var pieces: [[CGPoint]] = [], piece: [CGPoint] = [], touched = false
        var last = first, lastErased = isErased(first)
        if lastErased { touched = true } else { piece = [first] }
        for q in points.dropFirst() {
            let p = last
            let box = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y)).insetBy(dx: -0.01, dy: -0.01)
            // Looked at in small steps only where the eraser could be.
            let steps = box.intersects(reach) ? min(2_000, max(1, Int((hypot(q.x - p.x, q.y - p.y) / (radius / 8)).rounded(.up)))) : 1
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps), at = s == steps ? q : CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
                let erased = isErased(at)
                if erased {
                    touched = true
                    if !lastErased {
                        if piece.last != last { piece.append(last) }
                        if piece.count > 1 { pieces.append(piece) }
                        piece = []
                    }
                } else if lastErased || s == steps {
                    piece.append(at)
                }
                last = at; lastErased = erased
            }
        }
        guard touched else { return nil }
        if piece.count > 1 { pieces.append(piece) }
        return pieces
    }

    /// From a point to the nearest place on the line from `a` to `b`.
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, length = dx * dx + dy * dy
        let t = length == 0 ? 0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1)
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}
