import CoreGraphics

/// The way from a side of one box to a side of another, in straight pieces that go across or up and down: as short as it
/// can be, with few corners, and round the boxes instead of over them.
public enum ElbowRoute {
    public enum Side: Int, CaseIterable, Codable, Sendable {
        case top, right, bottom, left
        var out: CGVector { switch self { case .top: CGVector(dx: 0, dy: -1); case .right: CGVector(dx: 1, dy: 0); case .bottom: CGVector(dx: 0, dy: 1); case .left: CGVector(dx: -1, dy: 0) } }

        public func middle(of r: CGRect, room: CGFloat = 0) -> CGPoint {
            CGPoint(x: r.midX + out.dx * (r.width / 2 + room), y: r.midY + out.dy * (r.height / 2 + room))
        }

        /// The side a point in or just beside a box is at. Nil around its middle.
        public static func of(_ p: CGPoint, in r: CGRect) -> Side? {
            let x = (p.x - r.midX) / max(r.width / 2, 1), y = (p.y - r.midY) / max(r.height / 2, 1)
            if max(abs(x), abs(y)) < 0.45 { return nil }
            return abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .bottom : .top)
        }
    }

    /// Without a side, the one that gives the best way. A box without a size is a loose point.
    public static func points(from a: CGRect, _ sideA: Side?, to b: CGRect, _ sideB: Side?, room: CGFloat = 5, stub: CGFloat = 28) -> [CGPoint] {
        var best: (points: [CGPoint], cost: CGFloat)?
        let roomA = a.size == .zero ? 0 : room, roomB = b.size == .zero ? 0 : room
        for s in sideA.map({ [$0] }) ?? Side.allCases {
            for t in sideB.map({ [$0] }) ?? Side.allCases {
                let p = s.middle(of: a, room: roomA), q = t.middle(of: b, room: roomB)
                let p1 = CGPoint(x: p.x + s.out.dx * stub, y: p.y + s.out.dy * stub), q1 = CGPoint(x: q.x + t.out.dx * stub, y: q.y + t.out.dy * stub)
                let around = a.union(b).insetBy(dx: -stub - room, dy: -stub - room)
                let xs = [p1.x, q1.x, (p1.x + q1.x) / 2, (a.maxX + b.minX) / 2, (b.maxX + a.minX) / 2, around.minX, around.maxX]
                let ys = [p1.y, q1.y, (p1.y + q1.y) / 2, (a.maxY + b.minY) / 2, (b.maxY + a.minY) / 2, around.minY, around.maxY]
                let ways = xs.map { [CGPoint(x: $0, y: p1.y), CGPoint(x: $0, y: q1.y)] } + ys.map { [CGPoint(x: p1.x, y: $0), CGPoint(x: q1.x, y: $0)] }
                    + xs.flatMap { x in ys.flatMap { y in [[CGPoint(x: x, y: p1.y), CGPoint(x: x, y: y), CGPoint(x: q1.x, y: y)], [CGPoint(x: p1.x, y: y), CGPoint(x: x, y: y), CGPoint(x: x, y: q1.y)]] } }
                for w in ways {
                    let all = tidy([p, p1] + w + [q1, q]), c = cost(all, a, b)
                    if c < best?.cost ?? .infinity { best = (all, c) }
                }
            }
        }
        return best?.points ?? [CGPoint(x: a.midX, y: a.midY), CGPoint(x: b.midX, y: b.midY)]
    }

    /// Without points in the middle of a straight piece. A turn right back stays, and costs too much to be picked.
    private static func tidy(_ all: [CGPoint]) -> [CGPoint] {
        var out: [CGPoint] = []
        for p in all {
            if let l = out.last, abs(l.x - p.x) < 0.01, abs(l.y - p.y) < 0.01 { continue }
            if out.count > 1 {
                let a = out[out.count - 2], b = out[out.count - 1]
                let sameX = abs(a.x - b.x) < 0.01 && abs(b.x - p.x) < 0.01, sameY = abs(a.y - b.y) < 0.01 && abs(b.y - p.y) < 0.01
                if sameX && (b.y - a.y) * (p.y - b.y) > 0 || sameY && (b.x - a.x) * (p.x - b.x) > 0 { out.removeLast() }
            }
            out.append(p)
        }
        return out
    }

    private static func cost(_ p: [CGPoint], _ a: CGRect, _ b: CGRect) -> CGFloat {
        var c = CGFloat(p.count) * 40
        for i in p.indices.dropFirst() {
            let u = p[i - 1], v = p[i]
            c += abs(u.x - v.x) + abs(u.y - v.y)
            let piece = CGRect(x: min(u.x, v.x), y: min(u.y, v.y), width: abs(u.x - v.x), height: abs(u.y - v.y)).insetBy(dx: -1, dy: -1)
            for r in [a, b] where r.size != .zero && piece.intersects(r) { c += 10_000 }
            if i > 1 {
                let t = p[i - 2], back = (u.x - t.x) * (v.x - u.x) + (u.y - t.y) * (v.y - u.y)
                if back < -0.01 { c += 20_000 }
            }
            // Too short to round both its corners.
            if i > 1, i < p.count - 1, hypot(u.x - v.x, u.y - v.y) < 12 { c += 60 }
        }
        return c
    }
}
