import AppKit
import SwiftUI
import BrowserCore
import BrowserEngine
import Suggest

extension Browser {
    // MARK: Command bar

    /// `toggles`: from a keyboard shortcut, where pressing it again closes the bar.
    func showCommandBar(_ mode: CommandBarMode, toggles: Bool = false) {
        // Editing needs a page; with none it's just a new tab.
        let wanted = mode == .editCurrent && currentTab == nil ? .newTab : mode
        // The same shortcut again closes it, like Spotlight's ⌘Space. A different one switches.
        commandBar = toggles && commandBar == wanted ? nil : wanted
    }

    /// A picked suggestion, favourite or Return in the command bar.
    func perform(_ action: SuggestionAction, mode: CommandBarMode, source: Frecency.VisitSource = .typed) {
        commandBar = nil
        switch action {
        case .switchToTab(let id, _):
            if let tab = spaces.flatMap(\.allTabs).first(where: { $0.id == id }) {
                if mode != .editCurrent || !fillEmptyPane(with: tab) { select(tab) }
            } else if let tab = archive.first(where: { $0.id == id }) { restoreFromArchive(tab) }
        case .open(let url):
            navigate(to: url, replacing: mode == .editCurrent, source: source)
        case .openAddress(let url):
            navigate(to: url, replacing: mode == .editCurrent, source: .address)
        case .search(let q):
            // "!yt cats" goes straight to YouTube, even when it arrives as a plain search.
            let url = Bangs.resolve(q)?.url ?? settings.searchEngine.searchURL(for: q)
            navigate(to: url, replacing: mode == .editCurrent, source: source)
        case .command(let id):
            run(command: id)
        }
    }

    func navigate(to url: URL, replacing: Bool, source: Frecency.VisitSource) {
        if openSharedCollection(url) { return }
        if LibraryPage.isLibrary(url) { openLibrary(LibraryPage.target(url)); return }
        if WhatsNew.isWhatsNew(url) { openWhatsNew(); return }
        if NotePage.isNote(url) { if let t = library.allTabs.first(where: { $0.url == url }) { select(t) } else { openNote(at: url) }; return }
        if replacing, let tab = currentTab {
            if isReaderShowing { closeReader() }
            controller(for: tab).load(url, source: source)
        } else {
            newTab(url: url, source: source, asNewTab: true)
        }
    }

    /// Commands that make sense right now, matched by what you type in the command bar.
    func availableCommands() -> [BrowserCommand] {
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
            if !tab.isPrivate {
                out.append(BrowserCommand(id: "new-folder", title: tab.isPinned ? String(localized: "New Folder with Tab") : String(localized: "New Folder"),
                                          keywords: ["pinned", "group", "tabs", "colour", "color"]))
                if let feed = currentPageFeed {
                    let following = library.feedFolder(feed.url, in: currentSpace) != nil
                    out.append(BrowserCommand(id: "follow-site", title: following ? String(localized: "Show \(feed.name) in Sidebar") : String(localized: "Follow \(feed.name) in Sidebar"),
                                              keywords: ["rss", "feed", "atom", "subscribe", "live folder"]))
                }
            }
            if let url = tab.url {
                out.append(BrowserCommand(id: "copy-link", title: String(localized: "Copy Link"), subtitle: url.absoluteString, keywords: ["url", "share"]))
                out.append(BrowserCommand(id: "copy-markdown", title: String(localized: "Copy Link as Markdown"), keywords: ["url", "md", "share"]))
                out.append(BrowserCommand(id: "reload", title: String(localized: "Reload Page"), keywords: ["refresh"]))
                out.append(BrowserCommand(id: "save-pdf", title: String(localized: "Save Page as PDF"), subtitle: String(localized: "In your Downloads folder"), keywords: ["export", "print", "download"]))
                let muted = library.isMuted(tab)
                out.append(BrowserCommand(id: "mute-site", title: muted ? String(localized: "Unmute This Site") : String(localized: "Mute This Site"), keywords: ["sound", "audio", "quiet", "silence"]))
                out.append(BrowserCommand(id: "clear-site", title: String(localized: "Clear This Site’s Cookies and Data…"), keywords: ["cookies", "sign out", "reset", "storage", "cache"]))
                if tab.media.hasVideo {
                    out.append(BrowserCommand(id: "cast", title: String(localized: "Play Video on a TV…"), subtitle: "AirPlay", keywords: ["cast", "airplay", "screen", "television"]))
                }
                out.append(BrowserCommand(id: "find", title: String(localized: "Find on Page"), keywords: ["search", "text"]))
                out.append(BrowserCommand(id: "reader", title: isReaderShowing ? String(localized: "Hide Reader") : String(localized: "Show Reader"),
                                          keywords: ["article", "reading", "clean"]))
                let captureWords = ["screenshot", "screen shot", "picture", "image", "snapshot", "markup", "annotate"]
                out.append(BrowserCommand(id: "capture-area", title: String(localized: "Capture Area"), subtitle: String(localized: "Drag over part of the page"),
                                          keywords: captureWords + ["selection", "region", "crop"]))
                out.append(BrowserCommand(id: "capture-visible", title: String(localized: "Capture Visible Page"), subtitle: String(localized: "The page as it's showing"),
                                          keywords: captureWords))
                out.append(BrowserCommand(id: "capture-full-page", title: String(localized: "Capture Full Page"), subtitle: String(localized: "Top to bottom"),
                                          keywords: captureWords + ["whole", "entire", "scrolling", "long", "pdf"]))
                out.append(BrowserCommand(id: "capture-element", title: String(localized: "Capture Element"), subtitle: String(localized: "A block of the page, like a card or section"),
                                          keywords: captureWords + ["component", "block", "section", "node", "dom", "part"]))
                out.append(BrowserCommand(id: "tab-window", title: String(localized: "Move Tab to New Window"), keywords: ["window", "detach"]))
                out.append(BrowserCommand(id: "tab-little-window", title: String(localized: "Open Page in a Little Window"), subtitle: String(localized: "The tab stays where it is"),
                                          keywords: ["window", "small", "mini", "little arc"]))
                if tab.media.hasVideo || tab.media.isPictureInPicture {
                    out.append(BrowserCommand(id: "picture-in-picture",
                                              title: tab.media.isPictureInPicture ? String(localized: "Put Video Back in Page") : String(localized: "Picture in Picture"),
                                              keywords: ["pip", "video", "float", "pop out", "mini player"]))
                }
                out.append(BrowserCommand(id: "zoom-in", title: String(localized: "Zoom In"), keywords: ["bigger", "larger", "text size"]))
                out.append(BrowserCommand(id: "zoom-out", title: String(localized: "Zoom Out"), keywords: ["smaller", "text size"]))
                out.append(BrowserCommand(id: "zoom-reset", title: String(localized: "Actual Size"), keywords: ["zoom", "reset"]))
                out.append(BrowserCommand(id: "blockers", title: blockingDisabledForCurrentSite ? String(localized: "Turn Blockers On for This Site") : String(localized: "Turn Blockers Off for This Site"),
                                          keywords: ["ads", "adblock", "trackers", "content blocker"]))
                out.append(BrowserCommand(id: "share", title: String(localized: "Share…"), keywords: ["send"]))
                if library.developerTools {
                    out.append(BrowserCommand(id: "inspector", title: String(localized: "Web Inspector"), keywords: ["developer", "devtools", "inspect", "console"]))
                }
            }
            for s in regularSpaces where s.id != selectedSpaceID && !tab.isPrivate {
                out.append(BrowserCommand(id: "move:" + s.id.uuidString, title: String(localized: "Move Tab to \(s.name)"), subtitle: String(localized: "Space"), keywords: ["space"]))
            }
        }
        if let tab = currentTab, !Welcome.isWelcome(tab.url), shownTabs.count < SplitStore.maxPanes {
            out.append(BrowserCommand(id: "split-view", title: isSplit ? String(localized: "Add Tab to Split View") : String(localized: "New Split View"),
                                      keywords: ["split", "side by side", "two pages", "tile"]))
        }
        if isSplit {
            out.append(BrowserCommand(id: "separate-split", title: String(localized: "Separate Split View"), keywords: ["split", "unsplit"]))
        }
        if today(in: currentSpace).count > 1 {
            out.append(BrowserCommand(id: "close-others", title: String(localized: "Close Other Tabs"), keywords: ["tabs", "clean"]))
        }
        if listedToday(in: currentSpace).contains(where: { $0.id != currentTab?.id }) {
            if canTidyTabs(in: currentSpace) {
                out.append(BrowserCommand(id: "tidy-tabs", title: String(localized: "Tidy Tabs"), subtitle: String(localized: "Sort loose tabs into folders"), keywords: ["organize", "organise", "group", "sort", "clean"]))
            }
            out.append(BrowserCommand(id: "clear-today", title: String(localized: "Clear Today's Tabs"), keywords: ["tabs", "clean", "close all"]))
        }
        if let last = recentlyClosed.last {
            out.append(BrowserCommand(id: "reopen", title: String(localized: "Reopen Closed Tab"), subtitle: last.displayTitle, keywords: ["undo", "restore"]))
        }
        if Scratchpad.shared.isOn {
            out.append(BrowserCommand(id: "new-note", title: String(localized: "New Scratchpad"), keywords: ["write", "text", "document", "note"]))
            if currentTab != nil { out.append(BrowserCommand(id: "note-beside", title: String(localized: "Scratchpad Beside This Page"), subtitle: String(localized: "Split View"), keywords: ["write", "split", "note"])) }
        }
        if !library.closedWindows.isEmpty { out.append(BrowserCommand(id: "reopen-window", title: String(localized: "Reopen Closed Window"), keywords: ["undo", "restore"])) }
        if !currentSpace.isPrivate { out.append(BrowserCommand(id: "share-space", title: String(localized: "Share This Space…"), subtitle: currentSpace.name, keywords: ["link", "collection", "send"])) }
        out.append(BrowserCommand(id: "sidebar", title: isSidebarDocked ? String(localized: "Hide Sidebar") : String(localized: "Show Sidebar"), keywords: ["toggle"]))
        for layout in ToolbarLayout.allCases {
            out.append(BrowserCommand(id: "toolbar-layout:\(layout.rawValue)", title: layout.title,
                                      subtitle: String(localized: "Layout"),
                                      keywords: ["tabs", "layout", "toolbar", "bar", "top", "sidebar", "compact"]))
        }
        out.append(BrowserCommand(id: "new-window", title: String(localized: "New Window"), keywords: ["window"]))
        out.append(BrowserCommand(id: "little-window", title: String(localized: "New Little Window"), subtitle: String(localized: "One page, no sidebar"),
                                  keywords: ["window", "small", "mini", "little arc", "quick", "search"]))
        out.append(BrowserCommand(id: "private", title: String(localized: "New Private Tab"), keywords: ["incognito"]))
        if let p = privateSpace {
            out.append(BrowserCommand(id: "close-private", title: String(localized: "Close Private Tabs"), subtitle: String(localized: "\(p.allTabs.count) tabs"),
                                      keywords: ["incognito", "private", "clear"]))
        }
        for s in spaces where s.id != selectedSpaceID {
            out.append(BrowserCommand(id: "space:" + s.id.uuidString, title: String(localized: "Switch to \(s.name)"), subtitle: String(localized: "Space"), keywords: ["space"]))
        }
        out.append(BrowserCommand(id: "new-space", title: String(localized: "New Space"), keywords: ["space", "profile"]))
        out.append(BrowserCommand(id: "export-spaces", title: String(localized: "Export Spaces…"), subtitle: String(localized: "A bookmarks file any browser can import"),
                                  keywords: ["export", "bookmarks", "backup", "save", "leave", "move"]))
        if !downloads.isEmpty {
            out.append(BrowserCommand(id: "downloads", title: String(localized: "Show Downloads"), subtitle: String(localized: "\(downloads.count) files"), keywords: ["files"]))
        }
        out.append(BrowserCommand(id: "archive", title: String(localized: "Show Archive"), subtitle: String(localized: "\(archive.count) archived tabs"), keywords: ["history", "closed"]))
        if !currentSpace.isPrivate, library.liveFoldersOn {
            out.append(BrowserCommand(id: "pull-requests",
                                      title: library.gitHubFolder(in: currentSpace) == nil ? String(localized: "Show Pull Requests in Sidebar") : String(localized: "Remove Pull Requests from Sidebar"),
                                      keywords: ["github", "pr", "review", "live folder"]))
            out.append(BrowserCommand(id: "merge-requests",
                                      title: library.gitLabFolder(in: currentSpace) == nil ? String(localized: "Show Merge Requests in Sidebar") : String(localized: "Remove Merge Requests from Sidebar"),
                                      keywords: ["gitlab", "mr", "merge request", "review", "live folder"]))
        }
        out.append(BrowserCommand(id: "live-folders", title: String(localized: "Live Folders"), subtitle: String(localized: "Library"),
                                  keywords: ["rss", "feed", "follow", "github", "gitlab", "pull requests", "merge requests"]))
        out.append(BrowserCommand(id: "library", title: String(localized: "Library"), keywords: ["extensions", "plugins", "add-ons", "packs", "manage extensions"]))
        out.append(BrowserCommand(id: "whats-new", title: String(localized: "What’s New"), keywords: ["update", "release", "features"]))
        out.append(BrowserCommand(id: "manage-extensions", title: String(localized: "Manage Extensions"), subtitle: String(localized: "Library"), keywords: ["extensions", "add-ons", "chrome"]))
        out.append(BrowserCommand(id: "settings", title: String(localized: "Settings"), keywords: ["preferences", "search engine"]))
        out.append(BrowserCommand(id: "panel", title: panel == nil ? String(localized: "Show Panel") : String(localized: "Hide Panel"), keywords: ["right", "side", "tools"]))
        // Every extension with a toolbar button.
        let page = currentController?.page
        for ext in library.actionExtensions {
            let badge = library.actionState(ext, for: page)?.badgeText ?? ""
            out.append(BrowserCommand(id: "ext:" + ext.id, title: "Extension: \(ext.name)", subtitle: badge.isEmpty ? nil : badge,
                                      keywords: ["extension", "add-on"]))
        }
        // Tools add their own: "Open Radar", "Stop All Agents"…
        for (tool, command) in library.workbench.commands {
            out.append(BrowserCommand(id: Workbench.commandID(tool, command), title: command.title,
                                      subtitle: command.subtitle, keywords: command.keywords + [tool.title]))
        }
        return out
    }

    /// The icon a command row shows: the tool's own, or a generic one.
    func symbol(forCommand id: String) -> String {
        if id.hasPrefix("tool:") {
            let parts = id.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let entry = library.workbench.commands.first(where: { $0.tool.id == parts[1] && $0.command.id == parts[2] }) {
                return entry.command.symbol ?? entry.tool.symbol
            }
        }
        return Self.commandSymbols[id.split(separator: ":").first.map(String.init) ?? id] ?? "command"
    }

    private static let commandSymbols: [String: String] = [
        "pin": "pin", "favourite": "star", "close": "xmark", "copy-link": "link", "copy-text": "equal.circle", "reload": "arrow.clockwise",
        "save-pdf": "doc.richtext", "mute-site": "speaker.slash", "clear-site": "trash", "cast": "airplay.video", "new-chat": "bubble.left.and.text.bubble.right", "chat-beside": "rectangle.split.2x1", "new-note": "note.text", "tidy-tabs": "rectangle.3.group", "share-space": "square.and.arrow.up", "note-beside": "rectangle.split.2x1", "reopen-window": "macwindow",
        "find": "text.magnifyingglass", "reader": "doc.plaintext", "picture-in-picture": "pip.enter", "screenshot": "camera.viewfinder",
        "capture-area": "rectangle.dashed", "capture-visible": "camera.viewfinder", "capture-full-page": "arrow.up.and.down.square", "capture-element": "square.dashed.inset.filled", "tab-window": "macwindow.badge.plus", "install-app": "square.and.arrow.down", "little-window": "macwindow.on.rectangle", "tab-little-window": "macwindow.on.rectangle",
        "new-window": "macwindow", "zoom-in": "plus.magnifyingglass", "zoom-out": "minus.magnifyingglass",
        "zoom-reset": "1.magnifyingglass", "blockers": "shield", "share": "square.and.arrow.up",
        "close-others": "xmark.square", "reopen": "arrow.uturn.backward", "sidebar": "sidebar.leading",
        "panel": "sidebar.trailing", "private": "eye.slash", "close-private": "eye.slash", "new-space": "plus.rectangle.on.rectangle", "export-spaces": "square.and.arrow.up",
        "downloads": "arrow.down.circle", "archive": "archivebox", "settings": "gearshape", "library": "square.grid.2x2", "whats-new": "sparkle", "manage-extensions": "puzzlepiece.extension", "space": "square.stack",
        "move": "arrow.right.square", "restore": "archivebox", "ext": "puzzlepiece.extension",
        "copy-markdown": "link.badge.plus", "split-view": "rectangle.split.2x1", "separate-split": "rectangle", "clear-today": "xmark.circle", "inspector": "hammer",
        "follow-site": "dot.radiowaves.up.forward", "pull-requests": "arrow.triangle.pull", "merge-requests": "arrow.triangle.merge", "live-folders": "folder.badge.gearshape",
    ]

    func run(command id: String) {
        commandBar = nil
        if library.workbench.run(commandID: id, in: self) { return }
        if id.hasPrefix("copy-text:") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(id.dropFirst("copy-text:".count)), forType: .string)
            showToast(String(localized: "Copied \(id.dropFirst("copy-text:".count))"))
            return
        }
        if id.hasPrefix("ext:"), let ext = library.actionExtensions.first(where: { $0.id == String(id.dropFirst(4)) }) {
            runExtension(ext, anchor: nil)
            return
        }
        if id.hasPrefix("toolbar-layout:"),
           let layout = ToolbarLayout(rawValue: String(id.dropFirst("toolbar-layout:".count))) {
            toolbarLayout = layout
            return
        }
        switch id {
        case "panel": togglePanel()
        case "pin": if let t = currentTab { togglePinned(t) }
        case "follow-site": followCurrentPage()
        case "pull-requests": togglePullRequests()
        case "merge-requests": toggleMergeRequests()
        case "live-folders": openLibrary("live-folders")
        case "new-folder": withAnimation(Motion.snappy) { newFolder(holding: currentTab?.isPinned == true ? currentTab : nil) }
        case "favourite": if let t = currentTab, let url = t.url { addFavorite(url: url, title: t.displayTitle) }
        case "close": if let t = currentTab { close(t) }
        case "copy-link": copyCurrentLink()
        case "copy-markdown": copyCurrentLinkAsMarkdown()
        case "tidy-tabs": tidyTabs()
        case "share-space": share(space: currentSpace)
        case "clear-today": withAnimation(Motion.snappy) { clearToday() }
        case "inspector": showWebInspector()
        case "reload": reload()
        case "find": showFind()
        case "save-pdf": saveCurrentPDF()
        case "mute-site": if let t = currentTab { library.setMuted(!library.isMuted(t), siteOf: t) }
        case "clear-site": if let t = currentTab { clearSiteData(of: t) }
        case "cast": if let t = currentTab { library.videoPiP.playOnTV(t) }
        case "new-note": openNote()
        case "note-beside": openNote(beside: true)
        case "reopen-window": library.reopenClosedWindow()
        case "reader": toggleReader()
        case "picture-in-picture": togglePictureInPicture()
        // "screenshot" was the one capture command before there were three; tools and habits may still send it.
        case "screenshot", "capture-visible": captureVisiblePage()
        case "capture-area": captureArea()
        case "capture-full-page": captureFullPage()
        case "capture-element": captureElement()
        case "tab-window": if let t = currentTab { openInNewWindow(t) }
        case "new-window": library.openWindow()
        case "little-window": library.openLittleWindow()
        case "tab-little-window": if let url = currentTab?.url { library.openLittleWindow(url) }
        case "zoom-in": zoom(1)
        case "zoom-out": zoom(-1)
        case "zoom-reset": zoom(0)
        case "blockers": toggleBlockingForCurrentSite()
        case "share": shareCurrentPage()
        case "close-others": if let t = currentTab { closeOtherTabs(than: t) }
        case "split-view": newSplitPane()
        case "separate-split": if let t = currentTab { withAnimation(Motion.snappy) { separateSplit(containing: t) } }
        case "reopen": reopenClosedTab()
        case "sidebar": toggleSidebar()
        // Compatibility for saved/external command invocations; the visible commands are the four
        // unified toolbar-layout choices above.
        case "tab-layout": toolbarLayout = showsTopTabBar ? .single : .tabBarOnly
        case "tab-density": toolbarLayout = tabDensity == .compact ? .single : .collapsed
        case "private": newTab(url: nil, isPrivate: true); showCommandBar(.editCurrent)
        case "close-private": closePrivateSpace()
        case "new-space": addSpace()
        case "export-spaces": library.exportSpaces()
        case "downloads": showPanel("downloads")
        case "archive": isArchivePresented = true
        case "library": openLibrary()
        case "whats-new": openWhatsNew()
        case "manage-extensions": openLibrary(LibraryView.extensionsTarget)
        case "settings": library.openSettings()
        default:
            if id.hasPrefix("space:"), let uuid = UUID(uuidString: String(id.dropFirst(6))),
               let s = spaces.first(where: { $0.id == uuid }) {
                selectSpace(s)
            } else if id.hasPrefix("move:"), let uuid = UUID(uuidString: String(id.dropFirst(5))),
                      let s = spaces.first(where: { $0.id == uuid }), let t = currentTab {
                move(t, to: s)
                showToast(String(localized: "Moved to \(s.name)"))
            } else if id.hasPrefix("restore:"), let uuid = UUID(uuidString: String(id.dropFirst(8))),
                      let t = archive.first(where: { $0.id == uuid }) {
                restoreFromArchive(t)
            }
        }
    }

    // MARK: Page actions

    func goBack() {
        if isReaderShowing { closeReader(); return }
        if let currentTab { library.agents.userLeads(currentTab) }
        currentController?.page.goBack()
    }
    func goForward() {
        if isReaderShowing { closeReader() }
        if let currentTab { library.agents.userLeads(currentTab) }
        currentController?.page.goForward()
    }

    func reload() {
        guard let c = currentController else { return }
        c.tab.loadError = nil
        c.page.reload()
    }

    func visitAnyway() { currentController?.visitAnyway() }

    /// Away from a page that said no. The one before it is still there underneath when it was a link in it;
    /// it's loaded again, so its lock is checked afresh.
    func leaveErrorPage() {
        guard let c = currentController, let error = c.tab.loadError else { return }
        if canLeaveErrorPage(to: c.page.state.url, from: error) { reload() } else { goBack() }
    }

    private func canLeaveErrorPage(to url: URL?, from error: LoadError) -> Bool {
        guard let url, let failed = error.url else { return false }
        return url.host() != failed.host() || url.path() != failed.path()
    }

    /// False in a tab that has never shown anything else.
    var hasPageBeforeError: Bool {
        guard let c = currentController, let error = c.tab.loadError else { return false }
        return c.page.state.canGoBack || canLeaveErrorPage(to: c.page.state.url, from: error)
    }

    func reloadFromOrigin() { currentController?.page.reloadFromOrigin() }
    func stopLoading() { currentController?.page.stopLoading() }

    /// Cmd-+ / Cmd-- / Cmd-0. Remembered per site.
    func zoom(_ direction: Int) {
        if isReaderShowing { reader?.zoom(by: direction); return }
        guard engine.info.capabilities.contains(.pageZoom), currentTab?.url != nil else { return }
        currentController?.zoom(by: direction)
    }

    /// Read from the tab, which is observable, so the address bar's badge follows ⌘+ and ⌘− without a redraw.
    var currentZoom: Double { currentTab?.pageZoom ?? 1 }

    func copyCurrentLink() {
        guard let url = currentTab?.url else { return }
        let clean = settings.cleanLinks ? LinkCleaner.cleaned(url) : url
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(clean.absoluteString, forType: .string)
        showToast(String(localized: "Link copied"))
    }

    /// `[Title](url)`, like Arc's ⌥⇧⌘C.
    func copyCurrentLinkAsMarkdown() {
        guard let tab = currentTab, let url = tab.url else { return }
        let clean = settings.cleanLinks ? LinkCleaner.cleaned(url) : url
        let title = tab.displayTitle.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let link = clean.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("[\(title)](\(link))", forType: .string)
        showToast(String(localized: "Markdown link copied"))
    }

    /// ⌥⌘I. WebKit has no public call to open the inspector, so this uses the one Safari's
    /// Develop menu uses, and does nothing if it's ever gone.
    func showWebInspector() {
        guard currentTab?.url != nil, let view = currentController?.page.view else { return }
        // A site on this Mac needs no switch. WebKit has one for all pages, so Inspect Element is in every page's
        // right-click menu from then until Browsa restarts; the setting itself doesn't change.
        let isLocal = LocalSites.isOn && LocalSites.isLocal(currentTab?.url)
        if isLocal, !library.developerTools { engine.developerToolsEnabled = true }
        guard library.developerTools || isLocal else {
            showToast(String(localized: "Turn on Inspect Element in Settings › Advanced"))
            return
        }
        let getter = NSSelectorFromString("_inspector"), show = NSSelectorFromString("show")
        guard view.responds(to: getter),
              let inspector = view.perform(getter)?.takeUnretainedValue() as? NSObject,
              inspector.responds(to: show) else { return }
        inspector.perform(show)
    }

    /// An action's extra keys (⇧⌘] beside ⌥⌘↓, say), which the menu can't show, land here.
    func perform(_ action: ShortcutAction) {
        switch action {
        case .newTab: showCommandBar(.newTab, toggles: true)
        case .openLocation: showCommandBar(.editCurrent, toggles: true)
        case .commands: showCommandBar(.commands, toggles: true)
        case .newWindow: library.openWindow()
        case .littleWindow: library.openLittleWindow()
        case .privateTab: run(command: "private")
        case .close: if let t = currentTab { withAnimation(Motion.snappy) { close(t) } }
        case .reopen: reopenClosedTab()
        case .closeOthers: if let t = currentTab { closeOtherTabs(than: t) }
        case .clearToday: withAnimation(Motion.snappy) { clearToday() }
        case .nextTab: selectAdjacentTab(1)
        case .previousTab: selectAdjacentTab(-1)
        case .pin: if let t = currentTab, !t.isPrivate { withAnimation(Motion.snappy) { togglePinned(t) } }
        case .favourite: toggleFavoriteForCurrentTab()
        case .archive: isArchivePresented = true
        case .newFolder: withAnimation(Motion.snappy) { newPinnedFolder() }
        case .splitView: newSplitPane()
        case .nextSpace: selectAdjacentSpace(1)
        case .previousSpace: selectAdjacentSpace(-1)
        case .sidebar: toggleSidebar()
        case .panel: togglePanel()
        case .notes: showPanel("notes", toggles: true)
        case .comment: toggleCommentMode()
        case .downloads: showPanel("downloads", toggles: true)
        case .back: goBack()
        case .forward: goForward()
        case .reload: reload()
        case .hardReload: reloadFromOrigin()
        case .stop: stopLoading()
        case .find: showFind()
        case .findNext: findNext()
        case .findPrevious: findNext(backwards: true)
        case .copyLink: copyCurrentLink()
        case .copyMarkdown: copyCurrentLinkAsMarkdown()
        case .reader: toggleReader()
        case .inspector: showWebInspector()
        case .pictureInPicture: togglePictureInPicture()
        case .captureArea: captureArea()
        case .captureVisible: captureVisiblePage()
        case .captureFullPage: captureFullPage()
        case .captureElement: captureElement()
        }
    }

    // MARK: Picture in picture

    /// The tab ⌥⌘P acts on: this one if it has a video, else a video that's out already (to put it back),
    /// else a video playing in another tab.
    var pictureInPictureTab: BrowserTab? {
        if let tab = currentTab, tab.media.hasVideo || tab.media.isPictureInPicture { return tab }
        let tabs = library.allTabs
        return tabs.first { $0.media.isPictureInPicture } ?? tabs.first { $0.media.isWatching }
    }

    func togglePictureInPicture() {
        guard let tab = pictureInPictureTab else {
            showToast(String(localized: "No video to pop out"))
            return
        }
        library.videoPiP.toggle(tab)
    }

    func shareCurrentPage() {
        guard let url = currentTab?.url, let view = currentController?.page.view else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.maxY - 1, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    func toggleFavoriteForCurrentTab() {
        guard let tab = currentTab, let url = tab.url else { return }
        let key = URLNormalizer.key(for: url)
        if let f = favorites.first(where: { URLNormalizer.key(for: $0.url) == key }) {
            removeFavorite(f)
            showToast(String(localized: "Removed from Favourites"))
        } else {
            addFavorite(url: url, title: tab.displayTitle)
            showToast(String(localized: "Added to Favourites"))
        }
    }

    // MARK: Find

    func showFind() {
        guard currentTab?.url != nil else { return }
        if find == nil { find = FindState() }
        findFocusRequest = UUID()
    }

    func findNext(backwards: Bool = false) {
        // With the bar closed, Find Next opens it; with it open and empty, there's nothing to do.
        guard let text = find?.text else { showFind(); return }
        guard !text.isEmpty, let page = isReaderShowing ? reader?.page : currentController?.page else { return }
        findPage = page
        Task { @MainActor in
            let found = await page.find(text, backwards: backwards)
            let matches = found ? await page.findMatches(text) : nil
            if find?.text == text {
                find?.found = found
                find?.matches = matches
            }
        }
    }

    func closeFind() {
        findPage?.clearFind()
        find = nil
    }

    /// Closes find when the page it searched goes away (tab or space switch). The marks stay on that
    /// page otherwise, so clear them on the page find was showing on.
    func dismissFind() {
        guard find != nil else { return }
        findPage?.clearFind()
        find = nil
    }
}
