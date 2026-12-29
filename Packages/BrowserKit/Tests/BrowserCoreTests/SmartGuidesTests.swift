import BrowserCore
import CoreGraphics
import Testing

struct SmartGuidesTests {
    let a = CGRect(x: 0, y: 0, width: 100, height: 50)

    @Test func itsSideCatchesOnAnother() {
        let r = SmartGuides.move(CGRect(x: 4, y: 200, width: 60, height: 50), among: [a], within: 6)
        #expect(r.by == CGSize(width: -4, height: 0))
        #expect(r.guides == [.init(isUpright: true, at: 0, from: 0, to: 250)])
    }

    @Test func itsMiddleToo() {
        let r = SmartGuides.move(CGRect(x: 18, y: 200, width: 60, height: 50), among: [a], within: 6)
        #expect(r.by.width == 2)
        #expect(r.guides.map(\.at) == [50])
    }

    @Test func farAwayItIsLeftAlone() {
        let r = SmartGuides.move(CGRect(x: 312, y: 217, width: 60, height: 41), among: [a], within: 6)
        #expect(r.by == .zero && r.guides.isEmpty)
    }

    @Test func theSameRoomOnBothSides() {
        let right = CGRect(x: 300, y: 0, width: 100, height: 50)
        let r = SmartGuides.move(CGRect(x: 173, y: 11, width: 60, height: 33), among: [a, right], within: 5)
        #expect(r.by.width == -3)
        #expect(r.guides.filter { $0.gap == 70 }.count == 2)
    }

    @Test func asFarAsTheOnesBefore() {
        let second = CGRect(x: 140, y: 0, width: 100, height: 50)
        let r = SmartGuides.move(CGRect(x: 283, y: 11, width: 60, height: 33), among: [a, second], within: 5)
        #expect(r.by.width == -3)
        #expect(r.guides.filter { $0.gap == 40 }.count == 2)
    }

    @Test func fromTopToBottomIsTheSame() {
        let r = SmartGuides.move(CGRect(x: 200, y: 4, width: 50, height: 60), among: [a], within: 6)
        #expect(r.by.height == -4)
        #expect(r.guides == [.init(isUpright: false, at: 0, from: 0, to: 250)])
    }

    @Test func anEdgeThatIsPulled() {
        #expect(SmartGuides.edge(97, isUpright: true, among: [a], within: 6) == 3)
        #expect(SmartGuides.edge(47, isUpright: false, among: [a], within: 6) == 3)
        #expect(SmartGuides.edge(80, isUpright: true, among: [a], within: 6) == nil)
        let g = SmartGuides.lines(CGRect(x: 30, y: 100, width: 70, height: 20), xs: [100], ys: [], among: [a])
        #expect(g == [.init(isUpright: true, at: 100, from: 0, to: 120)])
    }
}
