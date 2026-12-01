import Foundation
import Testing
import Suggest
@testable import BrowserCore

@MainActor @Suite struct RemoteChangeSupportTests {
    func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

    @Test func pendingPagesGoIntoTheSavedSnapshotOnly() {
        let tab = BrowserTab(id: id(1), url: URL(string: "https://old.example"), title: "Old")
        tab.interactionState = Data([1])
        let space = Space(id: id(10), name: "Home", today: [tab])
        let snap = BrowserSnapshot(spaces: [space.record], selectedSpaceID: id(10), favorites: [], archive: [],
                                   settings: nil, saved: nil)
        let page = SnapshotMerge.Page(url: URL(string: "https://new.example")!, title: "New")
        let saved = snap.withPendingPages([id(1): page])
        #expect(saved.spaces[0].today[0].url == page.url && saved.spaces[0].today[0].title == "New")
        #expect(saved.spaces[0].today[0].interactionState == nil)
        #expect(tab.url == URL(string: "https://old.example"))
        tab.takePage(page)
        #expect(tab.url == page.url && tab.title == "New" && tab.interactionState == nil)
    }

    @Test func aPageLoadingARemoteAddressKeepsNoStateUntilItCommits() {
        var loads = RemoteLoadsInFlight()
        #expect(loads.mayKeepPageState(of: id(1)))
        loads.started(id(1))
        #expect(!loads.mayKeepPageState(of: id(1)) && loads.mayKeepPageState(of: id(2)))
        loads.ended(id(1))
        #expect(loads.mayKeepPageState(of: id(1)))
    }

    @Test func aTabInACallThatAnotherDeviceRemovedIsPutBack() {
        let call = BrowserTab(id: id(1), url: URL(string: "https://meet.example/abc"), title: "Meet")
        call.call = TabCall(camera: true, microphone: true)
        let other = BrowserTab(id: id(2), url: URL(string: "https://other.example"))
        let quiet = BrowserTab(id: id(3), url: URL(string: "https://quiet.example"))
        let space = Space(id: id(10), name: "Home", today: [other, call, quiet])
        let places = CallTabKeeper.places(in: [space], isInCall: { $0.call != nil })
        #expect(places.map(\.tab.id) == [id(1)])
        // Another device archived the call tab and closed the quiet one.
        space.today = [other]
        var archive = [call]
        let kept = CallTabKeeper.keep(places, removedOpenTabIDs: [id(1), id(3)], spaces: [space], archive: &archive)
        #expect(kept == [id(1)])
        #expect(space.today.map(\.id) == [id(2), id(1)])
        #expect(archive.isEmpty)
    }
}
