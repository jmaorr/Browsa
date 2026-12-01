import Foundation
import BrowserCore
import Suggest
@testable import Sync

/// Builders for test snapshots. `BrowserTab` and `Space` are main-actor classes; their `record`s are the
/// snapshot's plain values.
@MainActor
enum Fx {
    static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))! }

    static func tab(_ n: Int, _ url: String? = nil, title: String? = nil, pinned: Bool = false, at: Double = 1_764_460_800,
                    favourite: Int? = nil, state: Data? = nil, window: Int? = nil) -> TabRecord {
        let t = BrowserTab(id: id(n), url: URL(string: url ?? "https://site\(n).example/"), title: title ?? "Tab \(n)",
                           isPinned: pinned, lastActive: Date(timeIntervalSince1970: at), interactionState: state)
        t.favoriteID = favourite.map(id)
        var r = t.record
        r.windowKey = window.map(id)
        return r
    }

    static func space(_ n: Int, _ name: String, pinned: [TabRecord] = [], today: [TabRecord] = [],
                      layout: [PinnedNode]? = nil, selected: Int? = nil, sidebar: Bool = true) -> SpaceRecord {
        var s = Space(id: id(n), name: name, symbol: "star", colorIndex: n % 5).record
        s.pinned = pinned
        s.today = today
        s.pinnedLayout = layout
        s.selectedTabID = selected.map(id)
        s.isSidebarOpen = sidebar
        return s
    }

    static func favourite(_ n: Int, _ url: String, order: Int, name: String? = nil) -> Favorite {
        Favorite(id: id(n), url: URL(string: url)!, title: "Fav \(n)", customName: name, order: order)
    }

    static func snapshot(spaces: [SpaceRecord], favourites: [Favorite] = [], archive: [TabRecord] = [],
                         settings: BrowserSettings? = BrowserSettings(), saved: [SavedSite]? = nil,
                         selected: Int? = nil) -> BrowserSnapshot {
        BrowserSnapshot(spaces: spaces, selectedSpaceID: selected.map(id), favorites: favourites, archive: archive,
                        settings: settings, saved: saved)
    }

    /// A Space with a folder holding a tab and a nested folder, a Live Folder, a localhost tab, Today tabs and a
    /// favourite tab; an Agent Space (excluded); an archive; favourites and a saved site.
    static func rich() -> BrowserSnapshot {
        let live = PinnedFolder(id: id(60), name: "Feed", children: [.tab(id(61))],
                                live: LiveSource(kind: .feed(url: URL(string: "https://feed.example/rss")!),
                                                 items: [LiveItem(key: "k", tabID: id(61), title: "Item", url: URL(string: "https://feed.example/1")!)]))
        let layout: [PinnedNode] = [
            .tab(id(10)),
            .folder(PinnedFolder(id: id(50), name: "Work", isOpen: false, children: [
                .tab(id(11)),
                .folder(PinnedFolder(id: id(51), name: "Inner", children: [.tab(id(12))])),
            ])),
            .folder(live),
            .tab(id(13)),
        ]
        let home = space(1, "Home",
                         pinned: [tab(10, pinned: true), tab(11, pinned: true), tab(12, pinned: true),
                                  tab(61, "https://feed.example/1", pinned: true), tab(13, "http://localhost:3000/", pinned: true)],
                         today: [tab(20, state: Data([1, 2])), tab(21, favourite: 70, window: 99), tab(22, "browsa://settings"), tab(23)],
                         layout: layout, selected: 20)
        let work = space(2, "Work", today: [tab(30)])
        let agent = space(3, "Agent", today: [tab(40)])
        var settings = BrowserSettings()
        settings.searchEngine = .duckDuckGo
        settings.allowLocalCertificateErrors = true
        settings.externalLinksSpaceID = id(2)
        return snapshot(spaces: [home, work, agent],
                        favourites: [favourite(70, "https://github.com", order: 0), favourite(71, "https://news.example", order: 1, name: "News")],
                        archive: [tab(80, at: 1_764_400_000), tab(81, at: 1_764_300_000)],
                        settings: settings,
                        saved: [SavedSite(id: id(90), url: URL(string: "https://read.example")!, title: "Read",
                                          savedAt: Date(timeIntervalSince1970: 1_764_000_000))],
                        selected: 1)
    }

    static let agentExcluded = SyncExclusions(spaceIDs: [id(3)])

    static func key(_ kind: RecordKind, _ n: Int) -> RecordKey { RecordKey(kind, id(n).uuidString) }
}

extension SyncDiff.Outcome {
    var changes: [LocalChange] { if case .changes(let c) = self { c } else { [] } }
}
