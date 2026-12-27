import BrowserCore
import Suggest
import SwiftUI

/// Tidy Tabs: one click sorts a Space's loose tabs into folders by site, or by topic with the Smart Folders plugin on.
/// Undo puts every tab back.
extension Browser {
    /// Today's tabs that aren't in a folder yet.
    func looseTabs(in space: Space) -> [BrowserTab] {
        guard !space.isPrivate else { return [] }
        return listedToday(in: space).filter { $0.todayFolderID == nil && $0.url != nil && !BuiltInPage.isOne($0.url) && !Welcome.isWelcome($0.url) }
    }

    func canTidyTabs(in space: Space) -> Bool { !isTidyingTabs && looseTabs(in: space).count >= 4 }

    func tidyTabs() {
        let space = currentSpace, tabs = looseTabs(in: space)
        guard !isTidyingTabs else { return }
        guard tabs.count >= 4 else { showToast(String(localized: "There are too few loose tabs to sort")); return }
        isTidyingTabs = true
        let byTopic = SmartFolders.shared.isReady
        if byTopic { showToast(String(localized: "Sorting \(tabs.count) tabs…")) }
        Task {
            defer { isTidyingTabs = false }
            var groups = await SmartFolders.shared.topics(of: tabs)
            if groups.isEmpty { groups = TabGroups.bySite(tabs.map { $0.url.map(URLNormalizer.displayHost) }).map { ($0.site, $0.indices) } }
            // Closed, moved or put in a folder while it was thinking: left alone.
            let loose = Set(looseTabs(in: space).map(\.id))
            var made: [UUID] = [], moved = 0
            withAnimation(Motion.snappy) {
                for g in groups {
                    let mine = g.indices.map { tabs[$0] }.filter { loose.contains($0.id) }
                    guard mine.count >= 2, let id = space.newTodayFolder(name: g.name, holding: mine.flatMap(rowTabs)) else { continue }
                    for t in mine { put(t, inTodayFolder: id, of: space) }
                    made.append(id); moved += mine.count
                }
            }
            guard !made.isEmpty else { showToast(String(localized: "These tabs have little in common, so they stay as they are")); return }
            scheduleSave()
            showToast(String(localized: "Sorted \(moved) tabs into \(made.count) folders"), actions: [ToastAction(title: String(localized: "Undo")) { [weak self] in
                guard let self else { return }
                withAnimation(Motion.snappy) { for id in made { self.library.removePinnedFolder(id, in: space) } }
                self.scheduleSave()
            }])
        }
    }
}
