import AppKit
import SwiftUI
import Observation
import BrowserCore
import BrowserEngine
import Suggest

/// A little window: one page in a small window of its own, with no sidebar and no place in any
/// Space's tab list. It's for a link from another app you only want to glance at (when "Open links
/// from other apps in a little window" is on in Settings › Tabs & Windows), or a quick look-up (File ›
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
            window.title = title.isEmpty ? (page.state.url?.host() ?? "Little Window") : title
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

    func pageDidRequestClose(_ page: any EnginePage) { close() }

    func page(_ page: any EnginePage, show dialog: EngineDialog) async -> EngineDialogResponse {
        guard let window else { return .cancel }
        let alert = NSAlert()
        var field: NSTextField?
        switch dialog {
        case .alert(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
        case .confirm(let host, let message):
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
        case .prompt(let host, let message, let defaultText):
            alert.messageText = host
            alert.informativeText = message
            let f = NSTextField(string: defaultText)
            f.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = f
            field = f
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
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
        guard let library else { return false }
        if library.settings.allowLocalCertificateErrors, LocalNetwork.contains(host: certificate.host) { return true }
        return library.settings.certificateExceptions[certificate.site] == certificate.fingerprint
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
    /// A link from another app, when little windows are on and no Space Routing rule claims it.
    /// Returns false when the link should open as a tab instead.
    func openExternalInLittleWindow(_ url: URL) -> Bool {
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

/// One row over the page, built from the main window's own parts so the two look like one app: the
/// sidebar's window buttons and icon buttons (28 pt row), its address pill (32 pt high, 9 pt corners),
/// the page card's 6 pt inset and 10 pt corners, and the Space's colour over the same window material.
private struct LittleWindowView: View {
    let little: LittleWindow
    @Environment(\.colorScheme) private var scheme
    @FocusState private var addressFocused: Bool
    @State private var hoveringAddress = false
    @State private var hoveringOpen = false

    private var surface: (color: NSColor, opacity: Double, isDark: Bool)? {
        little.space.map { SpacePalette.surface(for: $0, dark: scheme == .dark) }
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            PageHost(view: little.page.view, focusesPage: !little.isEditingAddress)
                .overlay(alignment: .top) {
                    ProgressLine(isLoading: little.page.state.isLoading, progress: little.page.state.progress)
                }
                .padding([.horizontal, .bottom], PageCard.inset)
        }
        // Dark or light text to suit the Space's colour, as in the sidebar.
        .environment(\.colorScheme, (surface?.isDark ?? (scheme == .dark)) ? .dark : .light)
        .background {
            ZStack {
                WindowMaterial(material: .sidebar)
                if let surface { Color(nsColor: surface.color).opacity(surface.opacity) }
            }
        }
        .ignoresSafeArea()
    }

    private var bar: some View {
        let state = little.page.state
        return HStack(spacing: 2) {
            WindowButtons()
                .frame(width: WindowButtons.width, height: 28)
            SidebarIconButton(symbol: "chevron.left", help: "Back (⌘[)", enabled: state.canGoBack) { little.page.goBack() }
            SidebarIconButton(symbol: "chevron.right", help: "Forward (⌘])", enabled: state.canGoForward) { little.page.goForward() }
            if state.isLoading {
                SidebarIconButton(symbol: "xmark", help: "Stop") { little.page.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: "Reload (⌘R)", enabled: state.url != nil) { little.page.reload() }
            }
            address.padding(.leading, 6)
            openButton.padding(.leading, 6)
        }
        // The sidebar's edges: 12 pt from the window's side, and the same gap above the pill as below it.
        .padding(.leading, 12)
        .padding(.trailing, PageCard.inset)
        .frame(height: 32)
        .padding(.vertical, PageCard.inset)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    /// The sidebar's address pill, editable in place: there's no command bar here.
    private var address: some View {
        @Bindable var little = little
        return Group {
            if little.isEditingAddress {
                TextField("Search or enter address", text: $little.typed)
                    .textFieldStyle(.plain)
                    .focused($addressFocused)
                    .onSubmit { little.go() }
                    .onExitCommand { if little.page.state.url != nil { little.isEditingAddress = false } }
                    // A turn later: a field that asks for the keys while its window is still being put together doesn't get them.
                    .onAppear { DispatchQueue.main.async { addressFocused = true } }
            } else {
                HStack(spacing: 8) {
                    if let url = little.page.state.url {
                        FaviconView(url: url, size: 16)
                        Text(URLNormalizer.displayHost(url)).lineLimit(1)
                    } else {
                        Text("Search or enter address").foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
                .onTapGesture { little.editAddress() }
                .help("Search or enter address (⌘L)")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(hoveringAddress || little.isEditingAddress ? 0.09 : 0.06),
                    in: .rect(cornerRadius: 9, style: .continuous))
        .onHover { hoveringAddress = $0 }
    }

    /// Keeps the page: a pill like the address, saying which Space it goes to.
    private var openButton: some View {
        let enabled = little.page.state.url != nil
        return Button { little.openAsTab() } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11, weight: .medium))
                Text("Open in \(little.space?.name ?? "Browsa")").lineLimit(1)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(.primary.opacity(hoveringOpen && enabled ? 0.09 : 0.06), in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .secondary : .quaternary)
        .disabled(!enabled)
        .onHover { hoveringOpen = $0 }
        .help("Open as a Tab (⌘O)")
        .fixedSize()
    }
}
