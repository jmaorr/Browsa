import AppKit
import SwiftUI
import WebKit
import Observation
import BrowserCore
import BrowserEngine
import Suggest

/// A little window: one page in a small window of its own, with no sidebar and no place in any
/// Space's tab list. It's for a link from another app you only want to glance at (when "Open links
/// from other apps in a little window" is on in Settings › General), or a quick look-up (File ›
/// New Little Window). ⌘O moves what it shows into a Space as a tab; closing it forgets it.
/// Like Arc's Little Arc. The rules it follows are `LittleWindowRules`.
@MainActor @Observable
final class LittleWindow: NSObject, NSWindowDelegate, EnginePageDelegate {
    let page: any EnginePage
    /// The Space it's signed in as, and where ⌘O puts it.
    let spaceID: UUID
    /// What the address field shows while it's being typed in.
    var typed = ""
    var isEditingAddress = false

    @ObservationIgnored private weak var library: Library?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private var didClose = false

    /// makePage needs a delegate before `self` exists.
    private static let placeholder = PlaceholderDelegate()
    private final class PlaceholderDelegate: EnginePageDelegate {}

    init(url: URL?, space: Space, library: Library, alreadyOpen: Int) {
        self.library = library
        spaceID = space.id
        // The Space's profile, so the page is signed in the same way and can become a tab there.
        page = library.engine.makePage(options: PageOptions(profile: library.profile(for: space), url: url),
                                       delegate: LittleWindow.placeholder)
        super.init()
        page.delegate = self
        isEditingAddress = url == nil
        show(alreadyOpen: alreadyOpen)
    }

    var space: Space? { library?.regularSpaces.first { $0.id == spaceID } ?? library?.regularSpaces.first }

    private func show(alreadyOpen: Int) {
        let visible = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = LittleWindowRules.frame(in: visible, alreadyOpen: alreadyOpen)
        let w = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.tabbingMode = .disallowed
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        // The main window's shape: the unified style is what gives it the rounder corners.
        w.toolbarStyle = .unified
        w.collectionBehavior.insert(.fullScreenNone)
        // The bar draws the close, minimise and zoom buttons itself, in line with the address, as the sidebar does.
        for button in WindowButtonsView.titleBarButtons(of: w) { button.isHidden = true }
        w.minSize = LittleWindowRules.minimumSize
        w.contentView = NSHostingView(rootView: LittleWindowView(little: self))
        w.setFrame(frame, display: false)
        window = w
        updateTitle()
        watchKeys()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    /// The window's name in the Window menu and Mission Control (the title bar itself is hidden).
    private func updateTitle() {
        guard let window, !didClose else { return }
        withObservationTracking {
            let title = page.state.title
            window.title = title.isEmpty ? (page.state.url?.host() ?? String(localized: "Little Window")) : title
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.updateTitle() }
        }
    }

    /// The keys that would otherwise act on the main window's tab: with a little window in front,
    /// ⌘W closes it (not a tab behind it), and ⌘R, ⌘[, ⌘], ⌘L act on its page.
    private func watchKeys() {
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            switch key {
            case "o", "\r": self.openAsTab()
            case "w": self.close()
            case "r": self.page.reload()
            case "[": self.page.goBack()
            case "]": self.page.goForward()
            case "l": self.editAddress()
            default: return event
            }
            return nil
        }
    }

    func editAddress() {
        typed = page.state.url?.absoluteString ?? ""
        isEditingAddress = true
    }

    /// Return in the address field: an address, or a search with the engine from Settings.
    func go() {
        guard let library, let destination = LittleWindowRules.destination(for: typed) else { return }
        isEditingAddress = false
        switch destination {
        case .url(let url): page.load(url)
        case .search(let query): page.load(Bangs.resolve(query)?.url ?? library.settings.searchEngine.searchURL(for: query))
        }
        window?.makeFirstResponder(page.view)
    }

    /// ⌘O: what the window shows becomes a tab in its Space, and the window goes.
    func openAsTab() {
        guard let library, let url = page.state.url else { return }
        let space = space
        close()
        if let browser = library.activeWindow {
            browser.newTab(url: url, in: space, source: .link)
            NSApp.activate()
            browser.nsWindow?.makeKeyAndOrderFront(nil)
        } else {
            library.openWindow(.url(url))
            // No browser window has existed yet this launch, so nothing can open one: ask for the first.
            if library.openWindowAction == nil { AppDelegate.askForFirstWindow() }
        }
    }

    /// Whether there's a tab in front to put the page beside.
    var canOpenInSplit: Bool {
        guard let browser = library?.activeWindow, let tab = browser.currentTab else { return false }
        return !tab.isPrivate && !Welcome.isWelcome(tab.url) && browser.shownTabs.count < SplitStore.maxPanes
    }

    /// What the window shows opens beside the tab in front, and the window goes.
    func openInSplit() {
        guard canOpenInSplit, let browser = library?.activeWindow, let current = browser.currentTab, let url = page.state.url else { return }
        close()
        let tab = browser.newTab(url: url, in: browser.space(containing: current), source: .link, select: false)
        if browser.canSplit(with: tab) { browser.openInSplit(tab) } else { browser.select(tab) }
        NSApp.activate()
        browser.nsWindow?.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard !didClose else { return }
        if let window { window.close() } else { finish() }
    }

    private func finish() {
        guard !didClose else { return }
        didClose = true
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        page.close()
        library?.littleWindowClosed(self)
        // The window's view holds this object and this object holds the window: let go once the close is over,
        // or every closed little window would stay in memory.
        let closed = window
        window = nil
        DispatchQueue.main.async { closed?.contentView = nil }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) { finish() }

    // MARK: EnginePageDelegate

    /// Links stay in the window; a link that asks for a new tab gets one, in the window's Space.
    func page(_ page: any EnginePage, didScroll delta: Double) { PageSurface.pageScrolled() }

    func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
        guard request.wantsNewTab else { return .allow }
        openTab(request.url, select: request.wantsForeground)
        return .cancel
    }

    func page(_ page: any EnginePage, openedPopup popup: any EnginePage, url: URL?) -> (any EnginePageDelegate)? {
        if let url { openTab(url, select: true) }
        return nil
    }

    private func openTab(_ url: URL, select: Bool) {
        guard let library else { return }
        if let browser = library.activeWindow { browser.newTab(url: url, in: space, source: .link, select: select) }
        else { library.openWindow(.url(url)) }
    }

    func page(_ page: any EnginePage, httpsPolicyFor url: URL) -> HTTPSPolicy {
        library?.httpsPolicy(for: url, isPrivate: false) ?? .prefer
    }

    func page(_ page: any EnginePage, didFailWith error: NSError) {
        library?.askAboutUnencrypted(error, in: page, isPrivate: false)
    }

    func pageDidRequestClose(_ page: any EnginePage) { close() }

    func page(_ page: any EnginePage, show dialog: EngineDialog) async -> EngineDialogResponse {
        guard let window else { return .cancel }
        let alert = NSAlert()
        var field: NSTextField?
        switch dialog {
        case .alert(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: String(localized: "OK"))
        case .confirm(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: String(localized: "OK"))
            alert.addButton(withTitle: String(localized: "Cancel"))
        case .prompt(let host, let message, let defaultText):
            alert.messageText = host
            alert.informativeText = message
            let f = NSTextField(string: defaultText)
            f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = f
            field = f
            alert.addButton(withTitle: String(localized: "OK"))
            alert.addButton(withTitle: String(localized: "Cancel"))
        case .credentials:
            return .cancel
        }
        let answer = await alert.beginSheetModal(for: window)
        guard answer == .alertFirstButtonReturn else { return .cancel }
        if let field { return .text(field.stringValue) }
        return .ok
    }

    /// A site you've already answered for keeps its answer. A new question (camera, location…) isn't
    /// asked here: open the page as a tab (⌘O) to be asked.
    func page(_ page: any EnginePage, requestPermission permission: EnginePermission, host: String) async -> Bool {
        guard permission != .screen, let library else { return false }
        return library.sitePermissions(for: host, isPrivate: false)[permission.rawValue] ?? false
    }

    func page(_ page: any EnginePage, trusts certificate: ServerCertificate) -> Bool {
        library?.settings.trusts(certificate) ?? false
    }

    func page(_ page: any EnginePage, chooseFiles request: FileChooserRequest) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = request.allowsMultiple
        panel.canChooseDirectories = request.allowsDirectories
        panel.canChooseFiles = true
        guard let window else { return nil }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func page(_ page: any EnginePage, didStartDownload download: EngineDownload) {
        library?.add(download, from: nil)
    }
}

extension Library {
    /// A link from another app that a route sends here (`AirTrafficControl`), or any that no route or Space Routing
    /// rule claims when little windows are on.
    /// Returns false when the link should open as a tab instead.
    func openExternalInLittleWindow(_ url: URL) -> Bool {
        if let route = AirTrafficControl.shared.destination(for: url, spaces: regularSpaces) {
            guard route == .littleWindow else { return false }
            openLittleWindow(url)
            return true
        }
        let enabled = UserDefaults.standard.bool(forKey: LittleWindowRules.enabledKey)
        let routed = SpaceRouter.shared.space(for: url, in: self) != nil
        guard LittleWindowRules.opensLittleWindow(enabled: enabled, hasRoutingRule: routed, url: url) else { return false }
        openLittleWindow(url)
        return true
    }

    /// A new little window, on `url` or empty with its address field ready to type in.
    func openLittleWindow(_ url: URL? = nil) {
        // The Space links from other apps go to, as for a tab; otherwise the one in use.
        let current = activeWindow?.currentSpace
        guard let space = regularSpaces.first(where: { $0.id == settings.externalLinksSpaceID })
            ?? (current?.isPrivate == false ? current : nil) ?? regularSpaces.first else { return }
        littleWindows.append(LittleWindow(url: url, space: space, library: self, alreadyOpen: littleWindows.count))
    }

    func littleWindowClosed(_ little: LittleWindow) {
        littleWindows.removeAll { $0 === little }
    }
}

// MARK: - View

/// One page, edge to edge, under a bar in the page's own colour, so the window looks like the page and
/// nothing else: window buttons and navigation on the left, the address in the middle, and on the right
/// what keeps it (beside your tab, or as a tab of its own).
private struct LittleWindowView: View {
    let little: LittleWindow
    @FocusState private var addressFocused: Bool
    @State private var surface = PageSurface()

    var body: some View {
        VStack(spacing: 0) {
            bar
            PageHost(view: little.page.view, focusesPage: !little.isEditingAddress, radii: .flat(0))
                .overlay(alignment: .top) {
                    ProgressLine(isLoading: little.page.state.isLoading, progress: little.page.state.progress)
                }
                // An empty page is white, even in dark mode.
                .overlay { if little.page.state.url == nil { Color(nsColor: .textBackgroundColor) } }
        }
        .background(Color(nsColor: surface.color ?? .textBackgroundColor))
        .ignoresSafeArea()
        // Each page settles afresh.
        .task(id: "\(little.page.state.url?.absoluteString ?? "")-\(little.page.state.isLoading)") {
            await surface.follow(little.page.state.url == nil ? nil : little.page.view as? WKWebView)
        }
    }

    private var bar: some View {
        let state = little.page.state
        let hasPage = state.url != nil
        return PageColoredBar(surface: surface) {
            WindowButtons()
                .frame(width: WindowButtons.width, height: 28)
                .padding(.leading, 4)
            SidebarIconButton(symbol: "chevron.backward", help: String(localized: "Back (⌘[)"), enabled: state.canGoBack) { little.page.goBack() }
            SidebarIconButton(symbol: "chevron.forward", help: String(localized: "Forward (⌘])"), enabled: state.canGoForward) { little.page.goForward() }
            if state.isLoading {
                SidebarIconButton(symbol: "xmark", help: String(localized: "Stop")) { little.page.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: String(localized: "Reload (⌘R)"), enabled: hasPage) { little.page.reload() }
            }
        } middle: {
            address
        } trailing: {
            if little.canOpenInSplit {
                SidebarIconButton(symbol: "rectangle.split.2x1", help: String(localized: "Open Beside Your Tab"), enabled: hasPage) { little.openInSplit() }
            }
            SidebarIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: String(localized: "Open in \(little.space?.name ?? "Browsa") (⌘O)"), enabled: hasPage) {
                little.openAsTab()
            }
        }
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    /// The site; a click turns it into a field, as there's no command bar here.
    @ViewBuilder private var address: some View {
        @Bindable var little = little
        if little.isEditingAddress {
            TextField("Search or enter address", text: $little.typed)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($addressFocused)
                .onSubmit { little.go() }
                .onExitCommand { if little.page.state.url != nil { little.isEditingAddress = false } }
                // A turn later: a field that asks for the keys while its window is still being put together doesn't get them.
                .onAppear { DispatchQueue.main.async { addressFocused = true } }
                .padding(.horizontal, 10)
                .frame(maxWidth: 420)
                .frame(height: 28)
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: 8, style: .continuous))
        } else {
            PageBarAddress(url: little.page.state.url) { little.editAddress() }
                .help("Click to edit (⌘L)")
        }
    }
}
