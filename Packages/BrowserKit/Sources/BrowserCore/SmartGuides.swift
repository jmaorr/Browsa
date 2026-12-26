import CoreGraphics

/// What something being dragged lines up with: the edges and middles of what's around it, and the same room between
/// one and the next. Answers with how far to move it to be exactly there, and the lines that show why.
public enum SmartGuides {
    public struct Guide: Equatable, Sendable {
        /// Runs from top to bottom, at an x. Otherwise from left to right, at a y.
        public var isUpright: Bool
        public var at: CGFloat, from: CGFloat, to: CGFloat
        /// Of a gap: how wide it is. Then it runs across the gap instead.
        public var gap: CGFloat?

        public init(isUpright: Bool, at: CGFloat, from: CGFloat, to: CGFloat, gap: CGFloat? = nil) {
            self.isUpright = isUpright; self.at = at; self.from = from; self.to = to; self.gap = gap
        }
    }

    /// Of something that's moved whole.
    public static func move(_ box: CGRect, among others: [CGRect], within reach: CGFloat) -> (by: CGSize, guides: [Guide]) {
        let x = shift(box, others, reach, turned: false), y = shift(box, others, reach, turned: true)
        let by = CGSize(width: x ?? 0, height: y ?? 0), now = box.offsetBy(dx: by.width, dy: by.height)
        return (by, (x == nil ? [] : guides(now, others, turned: false)) + (y == nil ? [] : guides(now, others, turned: true)))
    }

    /// Of one edge that's pulled: how far to the nearest edge or middle.
    public static func edge(_ at: CGFloat, isUpright: Bool, among others: [CGRect], within reach: CGFloat) -> CGFloat? {
        nearest(others.flatMap { stops(flip($0, !isUpright)) }.map { $0 - at }, reach)
    }

    /// The lines for a box where it is now, at only the edges that were pulled.
    public static func lines(_ box: CGRect, xs: [CGFloat], ys: [CGFloat], among others: [CGRect]) -> [Guide] {
        aligned(box, others, turned: false).filter { g in xs.contains { abs($0 - g.at) < 0.1 } } + aligned(box, others, turned: true).filter { g in ys.contains { abs($0 - g.at) < 0.1 } }
    }

    // MARK: One direction; the other is the same with x and y swapped

    private static func flip(_ r: CGRect, _ turned: Bool) -> CGRect { turned ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) : r }
    private static func stops(_ r: CGRect) -> [CGFloat] { [r.minX, r.midX, r.maxX] }
    private static func nearest(_ all: [CGFloat], _ reach: CGFloat) -> CGFloat? { all.filter { abs($0) <= reach }.min { abs($0) < abs($1) } }

    private static func shift(_ box: CGRect, _ others: [CGRect], _ reach: CGFloat, turned: Bool) -> CGFloat? {
        let b = flip(box, turned), all = others.map { flip($0, turned) }
        let lined = nearest(all.flatMap { o in stops(o).flatMap { s in stops(b).map { s - $0 } } }, reach)
        let spaced = nearest(places(b, all).map { $0 - b.minX }, reach)
        // Lined up is the stronger of the two.
        guard let lined else { return spaced }
        guard let spaced else { return lined }
        return abs(spaced) < abs(lined) - 1 ? spaced : lined
    }

    /// Those in the same row, from left to right.
    private static func row(_ b: CGRect, _ all: [CGRect]) -> [CGRect] { all.filter { $0.minY < b.maxY && $0.maxY > b.minY }.sorted { $0.minX < $1.minX } }

    /// Where its left side would be with equal gaps: between its neighbours, or as far from one as that is from the next.
    private static func places(_ b: CGRect, _ all: [CGRect]) -> [CGFloat] {
        let row = row(b, all), left = row.filter { $0.midX < b.midX && $0.maxX <= b.midX }, right = row.filter { $0.midX > b.midX && $0.minX >= b.midX }
        var out: [CGFloat] = []
        let l = left.max { $0.maxX < $1.maxX }, r = right.min { $0.minX < $1.minX }
        if let l, let r, r.minX - l.maxX > b.width { out.append((l.maxX + r.minX - b.width) / 2) }
        if let l, let far = left.filter({ $0.maxX < l.minX }).max(by: { $0.maxX < $1.maxX }) { out.append(l.maxX + l.minX - far.maxX) }
        if let r, let far = right.filter({ $0.minX > r.maxX }).min(by: { $0.minX < $1.minX }) { out.append(r.minX - (far.minX - r.maxX) - b.width) }
        return out
    }

    private static func guides(_ box: CGRect, _ others: [CGRect], turned: Bool) -> [Guide] {
        let b = flip(box, turned), all = others.map { flip($0, turned) }
        var out = aligned(box, others, turned: turned)
        guard places(b, all).contains(where: { abs($0 - b.minX) < 0.1 }) else { return out }
        // Every gap next to it, and next to those, that's as wide.
        let row = (row(b, all) + [b]).sorted { $0.minX < $1.minX }
        guard let me = row.firstIndex(of: b) else { return out }
        let gaps = zip(row, row.dropFirst()).map { ($0, $1, $1.minX - $0.maxX) }
        let mine = [me - 1, me].filter(gaps.indices.contains).map { gaps[$0].2 }
        for (l, r, g) in gaps[max(0, me - 2)..<min(gaps.count, me + 2)] where g > 1 && mine.contains(where: { abs($0 - g) < 0.5 }) && gaps.filter({ abs($0.2 - g) < 0.5 }).count > 1 {
            out.append(Guide(isUpright: turned, at: (max(l.minY, r.minY) + min(l.maxY, r.maxY)) / 2, from: l.maxX, to: r.minX, gap: g))
        }
        return out
    }

    private static func aligned(_ box: CGRect, _ others: [CGRect], turned: Bool) -> [Guide] {
        let b = flip(box, turned), all = others.map { flip($0, turned) }
        return stops(b).compactMap { s in
            let on = all.filter { o in stops(o).contains { abs($0 - s) < 0.1 } }
            guard !on.isEmpty else { return nil }
            let r = on.reduce(b) { $0.union($1) }
            return Guide(isUpright: !turned, at: s, from: r.minY, to: r.maxY)
        }
    }
}
