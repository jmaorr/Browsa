import Testing
import Foundation
@testable import BrowserCore

@Suite struct PageWatchTests {
    let now = Date(timeIntervalSince1970: 1_000_000)
    func watch(_ c: PageWatch.Condition) -> PageWatch {
        PageWatch(url: URL(string: "https://example.com")!, title: "Example", spaceID: UUID(), condition: c, everyMinutes: 60)
    }

    @Test func changesTellsWhatIsNewAndNotTheFirstLook() {
        var w = watch(.changes)
        #expect(w.look("Doors open at 8", at: now) == nil)
        #expect(w.look("Doors  open\n at 8", at: now) == nil)
        #expect(w.look("Doors open at 9", at: now) == "Now: 9")
        #expect(w.look("Doors open", at: now) == "Gone: at 9")
        #expect(w.look("Doors open", at: now) == nil)
    }

    @Test func wordsTellOnceUntilTheyGoAndComeBack() {
        var w = watch(.appears("on sale"))
        #expect(w.look("Tickets soon", at: now) == nil)
        #expect(w.look("Tickets ON SALE now", at: now) != nil)
        #expect(w.look("Tickets on sale now", at: now) == nil)
        #expect(w.look("Tickets soon", at: now) == nil)
        #expect(w.look("on sale", at: now) != nil)
    }

    @Test func alreadyTrueAtTheStartSaysNothing() {
        var w = watch(.disappears("Sold out"))
        #expect(w.look("In stock", at: now) == nil)
        #expect(w.look("In stock today", at: now) == nil)
    }

    @Test func aPriceDropTellsOnce() {
        var w = watch(.atMost(50))
        #expect(w.look("€ 79,95", at: now) == nil)
        #expect(w.look("€ 49,95", at: now) == "It’s now \(PageWatch.show(49.95)).")
        #expect(w.look("€ 45,00", at: now) == nil)
        #expect(w.look("no price", at: now) == nil)
        #expect(w.problem != nil)
    }

    @Test func numbersInTheUsualWaysOfWritingThem() {
        #expect(PageWatch.firstNumber(in: "€ 1.299,00") == 1299)
        #expect(PageWatch.firstNumber(in: "$1,299.50") == 1299.5)
        #expect(PageWatch.firstNumber(in: "1 299 kr") == 1299)
        #expect(PageWatch.firstNumber(in: "12,000 left") == 12000)
        #expect(PageWatch.firstNumber(in: "49.") == 49)
        #expect(PageWatch.firstNumber(in: "3 45 items") == 3)
        #expect(PageWatch.firstNumber(in: "none") == nil)
    }

    @Test func anUnansweredQuestionChangesNothing() {
        var w = watch(.asked("Are tickets on sale?"))
        #expect(w.look("a", answer: false, at: now) == nil)
        #expect(w.look("b", answer: nil, at: now) == nil)
        #expect(w.look("c", answer: true, at: now) == "Are tickets on sale?")
        #expect(w.look("d", answer: true, at: now) == nil)
    }

    @Test func failuresSlowItDownAndASuccessResets() {
        var w = watch(.changes)
        #expect(w.isDue(at: now))
        w.failed("offline", at: now)
        #expect(!w.isDue(at: now.addingTimeInterval(3700)))
        #expect(w.isDue(at: now.addingTimeInterval(7200)))
        for _ in 0..<20 { w.failed("offline", at: now) }
        #expect(w.isDue(at: now.addingTimeInterval(86_400)))
        _ = w.look("x", at: now)
        #expect(w.failures == 0 && w.problem == nil)
        w.isOn = false
        #expect(!w.isDue(at: now.addingTimeInterval(1e6)))
    }
}
