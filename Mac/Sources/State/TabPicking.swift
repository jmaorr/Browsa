import AppKit
import BrowserCore
import BrowserEngine
import Suggest
import SwiftUI

/// Picking several tabs in the sidebar (⌘-click adds one, ⇧-click everything in between), and what can be done to
/// them together. Also closed windows.
extension Browser {
    /// A click on a tab's row.
    func clickTab(_ tab: BrowserTab) {
        let keys = NSEvent.modifierFlags.intersection([.command, .shift])
        guard !keys.isEmpty else {
            if !pickedTabs.isEmpty { pickedTabs = [] }
            select(tab)
            return
        }
        withAnimation(Motion.snappy) {
            // The tab you're on is the first of them, as in Chrome and Safari.
            if pickedTabs.isEmpty, let current = currentTab, current.isPrivate == tab.isPrivate { pickedTabs = [current.id] }
            if keys.contains(.shift) {
                let rows = pickableTabs
                let from = rows.firstIndex { $0.id == (pickAnchor ?? currentTab?.id) }, to = rows.firstIndex { $0.id == tab.id }
                if let from, let to { pickedTabs.formUnion(rows[min(from, to)...max(from, to)].map(\.id)) } else { pickedTabs.insert(tab.id) }
            } else {
                if pickedTabs.contains(tab.id) { pickedTabs.remove(tab.id) } else { pickedTabs.insert(tab.id) }
                pickAnchor = tab.id
            }
            if pickedTabs.count < 2 { pickedTabs = [] }
        }
    }

    private var pickableTabs: [BrowserTab] {
        let space = currentSpace
        let pinned = Dictionary(space.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return pinnedRows(in: space).compactMap { pinned[$0.id] } + todayLines(in: space).compactMap { if case .tab(let t, _) = $0 { t } else { nil } }
    }

    /// The picked tabs, when `tab` is one of several.
    func picked(with tab: BrowserTab) -> [BrowserTab] {
        guard pickedTabs.count > 1, pickedTabs.contains(tab.id) else { return [] }
        let all = pickableTabs.filter { pickedTabs.contains($0.id) }
        return all.count > 1 ? all : []
    }

    /// A new Today folder of these tabs, named after what's in them.
    func newFolder(of tabs: [BrowserTab]) {
        guard let space = tabs.first.flatMap(space(containing:)), !space.isPrivate else { return }
        for t in tabs where t.isPinned { togglePinned(t) }
        guard let id = space.newTodayFolder(name: Self.folderName(tabs), holding: tabs.flatMap(rowTabs)) else { return }
        for t in tabs { put(t, inTodayFolder: id, of: space) }
        pickedTabs = []
        nameNewFolder(id, in: space)
        scheduleSave()
    }

    // MARK: Whole site

    func clearSiteData(of tab: BrowserTab) {
        guard let host = tab.url?.host() else { return }
        let profile = library.profile(for: tab)
        Task {
            // Nobody can clear docs.example.com alone: WebKit keeps all of example.com together, so the question names that.
            guard let site = await library.engine.websiteDataSite(for: profile, host: host) else {
                showToast(String(localized: "This site hasn’t stored anything"))
                return
            }
            askToClearData(of: site, host: host, profile: profile)
        }
    }

    private func askToClearData(of site: String, host: String, profile: BrowsingProfile) {
        guard let window = nsWindow else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Clear cookies and data for \(site)?")
        alert.informativeText = host == site || host == "www." + site
            ? String(localized: "You’ll be signed out there, and it forgets what it saved in this Space’s profile. This can’t be undone.")
            : String(localized: "That’s everything on \(site), not only \(host). You’ll be signed out of all of it in this Space’s profile. This can’t be undone.")
        alert.addButton(withTitle: String(localized: "Clear"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn else { return }
            Task {
                await self.library.engine.clearWebsiteData(for: profile, host: host)
                // Its other open tabs too: they'd still look signed in.
                for tab in self.library.spaces.flatMap(\.allTabs) where self.library.profile(for: tab) == profile {
                    guard let other = tab.url?.host()?.lowercased(), other == site || other.hasSuffix("." + site) else { continue }
                    self.library.existingController(for: tab)?.page.reload()
                }
                self.showToast(String(localized: "Cleared the data of \(site)"))
            }
        }
    }
}

/// A window that was closed, with the tabs it had, to open again.
struct ClosedWindow {
    let tabIDs: [UUID]
    /// The Space each was in.
    let homes: [UUID: UUID]
    /// Its folders by Space, and which tab was in which.
    let folders: [UUID: [PinnedFolder]]
    let folderOf: [UUID: UUID]
    let splits: [SplitStore.Group]
    let spaceID: UUID
    let selected: UUID?
}

/// The menu for several picked tabs.
struct PickedTabsMenu: View {
    @Environment(Browser.self) private var browser
    let tabs: [BrowserTab]

    var body: some View {
        let space = tabs.first.flatMap(browser.space(containing:))
        if space?.isPrivate == false {
            Button("New Folder with \(tabs.count) Tabs", systemImage: "folder.badge.plus") { withAnimation(Motion.snappy) { browser.newFolder(of: tabs) } }
            if let folders = space?.todayFolders, let space, !folders.isEmpty {
                Menu("Add to Folder", systemImage: "folder") {
                    ForEach(folders) { f in
                        Button(f.name, systemImage: f.symbol ?? "folder") {
                            withAnimation(Motion.snappy) {
                                for t in tabs { if t.isPinned { browser.togglePinned(t) }; browser.put(t, inTodayFolder: f.id, of: space) }
                                browser.pickedTabs = []
                            }
                        }
                    }
                }
            }
            let allPinned = tabs.allSatisfy(\.isPinned)
            Button(allPinned ? String(localized: "Unpin Tabs") : String(localized: "Pin Tabs"), systemImage: allPinned ? "pin.slash" : "pin") {
                withAnimation(Motion.snappy) { for t in tabs where t.isPinned == allPinned { browser.togglePinned(t) }; browser.pickedTabs = [] }
            }
        }
        if tabs.count <= SplitStore.maxPanes {
            Button("Open in Split View", systemImage: "rectangle.split.2x1") {
                withAnimation(Motion.snappy) {
                    browser.pickedTabs = []
                    browser.select(tabs[0])
                    for t in tabs.dropFirst() where browser.canSplit(with: t) { browser.openInSplit(t) }
                }
            }
        }
        if let space, !space.isPrivate, browser.regularSpaces.count > 1 {
            Menu("Move to Space", systemImage: "square.stack") {
                ForEach(browser.regularSpaces.filter { $0.id != space.id }) { s in
                    Button(s.name, systemImage: s.symbol) { withAnimation(Motion.spring) { for t in tabs { browser.move(t, to: s) }; browser.pickedTabs = [] } }
                }
            }
        }
        Divider()
        Button("Copy \(tabs.count) Links", systemImage: "link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tabs.compactMap { $0.url?.absoluteString }.joined(separator: "\n"), forType: .string)
        }
        if space?.isPrivate == false {
            Button("Share \(tabs.count) Tabs…", systemImage: "square.and.arrow.up") { browser.share(tabs, name: String(localized: "\(tabs.count) tabs")) }
        }
        Button("Offload Tabs", systemImage: "moon.zzz") {
            withAnimation(Motion.snappy) { for t in tabs where browser.library.offloadStatus(for: t) == .ready { browser.offload(t) }; browser.pickedTabs = [] }
        }
        Divider()
        Button("Close \(tabs.count) Tabs", systemImage: "xmark", role: .destructive) {
            withAnimation(Motion.snappy) {
                browser.library.syncCoordinator?.userRemovesManyAtOnce()
                for t in tabs { browser.close(t, removingPinned: true) }
                browser.pickedTabs = []
            }
        }
    }
}
