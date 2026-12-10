import SwiftUI
import BrowserCore

/// The menu bar. Keys come from `Shortcuts` (Settings › Shortcuts): Arc's by default, or Chrome's
/// or Safari's, plus your own changes. Menus act on the key window's browser; with no window
/// open, the ones that need one are off.
struct BrowserCommands: Commands {
    let library: Library
    let updates: Updates
    @FocusedValue(\.browser) private var focused

    private var browser: Browser? { focused ?? library.activeWindow }
    private var tab: BrowserTab? { browser?.currentTab }
    private var hasPage: Bool { tab?.url != nil }
    private var keys: Shortcuts { Shortcuts.shared }

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if Updates.isEnabled {
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheck)
            }
        }

        // Browsa › Settings… (⌘,) is the Settings scene's own menu item.
                CommandGroup(replacing: .newItem) {
            Button("New Tab") { newTab(.newTab) }
                .keyboardShortcut(keys.shortcut(.newTab))
            Button("New Window") { library.openWindow() }
                .keyboardShortcut(keys.shortcut(.newWindow))
            Button("New Little Window") { library.openLittleWindow() }
                .keyboardShortcut(keys.shortcut(.littleWindow))
            Button("New Private Tab") {
                if let browser { browser.run(command: "private") } else { library.openWindow(.privateTab) }
            }
            .keyboardShortcut(keys.shortcut(.privateTab))
            Button("Open Location…") { newTab(.editCurrent) }
                .keyboardShortcut(keys.shortcut(.openLocation))
            Button("Commands and Tools") { newTab(.commands) }
                .keyboardShortcut(keys.shortcut(.commands))
            Divider()
            Button("Close Tab") { if let browser, let tab { withAnimation(Motion.snappy) { browser.close(tab) } } }
                .keyboardShortcut(keys.shortcut(.close))
                .disabled(tab == nil)
            Button("Reopen Closed Tab") { browser?.reopenClosedTab() }
                .keyboardShortcut(keys.shortcut(.reopen))
                .disabled(browser == nil || library.recentlyClosed.isEmpty)
            Button("Move Tab to New Window") { if let tab { browser?.openInNewWindow(tab) } }
                .disabled(tab == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Link") { browser?.copyCurrentLink() }
                .keyboardShortcut(keys.shortcut(.copyLink))
                .disabled(!hasPage)
            Button("Copy Link as Markdown") { browser?.copyCurrentLinkAsMarkdown() }
                .keyboardShortcut(keys.shortcut(.copyMarkdown))
                .disabled(!hasPage)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find…") { browser?.showFind() }
                .keyboardShortcut(keys.shortcut(.find))
                .disabled(!hasPage)
            Button("Find Next") { browser?.findNext() }
                .keyboardShortcut(keys.shortcut(.findNext))
                .disabled(!hasPage)
            Button("Find Previous") { browser?.findNext(backwards: true) }
                .keyboardShortcut(keys.shortcut(.findPrevious))
                .disabled(!hasPage)
        }

        CommandGroup(replacing: .sidebar) {
            Button(browser?.isSidebarDocked == false ? "Show Sidebar" : "Hide Sidebar") {
                guard let browser else { return }
                browser.toggleSidebar()
            }
            .keyboardShortcut(keys.shortcut(.sidebar))
            .disabled(browser == nil)
            Button(browser?.panel == nil ? "Show Panel" : "Hide Panel") { browser?.togglePanel() }
                .keyboardShortcut(keys.shortcut(.panel))
                .disabled(browser == nil)
            Button("Notes") { browser?.showPanel("notes", toggles: true) }
                .keyboardShortcut(keys.shortcut(.notes))
                .disabled(browser == nil)
            // No key here: its key (⌥C) is the key monitor's, which lets it through to whatever you're typing in.
            Button("Comment on Page") { browser?.toggleCommentMode() }
                .disabled(browser?.canComment != true)
        }

        CommandGroup(before: .toolbar) {
            Button(browser?.isReaderShowing == true ? "Hide Reader" : "Show Reader") { browser?.toggleReader() }
                .keyboardShortcut(keys.shortcut(.reader))
                .disabled(!hasPage)
            Button(browser?.pictureInPictureTab?.media.isPictureInPicture == true ? "Put Video Back in Page" : "Picture in Picture") {
                browser?.togglePictureInPicture()
            }
            .keyboardShortcut(keys.shortcut(.pictureInPicture))
            .disabled(browser?.pictureInPictureTab == nil)
            // Each one opens the picture in the capture editor, to mark up and save or copy.
            Menu("Capture") {
                Button("Capture Area") { browser?.captureArea() }
                    .keyboardShortcut(keys.shortcut(.captureArea))
                Button("Capture Visible Page") { browser?.captureVisiblePage() }
                    .keyboardShortcut(keys.shortcut(.captureVisible))
                Button("Capture Full Page") { browser?.captureFullPage() }
                    .keyboardShortcut(keys.shortcut(.captureFullPage))
            }
            .disabled(!hasPage)
            Divider()
            Button("Reload Page") { browser?.reload() }
                .keyboardShortcut(keys.shortcut(.reload))
                .disabled(!hasPage)
            Button("Reload Without Cache") { browser?.reloadFromOrigin() }
                .keyboardShortcut(keys.shortcut(.hardReload))
                .disabled(!hasPage)
            Button("Stop") { browser?.stopLoading() }
                .keyboardShortcut(keys.shortcut(.stop))
                .disabled(tab?.isLoading != true)
            Divider()
            Button("Zoom In") { browser?.zoom(1) }
                .keyboardShortcut("+")
            Button("Zoom Out") { browser?.zoom(-1) }
                .keyboardShortcut("-")
            Button("Actual Size") { browser?.zoom(0) }
                .keyboardShortcut("0")
            Divider()
            Button(browser?.blockingDisabledForCurrentSite == true ? "Turn Blockers On for This Site" : "Turn Blockers Off for This Site") {
                browser?.toggleBlockingForCurrentSite()
            }
            .disabled(!hasPage)
            Button("Web Inspector") { browser?.showWebInspector() }
                .keyboardShortcut(keys.shortcut(.inspector))
                .disabled(!hasPage)
            Divider()
        }

        CommandMenu("History") {
            Button("Back") { browser?.goBack() }
                .keyboardShortcut(keys.shortcut(.back))
                .disabled(tab?.canGoBack != true && browser?.isReaderShowing != true)
            Button("Forward") { browser?.goForward() }
                .keyboardShortcut(keys.shortcut(.forward))
                .disabled(tab?.canGoForward != true)
            Divider()
            Button("Reopen Closed Tab") { browser?.reopenClosedTab() }
                .disabled(browser == nil || library.recentlyClosed.isEmpty)
            Button("Archived Tabs…") { browser?.isArchivePresented = true }
                .keyboardShortcut(keys.shortcut(.archive))
                .disabled(browser == nil)
        }

        CommandMenu("Tabs") {
            // Recently used order, or down the sidebar: Settings › Tabs & Windows.
            Button("Switch Tab") { browser?.controlTab(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Switch Tab Backwards") { browser?.controlTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("Next Tab") { browser?.selectAdjacentTab(1) }
                .keyboardShortcut(keys.shortcut(.nextTab))
            Button("Previous Tab") { browser?.selectAdjacentTab(-1) }
                .keyboardShortcut(keys.shortcut(.previousTab))
            Divider()
            Button(tab?.isPinned == true ? "Unpin Tab" : "Pin Tab") {
                if let browser, let tab { withAnimation(Motion.snappy) { browser.togglePinned(tab) } }
            }
            .keyboardShortcut(keys.shortcut(.pin))
            .disabled(tab == nil || tab?.isPrivate == true)
            Button("New Folder") { withAnimation(Motion.snappy) { browser?.newPinnedFolder() } }
                .keyboardShortcut(keys.shortcut(.newFolder))
                .disabled(browser == nil || browser?.currentSpace.isPrivate == true)
            Button("Live Folders…") { browser?.openLibrary("live-folders") }
                .disabled(browser == nil)
            Button(tab?.url.map { library.isFavorite($0) } == true ? "Remove from Favourites" : "Add to Favourites") {
                browser?.toggleFavoriteForCurrentTab()
            }
            .keyboardShortcut(keys.shortcut(.favourite))
            .disabled(!hasPage)
            Button("Close Other Tabs") { if let browser, let tab { browser.closeOtherTabs(than: tab) } }
                .keyboardShortcut(keys.shortcut(.closeOthers))
                .disabled((browser.map { b in b.today(in: b.currentSpace).count } ?? 0) < 2)
            Button("Clear Today's Tabs") { if let browser { withAnimation(Motion.snappy) { browser.clearToday() } } }
                .keyboardShortcut(keys.shortcut(.clearToday))
                .disabled(browser.map { b in b.listedToday(in: b.currentSpace).contains { $0.id != tab?.id } } != true)
            Divider()
            Button(browser?.isSplit == true ? "Add Tab to Split View" : "New Split View") { browser?.newSplitPane() }
                .keyboardShortcut(keys.shortcut(.splitView))
                .disabled(tab == nil || (browser?.shownTabs.count ?? 0) >= SplitStore.maxPanes)
            Button("Separate Split View") { if let browser, let tab { withAnimation(Motion.snappy) { browser.separateSplit(containing: tab) } } }
                .disabled(browser?.isSplit != true)
            Button("Next Pane") { browser?.focusAdjacentPane(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.control, .option, .command])
                .disabled(browser?.isSplit != true)
            Button("Previous Pane") { browser?.focusAdjacentPane(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.control, .option, .command])
                .disabled(browser?.isSplit != true)
            Divider()
            Button(browser?.showsTopTabBar == true ? "Tabs in Sidebar" : "Tabs in Top Bar",
                   systemImage: browser?.showsTopTabBar == true ? "sidebar.left" : "rectangle.topthird.inset.filled") {
                if let browser { browser.tabLayout = browser.showsTopTabBar ? .sidebar : .top }
            }
            .disabled(browser == nil)
            Button(browser?.tabDensity == .compact ? "Comfortable Sidebar Rows" : "Compact Sidebar Rows",
                   systemImage: "line.3.horizontal.decrease") {
                if let browser { browser.tabDensity = browser.tabDensity == .compact ? .comfortable : .compact }
            }
            .disabled(browser == nil)
            Divider()
            ForEach(1...9, id: \.self) { n in
                Button(n == 9 ? "Last Tab" : "Tab \(n)") { browser?.selectTab(number: n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")))
            }
        }

        CommandMenu("Spaces") {
            Button("Next Space") { browser?.selectAdjacentSpace(1) }
                .keyboardShortcut(keys.shortcut(.nextSpace))
            Button("Previous Space") { browser?.selectAdjacentSpace(-1) }
                .keyboardShortcut(keys.shortcut(.previousSpace))
            Divider()
            ForEach(Array(library.spaces.prefix(9).enumerated()), id: \.element.id) { i, s in
                Button(s.name) { browser?.selectSpace(number: i + 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
            }
            Divider()
            Button("New Space") {
                if let browser { browser.addSpace() } else { library.addSpace() }
            }
            Button("Close Private Tabs") { library.closePrivateSpace() }
                .disabled(library.privateSpace == nil)
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to Browsa") { browser?.openWelcome(playingIntro: true) }
                .disabled(browser == nil)
            #if DEBUG
            Menu("Preview 1Password Card") {
                Button("Update 1Password (old address)") { OnePasswordSetup.shared.preview = .move }
                Button("Sign In Once") { OnePasswordSetup.shared.preview = .signIn }
                Button("Add Browsa to 1Password") { OnePasswordSetup.shared.preview = .addBrowser }
                Button("Connected") { OnePasswordSetup.shared.preview = .done }
                Divider()
                Button("Stop Previewing") { OnePasswordSetup.shared.preview = nil }
            }
            if AccountCheck.isAvailable {
                Button("Account Self-Check") { AccountCheck.runFromMenu() }
            }
            #endif
        }

        CommandGroup(before: .windowList) {
            Button("Downloads") { browser?.showPanel("downloads", toggles: true) }
                .keyboardShortcut(keys.shortcut(.downloads))
                .disabled(browser == nil)
            Divider()
        }
    }

    /// Cmd-T and friends. With every window closed they open a fresh one.
    private func newTab(_ mode: CommandBarMode) {
        if let browser { browser.showCommandBar(mode, toggles: true) } else { library.openWindow() }
    }
}
