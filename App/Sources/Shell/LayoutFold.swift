import SwiftUI

/// The shape of an iPhone Duo part way through folding, in the real device's proportions: two solid halves,
/// 5.2 mm thick, with a metal spine that shows beside the screen once it's shut.
///
/// The right half lies flat facing you. The left one swings over it on the hinge, coming towards you, so it
/// looks bigger as it stands up. Points are the inner display's, measured from the middle of the hinge.
struct LayoutFold: Equatable {
    static let half: CGFloat = 490.5, height: CGFloat = 699
    static let thickness: CGFloat = 31
    /// The hinge turns just in front of the glass, which leaves the sliver of air between the shut halves.
    static let axis: CGFloat = 2.7
    static let eye: CGFloat = 2800
    static let spine: CGFloat = 11.5

    /// 0 open flat, pi shut.
    let angle: Double
    /// The middle of the hinge, in the view.
    let hinge: CGPoint
    let k: CGFloat

    enum Face { case inside, cover }

    var isFlat: Bool { angle < 0.0005 }
    var isShut: Bool { angle > .pi - 0.0005 }
    var cosine: CGFloat { cos(angle) }
    var sine: CGFloat { max(0, sin(angle)) }

    /// A point on the swinging half: how far out from the hinge, how far down, and how deep from the inner glass.
    func point(_ out: CGFloat, _ down: CGFloat, depth: CGFloat) -> CGPoint {
        let m = depth - Self.axis
        return project(x: -out * cosine + m * sine, y: down, z: Self.axis + out * sine + m * cosine)
    }

    /// Depth is measured from the inner glass, and is negative towards the cover.
    static func depth(_ face: Face) -> CGFloat { face == .inside ? 0 : -thickness }

    private func project(x: CGFloat, y: CGFloat, z: CGFloat) -> CGPoint {
        let q = Self.eye / (Self.eye - z)
        return CGPoint(x: hinge.x + x * q * k, y: hinge.y + y * q * k)
    }

    func isVisible(_ face: Face) -> Bool {
        let d = Self.depth(face)
        let a = point(0, -300, depth: d), b = point(Self.half, -300, depth: d), c = point(Self.half, 300, depth: d)
        let turn = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        return face == .inside ? turn < 0 : turn > 0
    }

    /// Something drawn on one face of the swinging half.
    func path(_ outline: [CGPoint], on face: Face) -> Path {
        let depth = Self.depth(face)
        return Path { $0.addLines(outline.map { point($0.x, $0.y, depth: depth) }); $0.closeSubpath() }
    }

    /// The same for the inner glass, which is one sheet that bends: its hinge side reaches `past` the still half's edge.
    func bent(_ outline: [CGPoint], past: CGFloat) -> Path {
        Path {
            $0.addLines(outline.map { $0.x < 0.5 ? CGPoint(x: hinge.x + past, y: hinge.y + $0.y * k) : point($0.x, $0.y, depth: 0) })
            $0.closeSubpath()
        }
    }

    /// The frame's side, all the way round the swinging half, or a band of it. `top` and `bottom` are shares of the
    /// thickness, from the inner glass to the cover.
    func side(from top: CGFloat = 0, to bottom: CGFloat = 1) -> Path {
        let edge = Self.body.outline
        let front = edge.map { point($0.x, $0.y, depth: -Self.thickness * top) }
        let back = edge.map { point($0.x, $0.y, depth: -Self.thickness * bottom) }
        return Path { path in
            // All wound the same way, so they join up instead of cutting holes in each other.
            func add(_ points: [CGPoint]) {
                let area = zip(points, points.dropFirst() + points.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }
                path.addLines(area < 0 ? points.reversed() : points)
                path.closeSubpath()
            }
            for i in edge.indices {
                let j = (i + 1) % edge.count
                add([front[i], front[j], back[j], back[i]])
            }
        }
    }

    /// The hinge's metal spine, bulging out between the two backs. Hidden until the Duo is past half shut.
    var spinePath: Path {
        let m = -Self.thickness - Self.axis
        let still = CGPoint(x: 0, y: -Self.thickness), moving = CGPoint(x: m * sine, y: Self.axis + m * cosine)
        let dx = moving.x - still.x, dz = moving.y - still.y, length = max(1, hypot(dx, dz))
        var left = CGFloat.infinity
        for i in 0...10 {
            let u = CGFloat(i) / 10, bulge = Self.spine * sqrt(max(0, 1 - pow(2 * u - 1, 2)))
            left = min(left, project(x: still.x + dx * u - dz / length * bulge, y: 0, z: still.y + dz * u + dx / length * bulge).x)
        }
        let tall = (Self.height - 14) * k
        return RoundedRectangle(cornerRadius: 8 * k, style: .continuous)
            .path(in: CGRect(x: left, y: hinge.y - tall / 2, width: hinge.x + 12 * k - left, height: tall))
    }

    // MARK: Parts, drawn from the hinge outwards

    /// A part's shape, and its outline as points, which is worked out once.
    struct Part {
        let shape: Path
        let outline: [CGPoint]
        init(_ shape: Path) { self.shape = shape; outline = shape.corners }
    }

    static let body = part(from: 0, to: half, inset: 0, hingeCorner: 5, freeCorner: 70)
    static let insideGlass = part(from: 0, to: half - 5, inset: 5, hingeCorner: 0, freeCorner: 65)
    static let insideScreen = part(from: 0, to: 475.5, inset: 15, hingeCorner: 0, freeCorner: 55)
    /// The still side's screen while it's open, a hair past the hinge so no line shows between the halves.
    static let insideScreenPastHinge = part(from: -2.5, to: 475.5, inset: 15, hingeCorner: 0, freeCorner: 55)
    /// Both sides' screens as one, for when it's flat.
    static let flatScreen = Part(RoundedRectangle(cornerRadius: 55, style: .continuous).path(in: CGRect(x: -475.5, y: -334.5, width: 951, height: 669)))
    static let coverGlass = part(from: 5.5, to: half - 5.5, inset: 5.5, hingeCorner: 13, freeCorner: 64.5)
    static let coverScreen = part(from: 13.7, to: 479.7, inset: 10.5, hingeCorner: 8, freeCorner: 59)
    static let camera = Part(Path(ellipseIn: CGRect(x: 13.7 + 418 - 18.5, y: -339 + 47 - 18.5, width: 37, height: 37)))
    static let topCap = Part(Path(CGRect(x: 0, y: -height / 2 + 6, width: 33, height: 8.5)))
    static let bottomCap = Part(Path(CGRect(x: 0, y: height / 2 - 14.5, width: 33, height: 8.5)))

    private static func part(from: CGFloat, to: CGFloat, inset: CGFloat, hingeCorner: CGFloat, freeCorner: CGFloat) -> Part {
        Part(UnevenRoundedRectangle(topLeadingRadius: hingeCorner, bottomLeadingRadius: hingeCorner,
                               bottomTrailingRadius: freeCorner, topTrailingRadius: freeCorner, style: .continuous)
            .path(in: CGRect(x: from, y: -height / 2 + inset, width: to - from, height: height - inset * 2)))
    }

    /// The same part on the half that stays put.
    func still(_ part: Part) -> Path {
        part.shape.applying(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: hinge.x, ty: hinge.y))
    }
}

private extension Path {
    /// The outline as points close enough together to look round.
    var corners: [CGPoint] {
        var points: [CGPoint] = []
        func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
        forEach { element in
            switch element {
            case .move(let to), .line(let to):
                points.append(to)
            case .quadCurve(let to, let c):
                let from = points.last ?? to
                for i in 1...8 { let t = CGFloat(i) / 8; points.append(mix(mix(from, c, t), mix(c, to, t), t)) }
            case .curve(let to, let c1, let c2):
                let from = points.last ?? to
                for i in 1...8 {
                    let t = CGFloat(i) / 8, a = mix(from, c1, t), b = mix(c1, c2, t), c = mix(c2, to, t)
                    points.append(mix(mix(a, b, t), mix(b, c, t), t))
                }
            case .closeSubpath:
                break
            }
        }
        return points
    }
}

/// A path worked out already, in the view's own coordinates.
struct FixedShape: Shape {
    let path: Path
    init(_ path: Path) { self.path = path }
    func path(in rect: CGRect) -> Path { path }
}
