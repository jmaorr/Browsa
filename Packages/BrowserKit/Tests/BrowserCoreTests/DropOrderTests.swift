import Foundation
import Testing
@testable import BrowserCore

@Suite struct DropOrderTests {
    let ids = (0..<4).map { _ in UUID() }

    @Test func movingBackLandsBeforeTheTarget() {
        #expect(DropOrder.place(for: ids[3], droppedOn: ids[1], in: ids) == .before(ids[1]))
        #expect(DropOrder.place(for: ids[1], droppedOn: ids[0], in: ids) == .before(ids[0]))
    }

    @Test func movingOnLandsAfterTheTarget() {
        #expect(DropOrder.place(for: ids[0], droppedOn: ids[1], in: ids) == .before(ids[2]))
        #expect(DropOrder.place(for: ids[0], droppedOn: ids[3], in: ids) == .end)
    }

    @Test func nothingMovesOntoItselfOrFromElsewhere() {
        #expect(DropOrder.place(for: ids[2], droppedOn: ids[2], in: ids) == nil)
        #expect(DropOrder.place(for: UUID(), droppedOn: ids[2], in: ids) == nil)
    }
}
