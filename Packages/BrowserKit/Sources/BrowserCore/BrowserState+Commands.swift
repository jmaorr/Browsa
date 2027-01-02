#if os(iOS)
import Foundation
import UIKit
import WebKit
import Suggest

extension BrowserState {
    // MARK: Command bar

    /// Commands that make sense right now, for the command bar.
    public func availableCommands() -> [BrowserCommand] {
        var out: [BrowserCommand] = []
        if let tab = currentTab {
            if !tab.isPrivate {
                out.append(BrowserCommand(id: "pin", title: tab.isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab"), keywords: ["tab"]))
            }
            if let url = tab.url, !isFavorite(url) {
                out.append(BrowserCommand(id: "favourite", title: String(localized: "Add to Favourites"), subtitle: tab.displayTitle,
                                          keywords: ["favorite", "star", "bookmark"]))
            }
            out.append(BrowserCommand(id: "close", title: String(localized: "Close Tab"), keywords: ["tab"]))
            if let url = tab.url {
                out.append(BrowserCommand(id: "save", title: isSaved(url) ? String(localized: "Remove from Saved") : String(localized: "Save Page"),
                                          subtitle: tab.displayTitle, keywords: ["bookmark", "read later", "saved"]))
            }
            if let url = tab.url {
                out.append(BrowserCommand(id: "copy-link", title: String(localized: "Copy Link"), subtitle: url.absoluteString, keywords: ["url", "share"]))
            }
        }
        if currentSpace.listedToday.count > 1 {
            out.append(BrowserCommand(id: "close-others", title: String(localized: "Close Other Tabs"), keywords: ["tabs", "clean"]))
        }
        if let last = recentlyClosed.last {
            out.append(BrowserCommand(id: "reopen", title: String(localized: "Reopen Closed Tab"), subtitle: last.displayTitle, keywords: ["undo", "restore"]))
        }
        if let tab = currentTab, tab.url != nil {
            out.append(BrowserCommand(id: "desktop", title: tab.isDesktopSite ? String(localized: "Request Mobile Site") : String(localized: "Request Desktop Site"),
                                      keywords: ["desktop", "mobile", "user agent"]))
            out.append(BrowserCommand(id: "find", title: String(localized: "Find on Page"), keywords: ["search", "text"]))
            if PageZoom.canStep(from: tab.pageZoom, .bigger) {
                out.append(BrowserCommand(id: "zoom-in", title: String(localized: "Zoom In"), subtitle: PageZoom.percent(tab.pageZoom), keywords: ["bigger", "larger", "text", "size"]))
            }
            if PageZoom.canStep(from: tab.pageZoom, .smaller) {
                out.append(BrowserCommand(id: "zoom-out", title: String(localized: "Zoom Out"), subtitle: PageZoom.percent(tab.pageZoom), keywords: ["smaller", "text", "size"]))
            }
            if PageZoom.canStep(from: tab.pageZoom, .actualSize) {
                out.append(BrowserCommand(id: "zoom-reset", title: String(localized: "Actual Size"), subtitle: PageZoom.percent(tab.pageZoom), keywords: ["zoom", "reset", "100"]))
            }
            out.append(BrowserCommand(id: "reload", title: String(localized: "Reload Page"), keywords: ["refresh"]))
        }
        if !downloads.items.isEmpty {
            out.append(BrowserCommand(id: "downloads", title: String(localized: "Show Downloads"), subtitle: String(localized: "\(downloads.items.count) files"), keywords: ["files"]))
        }
        out.append(BrowserCommand(id: "private", title: String(localized: "New Private Tab"), keywords: ["incognito"]))
        if let p = privateSpace, !p.allTabs.isEmpty {
            out.append(BrowserCommand(id: "close-private", title: String(localized: "Close Private Tabs"), subtitle: String(localized: "\(p.allTabs.count) tabs"),
                                      keywords: ["incognito", "private", "clear"]))
        }
        for s in spaces where s.id != selectedSpaceID {
            out.append(BrowserCommand(id: "space:" + s.id.uuidString, title: String(localized: "Switch to \(s.name)"), subtitle: String(localized: "Space"), keywords: ["space"]))
        }
        if !saved.isEmpty {
            out.append(BrowserCommand(id: "saved", title: String(localized: "Show Saved"), subtitle: String(localized: "\(saved.count) sites"), keywords: ["bookmarks", "read later"]))
        }
        out.append(BrowserCommand(id: "settings", title: String(localized: "Settings"), keywords: ["preferences", "search engine"]))
        out.append(BrowserCommand(id: "archive", title: String(localized: "Show Archive"), subtitle: String(localized: "\(archive.count) archived tabs"), keywords: ["history", "closed"]))
        return out
    }

    public func run(command id: String) {
        isNewTabSheetPresented = false
        switch id {
        case "pin": if let t = currentTab { togglePinned(t) }
        case "favourite": if let t = currentTab, let url = t.url { addFavorite(url: url, title: t.displayTitle) }
        case "close": if let t = currentTab { close(t) }
        case "copy-link": if let url = currentTab?.url { copyToPasteboard(url) }
        case "close-others": clearToday()
        case "private":
            newTab(url: nil, isPrivate: true)
            presentAddressEditor()
        case "close-private": closePrivateTabs()
        case "save": toggleSavedForCurrentTab()
        case "saved": isSavedPresented = true
        case "reopen": reopenClosedTab()
        case "find":
            // Wait for the sheet to finish dismissing so the find bar can take first responder.
            Task { try? await Task.sleep(for: .milliseconds(350)); findInPage() }
        case "reload": reload()
        case "desktop": toggleDesktopSite()
        case "zoom-in": zoomPage(.bigger)
        case "zoom-out": zoomPage(.smaller)
        case "zoom-reset": zoomPage(.actualSize)
        case "downloads": isDownloadsPresented = true
        case "settings": isSettingsPresented = true
        case "archive": isArchivePresented = true
        default:
            if id.hasPrefix("space:"), let uuid = UUID(uuidString: String(id.dropFirst(6))),
               let s = spaces.first(where: { $0.id == uuid }) {
                selectSpace(s)
            } else if id.hasPrefix("restore:"), let uuid = UUID(uuidString: String(id.dropFirst(8))),
                      let t = archive.first(where: { $0.id == uuid }) {
                restoreFromArchive(t)
            }
        }
    }

    func navigate(to url: URL, reuseCurrent: Bool, source: Frecency.VisitSource) {
        if reuseCurrent, let tab = currentTab {
            session(for: tab).load(url, source: source)
        } else {
            newTab(url: url, source: source, asNewTab: true)
        }
    }

    /// Return on an empty field in the new tab sheet: a blank tab, as on the Mac. Editing the
    /// current tab's address, it just closes the sheet.
    public func submitEmptyField() {
        let opensTab = !newTabSheetEditsCurrentTab
        isNewTabSheetPresented = false
        if opensTab { newTab(url: nil, asNewTab: true) }
    }

    func openPopup(url: URL, configuration: WKWebViewConfiguration, from opener: BrowserTab) -> WKWebView {
        let space = spaces.first { $0.allTabs.contains { $0.id == opener.id } } ?? currentSpace
        let tab = BrowserTab(url: url, isPrivate: opener.isPrivate)
        // Right after its opener, as on the Mac.
        selection.placement.place(tab, in: space, at: selection.placement.indexForChild(of: opener, in: space), opener: opener)
        let s = TabSession(tab: tab, configuration: configuration, browser: self, loadInitial: false)
        tab.isOpenedByLink = true
        pool.adopt(s)
        select(tab)
        return s.webView
    }
}
#endif
