import SwiftUI
import AVFoundation
import BrowserCore
import Account
import SyncWiring

@main
struct BrowsaApp: App {
    @State private var browser = BrowsaApp.makeBrowser()
    /// The optional Browsa account (Settings › Sync). Starts Clerk at launch only if this device has an
    /// account (docs/account.md); a signed-out Browsa makes no request.
    @State private var account = BrowsaApp.makeAccount()
    /// Browsa Sync (docs/sync.md). Made only in a build that can sign in; it does nothing until this device is
    /// signed in. Nil in a build with no account configuration.
    @State private var sync: SyncCoordinator?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Playback (not the default ambient) so web audio ignores the silent switch, like Safari,
        // and keeps playing in the background. WebKit activates the session when media starts.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    /// Only a Debug build may use Clerk's development instance or the staging server.
    private static func makeAccount() -> AccountManager {
        #if DEBUG
        AccountManager(allowsDevelopment: true)
        #else
        AccountManager(allowsDevelopment: false)
        #endif
    }

    private static func makeBrowser() -> BrowserState {
        #if DEBUG
        if let browser = UITestSupport.makeBrowser() { return browser }
        #endif
        DuoLayout.shared.reveal.launched(
            hasSavedTabs: FileManager.default.fileExists(atPath: BrowserState.defaultSnapshotURL().path), isDuo: ThisDevice.isDuo)
        return BrowserState()
    }

    /// Makes the sync coordinator once, if this build can sign in at all. With no account on the device it only
    /// watches the account.
    private func startSync() {
        guard sync == nil, account.isAvailable else { return }
        let files = SyncFiles(folder: BrowserState.defaultSnapshotURL().deletingLastPathComponent())
        let coordinator = SyncCoordinator(account: account, host: browser, history: browser.history, files: files)
        sync = coordinator
        coordinator.launch()
    }

    /// Stale Today tabs go to the archive. With Sync on, only once caught up, so it works from the account's
    /// last-active times; with Sync off, at once, as before.
    private func archiveStaleTabs() {
        if let sync { sync.whenCaughtUp { browser.archiveStaleTabs() } } else { browser.archiveStaleTabs() }
    }

    /// Asks iOS for a little time to finish `work` after going to the background.
    private static func finishInBackground(_ work: @escaping @MainActor () async -> Void) {
        let task = BackgroundTask()
        task.id = UIApplication.shared.beginBackgroundTask(withName: "Browsa Sync") { MainActor.assumeIsolated { task.end() } }
        Task { @MainActor in
            await work()
            task.end()
        }
    }

    @MainActor private final class BackgroundTask {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    private var handoffURL: URL? {
        guard let tab = browser.currentTab, !tab.isPrivate, let url = tab.url, ["http", "https"].contains(url.scheme) else { return nil }
        return url
    }

    var body: some Scene {
        WindowGroup {
            AppRoot()
                .environment(browser)
                .environment(account)
                .environment(sync)
                .task {
                    account.launch()
                    #if DEBUG
                    // The account self-check (docs/account.md): launch with -BrowsaAccountCheck and read the
                    // console. It never prints the token, the user id or the email address.
                    if account.isAvailable, ProcessInfo.processInfo.arguments.contains("-BrowsaAccountCheck") {
                        print(await AccountSelfCheck.run(account))
                    }
                    #endif
                }
                .onAppear {
                    startSync()
                    archiveStaleTabs()
                }
                // Links opened from other apps once this is the default browser.
                .onOpenURL { url in
                    DuoLayout.shared.reveal.openedLink()
                    browser.openExternal(url)
                }
                // Handoff: the page in front is offered to your other devices, never a private one, and theirs open here.
                .userActivity(NSUserActivityTypeBrowsingWeb, element: handoffURL) { url, activity in activity.webpageURL = url }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { browser.openExternal(url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                browser.recoverPageOnScreen()
                if let sync {
                    sync.enterForeground()
                    browser.loadPendingRemotePageOnScreen()
                }
                archiveStaleTabs()
            // Still on screen, so the picture isn't blank. It's what the tab shows after a relaunch.
            case .inactive: if let tab = browser.currentTab { browser.captureThumbnail(of: tab) }
            case .background:
                browser.saveNow()
                if let sync { Self.finishInBackground { await sync.enterBackground() } }
            default: break
            }
        }
        .commands {
            // Everything here also shows in the hold-Cmd shortcut overlay.
            CommandGroup(after: .newItem) {
                Button("New Tab") { browser.presentNewTab() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Private Tab") {
                    browser.newTab(url: nil, isPrivate: true)
                    browser.presentAddressEditor()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Reopen Closed Tab") { browser.reopenClosedTab() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(browser.recentlyClosed.isEmpty)
                Button("Open Location") { browser.presentAddressEditor() }
                    .keyboardShortcut("l", modifiers: .command)
                Button("Command Bar") { browser.presentNewTab() }
                    .keyboardShortcut("k", modifiers: .command)
                Button("Close Tab") { if let t = browser.currentTab { browser.close(t) } }
                    .keyboardShortcut("w", modifiers: .command)
            }
            CommandMenu("Page") {
                Button("Back") { browser.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!(browser.currentTab?.canGoBack ?? false) && browser.tabToGoBackTo == nil)
                Button("Forward") { browser.goForward() }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!(browser.currentTab?.canGoForward ?? false))
                Button("Reload") { browser.reload() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Stop") { browser.stopLoading() }
                    .keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("Find on Page") { browser.findInPage() }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Zoom In") { browser.zoomPage(.bigger) }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Zoom Out") { browser.zoomPage(.smaller) }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Actual Size") { browser.zoomPage(.actualSize) }
                    .keyboardShortcut("0", modifiers: .command)
                Button(browser.currentTab?.url.map(browser.isFavorite) == true ? "Remove from Favourites" : "Add to Favourites") {
                    browser.toggleFavoriteForCurrentTab()
                }
                .keyboardShortcut("d", modifiers: .command)
                Button("Copy Link") { if let u = browser.currentTab?.url { browser.copyToPasteboard(u) } }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            CommandMenu("Tabs") {
                Button("Next Tab") { browser.selectAdjacentTab(1) }
                    .keyboardShortcut(.tab, modifiers: .control)
                Button("Previous Tab") { browser.selectAdjacentTab(-1) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                Button("Show All Tabs") { browser.isTabSwitcherPresented = true }
                    .keyboardShortcut("\\", modifiers: [.command, .shift])
                Divider()
                ForEach(1...9, id: \.self) { n in
                    Button(n == 9 ? "Last Tab" : "Tab \(n)") { browser.selectTab(number: n) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                }
                Divider()
                Button("Downloads") { browser.isDownloadsPresented = true }
                    .keyboardShortcut("j", modifiers: [.command, .option])
                Button("Settings") { browser.isSettingsPresented = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
