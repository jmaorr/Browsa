import BrowserCore
import Testing

struct ThreeWayTests {
    struct Thing: Identifiable, Equatable { let id: Int; var text: String; init(_ id: Int, _ t: String = "") { self.id = id; text = t } }
    let base = [Thing(1, "a"), Thing(2, "b"), Thing(3, "c")]

    @Test func whatEachSideDidIsKept() {
        let mine = [Thing(1, "A"), Thing(2, "b"), Thing(3, "c"), Thing(4, "mine")], theirs = [Thing(1, "a"), Thing(3, "C"), Thing(5, "theirs")]
        let new = ThreeWay.list(base: base, mine: mine, theirs: theirs)
        #expect(Set(new.map { "\($0.id)\($0.text)" }) == ["1A", "3C", "4mine", "5theirs"])
    }

    @Test func somethingTakenAwayThereButChangedHereStays() {
        #expect(ThreeWay.list(base: base, mine: [Thing(1, "a"), Thing(2, "new"), Thing(3, "c")], theirs: [Thing(1, "a"), Thing(3, "c")]).map(\.text) == ["a", "new", "c"])
    }

    @Test func withoutALastTimeNothingIsTakenAway() {
        #expect(Set(ThreeWay.list(base: [], mine: [Thing(1), Thing(2)], theirs: [Thing(2), Thing(3)]).map(\.id)) == [1, 2, 3])
        #expect(ThreeWay.list(base: [], mine: [], theirs: base) == base)
        #expect(ThreeWay.list(base: [], mine: base, theirs: []) == base)
    }

    @Test func bothChangedTheSameThing() {
        #expect(ThreeWay.list(base: [Thing(1, "a")], mine: [Thing(1, "mine")], theirs: [Thing(1, "theirs")]) == [Thing(1, "mine")])
    }

    @Test func theOrderOfWhoeverChangedIt() {
        let other = [base[2], base[0], base[1]]
        #expect(ThreeWay.list(base: base, mine: other, theirs: base) == other)
        #expect(ThreeWay.list(base: base, mine: base, theirs: other) == other)
        #expect(ThreeWay.list(base: base, mine: [base[0], Thing(9), base[1], base[2]], theirs: base).map(\.id) == [1, 9, 2, 3])
    }

    @Test func nothingNewChangesNothing() { #expect(ThreeWay.list(base: base, mine: base, theirs: base) == base) }
}
