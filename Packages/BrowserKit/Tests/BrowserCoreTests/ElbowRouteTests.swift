import BrowserCore
import CoreGraphics
import Testing

struct ElbowRouteTests {
    let a = CGRect(x: 0, y: 0, width: 100, height: 60), b = CGRect(x: 300, y: 0, width: 100, height: 60)

    @Test func straightWhenTheyFaceEachOther() {
        #expect(ElbowRoute.points(from: a, .right, to: b, .left) == [CGPoint(x: 105, y: 30), CGPoint(x: 295, y: 30)])
        #expect(ElbowRoute.points(from: a, nil, to: b, nil) == [CGPoint(x: 105, y: 30), CGPoint(x: 295, y: 30)])
    }

    /// Whatever the two sides: it begins and ends there, goes only across or up and down, and never over a box.
    @Test func roundTheBoxesFromEverySide() {
        for other in [b, CGRect(x: 60, y: 200, width: 100, height: 60), CGRect(x: -260, y: 90, width: 140, height: 40), CGRect(x: 30, y: -160, width: 60, height: 60)] {
            for s in ElbowRoute.Side.allCases {
                for t in ElbowRoute.Side.allCases {
                    let p = ElbowRoute.points(from: a, s, to: other, t)
                    #expect(p.first == s.middle(of: a, room: 5) && p.last == t.middle(of: other, room: 5))
                    #expect(p.count <= 7)
                    for (u, v) in zip(p, p.dropFirst()) {
                        #expect(abs(u.x - v.x) < 0.01 || abs(u.y - v.y) < 0.01)
                        let piece = CGRect(x: min(u.x, v.x), y: min(u.y, v.y), width: max(0.1, abs(u.x - v.x)), height: max(0.1, abs(u.y - v.y)))
                        #expect(!piece.intersects(a) && !piece.intersects(other), "\(s) to \(t): \(p)")
                    }
                }
            }
        }
    }

    @Test func aLoosePointHasNoRoomAroundIt() {
        #expect(ElbowRoute.points(from: a, .bottom, to: CGRect(x: 50, y: 200, width: 0, height: 0), nil).last == CGPoint(x: 50, y: 200))
    }

    @Test func whichSideAPointIsAt() {
        #expect(ElbowRoute.Side.of(CGPoint(x: 50, y: 30), in: a) == nil)
        #expect(ElbowRoute.Side.of(CGPoint(x: 50, y: 2), in: a) == .top)
        #expect(ElbowRoute.Side.of(CGPoint(x: 106, y: 30), in: a) == .right)
        #expect(ElbowRoute.Side.of(CGPoint(x: 52, y: 58), in: a) == .bottom)
        #expect(ElbowRoute.Side.of(CGPoint(x: 3, y: 34), in: a) == .left)
    }
}
