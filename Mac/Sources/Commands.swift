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
            // Easels
            if library.workbench.isEnabled("easels") {
                Divider()
                Button("New Easel") { browser?.openEasel() }.disabled(browser == nil)
                Menu("Open Easel") { EaselMenuItems(browser: browser) }.disabled(browser == nil)
            }
            if Scratchpad.shared.isOn {
                Divider()
                Button("New Scratchpad") { browser?.openNote() }.disabled(browser == nil)
            }
            Divider()
            Button("Open Location…") { newTab(.editCurrent) }
                .keyboardShortcut(keys.shortcut(.openLocation))
            Button("Commands and Tools") { newTab(.commands) }
                .keyboardShortcut(keys.shortcut(.commands))
            Divider()
            Button("Close Tab") { if let browser, let tab { withAnimation(Motion.snappy) { browser.close(tab) } } }
                .keyboardShortcut(keys.shortcut(.close))
                .disabled(tab == nil)
            Divider()
            Button("Save Page as PDF") { browser?.saveCurrentPDF() }.disabled(!hasPage)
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
            Button(browser?.isSidebarDocked == false ? String(localized: "Show Sidebar") : String(localized: "Hide Sidebar")) {
                guard let browser else { return }
                browser.toggleSidebar()
            }
            .keyboardShortcut(keys.shortcut(.sidebar))
            .disabled(browser == nil)
            Button(browser?.panel == nil ? String(localized: "Show Panel") : String(localized: "Hide Panel")) { browser?.togglePanel() }
                .keyboardShortcut(keys.shortcut(.panel))
                .disabled(browser == nil)
            Menu("Layout") {
                @Bindable var library = library
                Picker("Tabs", selection: $library.tabArrangement) {
                    ForEach(TabArrangement.allCases) { Text(String(localized: String.LocalizationValue($0.rawValue))).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Address Bar", selection: $library.addressBarPlacement) {
                    ForEach(library.addressBarPlacements, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            }
        }

        CommandGroup(before: .toolbar) {
            Button(browser?.isReaderShowing == true ? String(localized: "Hide Reader") : String(localized: "Show Reader")) { browser?.toggleReader() }
                .keyboardShortcut(keys.shortcut(.reader))
                .disabled(!hasPage)
            Button(browser?.pictureInPictureTab?.media.isPictureInPicture == true ? String(localized: "Put Video Back in Page") : String(localized: "Picture in Picture")) {
                browser?.togglePictureInPicture()
            }
            .keyboardShortcut(keys.shortcut(.pictureInPicture))
            .disabled(browser?.pictureInPictureTab == nil)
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
            Button(browser?.blockingDisabledForCurrentSite == true ? String(localized: "Turn Blockers On for This Site") : String(localized: "Turn Blockers Off for This Site")) {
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
                .keyboardShortcut(keys.shortcut(.reopen))
                .disabled(browser == nil || (library.recentlyClosed.isEmpty && !library.lastClosedIsWindow))
            Button("Reopen Closed Window") { library.reopenClosedWindow() }
                .disabled(library.closedWindows.isEmpty)
            Button("Archived Tabs…") { browser?.isArchivePresented = true }
                .keyboardShortcut(keys.shortcut(.archive))
                .disabled(browser == nil)
            Divider()
            // Settings asks before it clears anything.
            Button("Clear History…") { library.openSettings(pane: "privacy") }
        }

        CommandMenu("Tabs") {
            // Recently used order, or down the sidebar: Settings › Tabs.
            Button("Switch Tab") { browser?.controlTab(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Switch Tab Backwards") { browser?.controlTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("Next Tab") { browser?.selectAdjacentTab(1) }
                .keyboardShortcut(keys.shortcut(.nextTab))
            Button("Previous Tab") { browser?.selectAdjacentTab(-1) }
                .keyboardShortcut(keys.shortcut(.previousTab))
            Divider()
            Button(tab?.isPinned == true ? String(localized: "Unpin Tab") : String(localized: "Pin Tab")) {
                if let browser, let tab { withAnimation(Motion.snappy) { browser.togglePinned(tab) } }
            }
            .keyboardShortcut(keys.shortcut(.pin))
            .disabled(tab == nil || tab?.isPrivate == true)
            Button("New Folder") { withAnimation(Motion.snappy) { browser?.newPinnedFolder() } }
                .keyboardShortcut(keys.shortcut(.newFolder))
                .disabled(browser == nil || browser?.currentSpace.isPrivate == true)
            Button("Live Folders…") { browser?.openLibrary("live-folders") }
                .disabled(browser == nil)
            Button(tab?.url.map { library.isFavorite($0) } == true ? String(localized: "Remove from Favourites") : String(localized: "Add to Favourites")) {
                browser?.toggleFavoriteForCurrentTab()
            }
            .keyboardShortcut(keys.shortcut(.favourite))
            .disabled(!hasPage)
            Button("Move Tab to New Window") { if let tab { browser?.openInNewWindow(tab) } }
                .disabled(tab == nil)
            Divider()
            Button("Close Other Tabs") { if let browser, let tab { browser.closeOtherTabs(than: tab) } }
                .keyboardShortcut(keys.shortcut(.closeOthers))
                .disabled((browser.map { b in b.today(in: b.currentSpace).count } ?? 0) < 2)
            Button("Clear Today's Tabs") { if let browser { withAnimation(Motion.snappy) { browser.clearToday() } } }
                .keyboardShortcut(keys.shortcut(.clearToday))
                .disabled(browser.map { b in b.listedToday(in: b.currentSpace).contains { $0.id != tab?.id } } != true)
            Divider()
            Button(browser?.isSplit == true ? String(localized: "Add Tab to Split View") : String(localized: "New Split View")) { browser?.newSplitPane() }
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
            Menu("Go to Tab") {
                ForEach(1...9, id: \.self) { n in
                    Button(n == 9 ? String(localized: "Last Tab") : String(localized: "Tab \(n)")) { browser?.selectTab(number: n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")))
                }
            }
            .disabled(browser == nil)
        }

        CommandMenu("Spaces") {
            Button("Next Space") { browser?.selectAdjacentSpace(1) }
                .keyboardShortcut(keys.shortcut(.nextSpace))
            Button("Previous Space") { browser?.selectAdjacentSpace(-1) }
                .keyboardShortcut(keys.shortcut(.previousSpace))
            Divider()
            ForEach(Array(library.spaces.prefix(9).enumerated()), id: \.element.id) { i, s in
                Button { browser?.selectSpace(number: i + 1) } label: {
                    Label(s.name, systemImage: s.symbol).labelStyle(.titleAndIcon)
                }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
            }
            Divider()
            Button("New Space") {
                if let browser { browser.addSpace() } else { library.addSpace() }
            }
            Button("Edit Spaces…") { library.openSettings(pane: "spaces") }
            Divider()
            Button("Close Private Tabs") { library.closePrivateSpace() }
                .disabled(library.privateSpace == nil)
        }

        // Every tool that's turned on, in the panel's order, with a tick on the open one.
        CommandMenu("Tools") {
            ForEach(library.workbench.panelTools) { tool in
                Toggle(isOn: Binding(get: { browser?.panel == tool.id }, set: { _ in browser?.showPanel(tool.id, toggles: true) })) {
                    Label(tool.title, systemImage: tool.symbol).labelStyle(.titleAndIcon)
                }
                .keyboardShortcut(Self.key(for: tool).flatMap { keys.shortcut($0) })
            }
            .disabled(browser == nil)
            Divider()
            // No key here: its key (⌥C) is the key monitor's, which lets it through to whatever you're typing in.
            Button("Comment on Page") { browser?.toggleCommentMode() }
                .disabled(browser?.canComment != true)
            if library.workbench.isEnabled("boosts") {
                Button("Zap Something on This Page") { if let browser { ZapPicker.zapOnCurrentPage(in: browser) } }
                    .disabled(!hasPage || tab?.isPrivate == true)
            }
            // Each one opens the picture in the capture editor, to mark up and save or copy.
            Menu("Capture") {
                Button("Capture Area") { browser?.captureArea() }
                    .keyboardShortcut(keys.shortcut(.captureArea))
                Button("Capture Visible Page") { browser?.captureVisiblePage() }
                    .keyboardShortcut(keys.shortcut(.captureVisible))
                Button("Capture Full Page") { browser?.captureFullPage() }
                    .keyboardShortcut(keys.shortcut(.captureFullPage))
                Button("Capture Element") { browser?.captureElement() }
                    .keyboardShortcut(keys.shortcut(.captureElement))
            }
            .disabled(!hasPage)
            Divider()
            Button("Extensions…") { browser?.openLibrary(LibraryView.extensionsTarget) }.disabled(browser == nil)
            Button("Library…") { browser?.openLibrary() }.disabled(browser == nil)
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to Browsa") { browser?.openWelcome(playingIntro: true) }
                .disabled(browser == nil)
            Button("What’s New") { browser?.openWhatsNew() }.disabled(browser == nil)
            Button("Keyboard Shortcuts") { library.openSettings(pane: "shortcuts") }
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

    }

    /// The key of a tool that has one.
    private static func key(for tool: Tool) -> ShortcutAction? {
        switch tool.id {
        case "notes": .notes
        case "downloads": .downloads
        default: nil
        }
    }

    /// Cmd-T and friends. With every window closed they open a fresh one.
    private func newTab(_ mode: CommandBarMode) {
        if let browser { browser.showCommandBar(mode, toggles: true) } else { library.openWindow() }
    }
}
