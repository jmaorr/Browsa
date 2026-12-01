import Foundation
import Testing
import Suggest
@testable import BrowserCore

@MainActor @Suite struct SnapshotMergeTests {
    func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

    /// Live state: Home (pinned 10 in folder 50, Today 20 and 21), Work (Today 30), Private (Today 90), archive 80.
    func live() -> (spaces: [Space], archive: [BrowserTab]) {
        let t10 = BrowserTab(id: id(10), url: URL(string: "https://ten.example"), title: "Ten", isPinned: true)
        let t20 = BrowserTab(id: id(20), url: URL(string: "https://twenty.example"), title: "Twenty")
        let t21 = BrowserTab(id: id(21), url: URL(string: "https://twentyone.example"), title: "21")
        let t30 = BrowserTab(id: id(30), url: URL(string: "https://thirty.example"), title: "Thirty")
        let t90 = BrowserTab(id: id(90), url: URL(string: "https://private.example"), isPrivate: true)
        let home = Space(id: id(1), name: "Home", pinned: [t10], today: [t20, t21], selectedTabID: id(20))
        home.pinnedLayout = [.folder(PinnedFolder(id: id(50), name: "F", isOpen: false, children: [.tab(id(10))]))]
        let work = Space(id: id(2), name: "Work", today: [t30])
        let priv = Space(id: id(3), name: "Private", today: [t90], isPrivate: true)
        let a80 = BrowserTab(id: id(80), url: URL(string: "https://old.example"))
        return ([home, work, priv], [a80])
    }

    /// The live state as a snapshot, which a test then edits the way sync would.
    func snapshot(_ spaces: [Space], _ archive: [BrowserTab]) -> BrowserSnapshot {
        BrowserSnapshot(spaces: spaces.filter { !$0.isPrivate }.map(\.record), selectedSpaceID: id(1), favorites: [],
                        archive: archive.map(\.record), settings: BrowserSettings(), saved: [])
    }

    @Test func objectsThatStillExistKeepTheirIdentityAndLiveState() {
        var (spaces, archive) = live()
        let t20 = spaces[0].today[0]
        t20.openerID = id(21)
        t20.isLoading = true
        t20.windowKey = id(99)
        t20.interactionState = Data([9])
        let home = spaces[0]
        var snap = snapshot(spaces, archive)
        snap.spaces[0].name = "House"
        snap.spaces[0].today[0].customTitle = "Mine"
        snap.spaces[0].today[0].interactionState = Data([1])   // older than the live one: never copied back
        snap.spaces[0].today[0].windowKey = nil
        snap.spaces[0].selectedTabID = nil
        var favourites: [Favorite] = [], saved: [SavedSite] = [], settings = BrowserSettings()
        let result = SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &favourites, saved: &saved, settings: &settings)
        #expect(spaces[0] === home && spaces[0].today[0] === t20)
        #expect(home.name == "House" && t20.customTitle == "Mine")
        #expect(t20.openerID == id(21) && t20.isLoading && t20.windowKey == id(99) && t20.interactionState == Data([9]))
        #expect(home.selectedTabID == id(20))
        #expect(PinnedOutline.folder(id(50), in: home.pinnedLayout)?.isOpen == false)
        #expect(result.addedTabIDs.isEmpty && result.removedTabIDs.isEmpty && result.movedTabIDs.isEmpty)
        // The Private Space is untouched and stays last.
        #expect(spaces.map(\.id) == [id(1), id(2), id(3)] && spaces[2].today.map(\.id) == [id(90)])
    }

    @Test func aRemotePageMovesTheAddressAndClearsTheRestoreStateOnly() {
        var (spaces, archive) = live()
        let t21 = spaces[0].today[1]
        t21.interactionState = Data([7])
        t21.openerID = id(20)
        var snap = snapshot(spaces, archive)
        snap.spaces[0].today[1].url = URL(string: "https://elsewhere.example")
        snap.spaces[0].today[1].title = "Elsewhere"
        var f: [Favorite] = [], s: [SavedSite] = [], st = BrowserSettings()
        let result = SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &f, saved: &s, settings: &st,
                                         remotePages: [id(21)])
        #expect(t21.url == URL(string: "https://elsewhere.example") && t21.title == "Elsewhere")
        #expect(t21.interactionState == nil && t21.openerID == id(20))
        #expect(result.remotePageTabIDs == [id(21)])
        // Without the remote-page flag the address isn't touched.
        var (spaces2, archive2) = live()
        let other = spaces2[0].today[1]
        _ = SnapshotMerge.apply(snap, to: &spaces2, archive: &archive2, favorites: &f, saved: &s, settings: &st)
        #expect(other.url == URL(string: "https://twentyone.example"))
    }

    @Test func aRemotePageForALivePageWaitsAndTheTabKeepsDescribingItsPage() {
        var (spaces, archive) = live()
        let t20 = spaces[0].today[0], t21 = spaces[0].today[1]
        t20.interactionState = Data([7])
        t21.interactionState = Data([8])
        var snap = snapshot(spaces, archive)
        snap.spaces[0].today[0].url = URL(string: "https://bank.example")
        snap.spaces[0].today[0].title = "Bank"
        snap.spaces[0].today[1].url = URL(string: "https://news.example")
        snap.spaces[0].today[1].title = "News"
        var f: [Favorite] = [], s: [SavedSite] = [], st = BrowserSettings()
        // Tab 20's page is alive; tab 21 has none.
        let result = SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &f, saved: &s, settings: &st,
                                         remotePages: [id(20), id(21)], livePages: [id(20)])
        #expect(t20.url == URL(string: "https://twenty.example") && t20.title == "Twenty" && t20.interactionState == Data([7]))
        #expect(result.deferredPages == [id(20): .init(url: URL(string: "https://bank.example")!, title: "Bank")])
        #expect(t21.url == URL(string: "https://news.example") && t21.title == "News" && t21.interactionState == nil)
        #expect(result.remotePageTabIDs == [id(20), id(21)])
    }

    @Test func movesBetweenSectionsFoldersSpacesAndTheArchive() {
        var (spaces, archive) = live()
        let t20 = spaces[0].today[0], t30 = spaces[1].today[0], t10 = spaces[0].pinned[0]
        var snap = snapshot(spaces, archive)
        // 20 goes to Work's Today, 30 is pinned in Home's folder, 10 goes to the archive.
        let r20 = snap.spaces[0].today.removeFirst()
        snap.spaces[1].today = [r20]
        var r30 = t30.record
        r30.isPinned = true
        snap.spaces[0].pinned = [r30]
        snap.spaces[0].pinnedLayout = [.folder(PinnedFolder(id: id(50), name: "F", isOpen: false, children: [.tab(id(30))]))]
        var r10 = t10.record
        r10.isPinned = false
        snap.archive.insert(r10, at: 0)
        var f: [Favorite] = [], s: [SavedSite] = [], st = BrowserSettings()
        let result = SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &f, saved: &s, settings: &st)
        #expect(spaces[1].today.first === t20)
        #expect(spaces[0].pinned.first === t30 && t30.isPinned)
        #expect(PinnedOutline.path(of: id(30), in: spaces[0].pinnedLayout) == [id(50)])
        #expect(archive.first === t10 && !t10.isPinned)
        #expect(result.movedTabIDs == [id(10), id(20), id(30)])
        #expect(result.removedOpenTabIDs == [id(10)])
    }

    @Test func additionsAndRemovals() {
        var (spaces, archive) = live()
        var snap = snapshot(spaces, archive)
        snap.spaces[0].today.removeLast()                                       // 21 deleted
        snap.spaces.remove(at: 1)                                               // Work and 30 deleted
        var newSpace = Space(id: id(4), name: "New").record
        newSpace.today = [BrowserTab(id: id(40), url: URL(string: "https://new.example")).record]
        snap.spaces.append(newSpace)
        snap.archive = []
        snap.favorites = [Favorite(id: id(70), url: URL(string: "https://fav.example")!, title: "Fav", order: 0)]
        var settingsIn = BrowserSettings()
        settingsIn.archiveAfterHours = 48
        snap.settings = settingsIn
        var f: [Favorite] = [], s: [SavedSite] = [], st = BrowserSettings()
        st.allowLocalCertificateErrors = true
        let result = SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &f, saved: &s, settings: &st)
        #expect(spaces.map(\.id) == [id(1), id(4), id(3)])
        #expect(spaces[1].today.first?.url == URL(string: "https://new.example"))
        #expect(result.addedTabIDs == [id(40)] && result.addedSpaceIDs == [id(4)])
        #expect(result.removedTabIDs == [id(21), id(30), id(80)] && result.removedSpaceIDs == [id(2)])
        #expect(result.removedOpenTabIDs == [id(21), id(30)])
        #expect(f.map(\.id) == [id(70)] && archive.isEmpty)
        #expect(st.archiveAfterHours == 48)
        #expect(st.allowLocalCertificateErrors)   // per device: not taken from the snapshot
    }
}
