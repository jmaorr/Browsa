import SwiftUI
import AppKit
import WebKit
import WebKitEngine
import BrowserCore
import Account
import SyncWiring
import Network

@main
struct BrowsaMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // (Browsa's own WebKit, if any, was taken up before main(): PatchedWebKitStart.c.)
        // Before anything opens a store: bring data over from the old sandbox container, once.
        SandboxMigration.runIfNeeded()
        ReadingDirection.mirrorWindowsIfNeeded()
    }

    var body: some Scene {
        WindowGroup(id: "browser") {
            WindowRoot(library: appDelegate.library)
                .followsReduceMotion()
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        // A new window fills the screen's free space (inside the menu bar and Dock), not a small box.
        // Restored windows get the same treatment in WindowSizing until the person sizes one.
        .defaultWindowPlacement { _, context in
            WindowPlacement(context.defaultDisplay.visibleRect.origin, size: context.defaultDisplay.visibleRect.size)
        }
        // Left to itself, SwiftUI answers a link from another app by opening a new window. Claim no
        // external events here, so links reach the app delegate and open as tabs instead.
        .handlesExternalEvents(matching: [])
        .commands { BrowserCommands(library: appDelegate.library, updates: appDelegate.updates) }

        // Safari-style toolbar tabs in a preferences title bar.
        Settings {
            SettingsView()
                .environment(appDelegate.library)
                .environment(appDelegate.updates)
                // The optional account (Settings › Sync); its sheets get it passed again explicitly.
                .environment(appDelegate.account)
                // Browsa Sync; nil in a build that can't sign in.
                .environment(appDelegate.sync)
        }
    }
}

/// One window: makes its `Browser` when it appears and lets it go when it closes.
private struct WindowRoot: View {
    let library: Library
    @State private var browser: Browser?
    /// The window's key, kept by SwiftUI with the window so it comes back with its own tabs.
    @SceneStorage("windowKey") private var windowKey = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Group {
            if let browser {
                BrowserWindow()
                    .environment(browser)
                    .focusedSceneValue(\.browser, browser)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onAppear {
            library.openWindowAction = { [openWindow] in openWindow(id: "browser") }
            library.openSettingsAction = { [openSettings] in openSettings() }
            if browser == nil {
                let saved = UUID(uuidString: windowKey).flatMap { key in library.windows.contains { $0.windowKey == key } ? nil : key }
                let key = saved ?? UUID()
                windowKey = key.uuidString
                browser = Browser(library: library, windowKey: key, isNewWindow: saved == nil)
            }
        }
        .onDisappear {
            if let browser { library.unregister(browser) }
        }
    }
}

extension FocusedValues {
    /// The browser in the key window, for the menu bar.
    @Entry var browser: Browser?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// WebKit is the only engine for now. Another one plugs in here (see docs/engines.md).
    lazy var library = AppDelegate.makeLibrary(archivesAtLaunch: !syncAtLaunch)
    /// Sparkle, in release builds only. Made with the delegate so it starts as the app launches.
    let updates = Updates()
    /// The optional Browsa account. Starts Clerk at launch only if this Mac has an account
    /// (docs/account.md); a signed-out Browsa makes no request.
    let account: AccountManager = {
        #if DEBUG
        AccountManager(allowsDevelopment: true)
        #else
        // A Release build refuses Clerk's development instance and the staging server outright.
        AccountManager(allowsDevelopment: false)
        #endif
    }()
    /// Browsa Sync (docs/sync.md): one for the app, however many windows. Made only in a build that can sign in,
    /// and only for a library that saves its state; it does nothing until this Mac is signed in. Nil in a
    /// build with no account configuration.
    lazy var sync: SyncCoordinator? = {
        guard account.isAvailable, library.savesState else { return nil }
        let files = SyncFiles(folder: Library.defaultSnapshotURL().deletingLastPathComponent())
        return SyncCoordinator(account: account, host: library, history: library.history, files: files)
    }()
    /// This Mac was signed in to Sync at launch: archiving waits until sync has caught up.
    private lazy var syncAtLaunch = account.isAvailable && account.presence.hasAccount
    private var wakeObserver: (any NSObjectProtocol)?
    private var pathMonitor: NWPathMonitor?
    private var touchMonitor: Any?

    /// The window in use, for the debug tour.
    var browser: Browser? { library.activeWindow }
    private var isClearingForQuit = false

    private static func makeLibrary(archivesAtLaunch: Bool) -> Library {
        #if SPIKE
        SpikeHarness.willMakeLibrary()
        #endif
        #if DEBUG
        // The snapshot tour starts from a fresh state and leaves the real one alone.
        if ProcessInfo.processInfo.environment["BROWSA_SNAPSHOT"] != nil || ProcessInfo.processInfo.environment["BROWSA_COLUMNS_CHECK"] != nil
            || ProcessInfo.processInfo.environment["BROWSA_DROP_CHECK"] != nil
            || ProcessInfo.processInfo.environment["BROWSA_AGENT_GATE_CHECK"] != nil
            || ProcessInfo.processInfo.environment["BROWSA_RADAR_CHECK"] != nil
            // tools/audio-bench: a fresh session, nothing restored or saved. A bench page left in the last session came
            // back and played alongside the new one (2026-11-16, "double looping").
            || AudioBench.isEnabled {
            return Library(engine: WebKitEngine(), history: HistoryStore(fileURL: nil), snapshotURL: nil)
        }
        #endif
        // Before WebKit starts its processes.
        #if DEBUG || BROWSA_CALL_RECORDING
        CallRecordings.applyAtLaunch()
        #endif
        let engine = WebKitEngine()
        let library = Library(engine: engine, archivesAtLaunch: archivesAtLaunch)
        // Calls (Meet, Zoom, Teams) run in ordinary WebKit tabs: on Browsa's WebKit where it's present, with its call
        // audio in the capture unit; elsewhere on Apple's WebKit. Closing one mid-call asks first.
        CallGuards.install(in: library)
        // Leaving a call's tab floats the call in a small window that follows you; see CallPiP.
        CallPiP.install(in: library)
        return library
    }
    private var keyMonitor: Any?
    private var archiveTimer: Timer?

    /// tools/audio-bench: open its page once a window is up (it can take a moment, and longer while the
    /// screen is locked). Progress goes to stderr, which the bench keeps.
    private func openAudioBenchPage(_ url: URL, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            let hasWindow = self.library.activeWindow != nil
            FileHandle.standardError.write(Data("AudioBench: attempt \(attempt), window \(hasWindow)\n".utf8))
            if let window = self.library.activeWindow {
                // A bench page from an earlier run comes back with the session: close it, or two pages play.
                for old in self.library.allTabs where old.url?.path == url.path && ["localhost", "127.0.0.1"].contains(old.url?.host ?? "") {
                    self.library.close(old)
                }
                // Make the page now: tabs normally get theirs when their view first draws, which doesn't
                // happen while the screen is locked.
                let tab = window.newTab(url: url, source: .link)
                _ = self.library.controller(for: tab)
                FileHandle.standardError.write(Data("AudioBench: opened \(url.absoluteString)\n".utf8))
            } else if attempt >= 20 {
                FileHandle.standardError.write(Data("AudioBench: no window, gave up\n".utf8))
            } else {
                self.openAudioBenchPage(url, attempt: attempt + 1)
            }
        }
    }

    /// tools/audio-bench: every `every` seconds, show a blank tab for 2 s and go back, as you might mid-call,
    /// to check the call's audio carries on when its tab isn't in front.
    private func scheduleAudioBenchTabSwitch(every: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + every) { [weak self] in
            guard let self, let window = self.library.activeWindow, let back = window.currentTab else { self?.scheduleAudioBenchTabSwitch(every: every); return }
            let blank = window.newTab(url: URL(string: "about:blank"), source: .link)
            FileHandle.standardError.write(Data("AudioBench: switched away from the call tab\n".utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                window.select(back)
                self.library.close(blank)
                FileHandle.standardError.write(Data("AudioBench: back on the call tab\n".utf8))
                self.scheduleAudioBenchTabSwitch(every: every)
            }
        }
    }

    /// SwiftUI's own object is `NSApp.delegate` and passes things on to this one, so scripts find it here.
    static weak var current: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppIconSwitcher.shared.start()
        Self.current = self
        BrowsaAppearance.apply()
        account.launch()
        startSync()
        SiteNotifications.shared.start(library: library)
        // tools/audio-bench opens its page at launch (test builds only; see AudioBench).
        if let url = AudioBench.launchURL { openAudioBenchPage(url, attempt: 0) }
        if let every = AudioBench.tabSwitchSeconds { scheduleAudioBenchTabSwitch(every: every) }
        // Sign-ins from the sandbox days, once. Pages that loaded before they're in reload.
        CookieImport.runIfNeeded { [weak self] in
            guard let library = self?.library else { return }
            for tab in library.allTabs { library.existingController(for: tab)?.page.reload() }
        }
        // Keys menus can't take: Cmd-= zooms (the menu shows Cmd-+), Close Tab's key closes the tab
        // rather than the window while a tab is open, and actions' second keys.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        #if SPIKE
        SpikeHarness.start(delegate: self)
        #endif
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["BROWSA_EXT_COMPAT_CHECK"] {
            Task { @MainActor in await ExtensionCompatCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_PILL_CHECK"] {
            Task { @MainActor in await PillCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_DROP_CHECK"] {
            Task { @MainActor in await DropCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_COLUMNS_CHECK"] {
            Task { @MainActor in await ColumnsCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        AccountCheck.runFromEnvironment(account)
        if let mode = ProcessInfo.processInfo.environment["BROWSA_MIGRATION_CHECK"] {
            Task { @MainActor in await MigrationCheck(mode: mode, delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_RADAR_CHECK"] {
            Task { @MainActor in await RadarCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_AGENT_GATE_CHECK"] {
            Task { @MainActor in await AgentGateCheck(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        if let dir = ProcessInfo.processInfo.environment["BROWSA_SNAPSHOT"] {
            Task { @MainActor in await SnapshotTour(directory: URL(fileURLWithPath: dir), delegate: self).run() }
        }
        #endif
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let library = self.library
                self.archiveStaleTabs()
                // Each extension is checked at most once every 20 hours.
                Task { await library.updateExtensions() }
            }
        }
        Task { await library.updateExtensions() }
    }

    /// Starts watching the account for Sync. With an account at launch, archiving (skipped when the library was
    /// made) runs once sync has caught up. While a client runs, waking from sleep or a network change reconnects at
    /// once instead of after the client's backoff; the watchers exist only then. With no account none of this is set up.
    private func startSync() {
        guard let sync else { return }
        sync.onRunningChanged = { [weak self] running in
            if running { self?.watchForReconnects() } else { self?.stopWatchingForReconnects() }
        }
        sync.launch()
        if syncAtLaunch { archiveStaleTabs() }
    }

    private func watchForReconnects() {
        guard let sync, wakeObserver == nil else { return }
        // A click or key press on a page tells sync the user is using that tab (so a tab that came from another
        // device starts sending its address again).
        touchMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.notePageTouched(event) }
            return event
        }
        TouchInput.shared.onTouch = { [weak self] window, point in self?.notePageTouched(in: window, at: point) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                         queue: .main) { [weak sync] _ in
            MainActor.assumeIsolated { sync?.nudge() }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak sync] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in sync?.nudge() }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
    }

    /// The tab whose page `event` landed on, if any, is the user's.
    private func notePageTouched(_ event: NSEvent) {
        guard let window = event.window else { return }
        notePageTouched(in: window, at: event.type == .keyDown ? nil : event.locationInWindow)
    }

    /// The same for a place in the window, a finger's included, or nil for wherever typing goes.
    private func notePageTouched(in window: NSWindow, at point: NSPoint?) {
        guard let sync, let browser = library.window(for: window) else { return }
        let target: NSView? = if let point {
            window.contentView.flatMap { content in
                // hitTest takes a point in the view's superview's coordinates.
                content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            }
        } else {
            window.firstResponder as? NSView
        }
        guard let target else { return }
        for tab in browser.shownTabs {
            guard let view = library.existingController(for: tab)?.page.view else { continue }
            if target === view || target.isDescendant(of: view) {
                sync.userInteracted(tabID: tab.id)
                return
            }
        }
    }

    private func stopWatchingForReconnects() {
        if let touchMonitor { NSEvent.removeMonitor(touchMonitor) }
        touchMonitor = nil
        TouchInput.shared.onTouch = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    /// Stale Today tabs go to the archive. With Sync on, only once caught up (from the account's last-active
    /// times); otherwise at once, as before.
    private func archiveStaleTabs() {
        let library = self.library
        if let sync { sync.whenCaughtUp { library.archiveStaleTabs() } } else { library.archiveStaleTabs() }
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers ?? ""
        // Sheets, the settings window and other windows keep their own keys.
        guard let window = event.window, window.attachedSheet == nil,
              let browser = library.window(for: window) else { return false }
        releaseKeysFromDeadPage(in: window, browser: browser)
        if flags == .command, key == "=" { browser.zoom(1); return true }
        let shortcuts = Shortcuts.shared
        // Pages that take ⌘S for themselves (Save in Docs, Notion, Figma…) would otherwise swallow
        // it before the menu sees it, so the sidebar and panel shortcuts are caught here first.
        if shortcuts.matches(.sidebar, event), browser.commandBar == nil {
            browser.toggleSidebar()   // no withAnimation: see toggleSidebar
            return true
        }
        if shortcuts.matches(.panel, event) {
            browser.togglePanel()
            return true
        }
        // A menu item shows one key; an action's other keys (⇧⌘] beside ⌥⌘↓) are handled here.
        if let action = shortcuts.isAlternate(event), action != .close {
            browser.perform(action)
            return true
        }
        if shortcuts.matches(.close, event) {
            if browser.commandBar != nil { browser.commandBar = nil; return true }
            if let tab = browser.currentTab {
                withAnimation(Motion.snappy) { browser.close(tab) }
                return true
            }
            return false
        }
        if shortcuts.matches(.comment, event), browser.commandBar == nil, browser.canComment {
            return comment(event, in: window, browser: browser)
        }
        if flags.isEmpty, event.keyCode == 53 {   // Escape
            // The comment tool, wherever the keyboard is: the page only hears Escape while it has the keys.
            if NotesUI.shared.picking.contains(browser.id) {
                withAnimation(Motion.snappy) { _ = NotesUI.shared.picking.remove(browser.id) }
                return true
            }
            // Choosing an area to capture: Escape calls it off, wherever the keyboard is.
            if browser.isSelectingCaptureArea { browser.isSelectingCaptureArea = false; return true }
            if browser.commandBar == nil, ZapPicker.stop(in: window) { return true }
            if browser.find != nil { browser.closeFind(); return true }
            if browser.isReaderShowing, browser.commandBar == nil { browser.closeReader(); return true }
            if browser.currentTab?.isLoading == true, browser.commandBar == nil { browser.stopLoading(); return false }
        }
        return false
    }

    /// The comment tool's key. It's a key that types (⌥C is "ç"), so anywhere else you're typing it's left
    /// alone: a text field of Browsa's other than the Notes composer, or a field, editor or terminal on the page. The page has to be
    /// asked, so its key is held for that moment and handed on if it was for the page after all.
    private func comment(_ event: NSEvent, in window: NSWindow, browser: Browser) -> Bool {
        var view = window.firstResponder as? NSView
        if let text = view as? NSText, text.isEditable {
            // The Notes composer is the one field where it's the tool's key: that's where the keyboard
            // lands after a pick, and "ç" there was never what was meant.
            guard NotesUI.shared.composerFocused.contains(browser.id) else { return false }
            browser.toggleCommentMode()
            return true
        }
        while let v = view, !(v is WKWebView) { view = v.superview }
        guard let web = view as? WKWebView else { browser.toggleCommentMode(); return true }
        // Another web view (an extension's panel, the Library): its key.
        guard let page = browser.currentController?.page, web === page.view || web.isDescendant(of: page.view) else { return false }
        Task { @MainActor in
            let typing = (try? await page.evaluate(NotePicker.isTypingScript, inWorld: "browsa.margin")) as? Bool ?? true
            if typing { web.keyDown(with: event) } else { browser.toggleCommentMode() }
        }
        return true
    }

    /// A web view keeps every key press while it's first responder, menu keys included, and hands
    /// the ones the page doesn't use back to the menus once the page has answered. A page whose process
    /// has crashed (Browsa's error page is over it) or hung never answers, so ⌘T, ⌘L, ⌘W, Try Again's
    /// Return, even ⌘Q did nothing. Then the window takes the keys instead, and the menus get them.
    /// A click on the page, or the next tab switch, gives the page the keys back.
    private func releaseKeysFromDeadPage(in window: NSWindow, browser: Browser) {
        var view = window.firstResponder as? NSView
        while let v = view, !(v is WKWebView) { view = v.superview }
        guard let web = view as? WKWebView else { return }
        let behindErrorPage = browser.shownTabs.contains { tab in
            guard tab.loadError != nil, let page = library.existingController(for: tab)?.page.view else { return false }
            return web.isDescendant(of: page)
        }
        guard behindErrorPage || !ProcessSampler.pageCanTakeKeys(web) else { return }
        window.makeFirstResponder(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Links from other apps, when Browsa is the default browser. Handled here so they open as
    /// tabs in the window in use rather than in a new window.
    func application(_ application: NSApplication, open urls: [URL]) {
        // Space Routing's rules come first. With little windows on (Settings › Tabs & Windows), the rest open in one.
        let asTabs = urls.filter { !library.openExternalInLittleWindow($0) }
        guard !asTabs.isEmpty else { return }
        for url in asTabs { library.openExternal(url) }
        // Launched to open a link (clicked in another app while Browsa was closed), SwiftUI makes no window of its own,
        // and only a window can ask it for one: the link waited for a window that never came. A reopen (what clicking
        // the Dock icon sends) makes SwiftUI open one, which then picks the link up.
        if library.openWindowAction == nil { Self.askForFirstWindow() }
    }

    /// Handoff: a page from your iPhone, iPad or another Mac.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb, let url = userActivity.webpageURL else { return false }
        library.openExternal(url)
        if library.openWindowAction == nil { Self.askForFirstWindow() }
        return true
    }

    static func askForFirstWindow() {
        let me = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                            targetDescriptor: me, returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        if let desc = reopen.aeDesc { _ = AESendMessage(desc, nil, AESendMode(kAENoReply), kAEDefaultTimeout) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Cmd-Q in the middle of a meeting would just drop you from it.
        if !isClearingForQuit, !CallGuards.confirmLeaving(CallGuards.tabsInCall(in: library), quitting: true) { return .terminateCancel }
        // From here the app is going: windows that close keep their tabs for next launch.
        library.isTerminating = true
        let clearing = library.clearDataOnQuit
        // With Sync running, what's waiting (settled pages, last-active times, history) is sent before quitting.
        let syncing = sync?.hasClient == true
        guard clearing || syncing, !isClearingForQuit else { return .terminateNow }
        // Clearing and sending are asynchronous; quit once they're done (or after a few seconds regardless).
        isClearingForQuit = true
        Task { @MainActor in
            if clearing {
                await library.clearHistory()
                await library.clearWebsiteData()
            }
            if syncing, let sync {
                library.saveNow()
                await sync.prepareToQuit()
            }
            replyToQuit()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            replyToQuit()
        }
        return .terminateLater
    }

    private var hasRepliedToQuit = false

    private func replyToQuit() {
        guard !hasRepliedToQuit else { return }
        hasRepliedToQuit = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A capture still open in its editor is saved to Downloads, as closing its window would have done.
        CaptureEditors.shared.saveOpenCaptures()
        library.saveNow()
        // The last pages visited may not have been written yet, and the app is gone once this returns.
        let saved = DispatchSemaphore(value: 0)
        let history = library.history
        Task.detached { await history.saveNow(); saved.signal() }
        _ = saved.wait(timeout: .now() + 2)
        library.margin.saveNow()
        library.agents.stop()
    }

    func applicationDidResignActive(_ notification: Notification) {
        library.saveInBackground()
    }
}
