import SwiftUI
import AppKit
import BrowserCore

/// The window: sidebar and page on the space's tinted material, the command bar on top.
struct BrowserWindow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    /// Slides the hidden sidebar out once the pointer has rested at the window's edge for a moment.
    /// Cancelled if the pointer moves on first.
    @State private var peekReveal: Task<Void, Never>?

    var body: some View {
        @Bindable var browser = browser
        // Side-toolbar modes follow the window's docked choice and can peek from the left edge.
        // Only tab bar never has a sidebar column, even if an older saved dock flag says otherwise;
        // ⌘S switches to Single toolbar instead of docking a second tab strip.
        let docked = browser.isSidebarDocked && !browser.displayedShowsTopTabBar
        VStack(spacing: 0) {
            // Multiple and Collapsed share the top navigation/address controls. Only tab bar uses
            // TopTabBar instead; the two tab strips are never rendered together. During a divider
            // drag every chrome view reads the same preview layout, so ownership changes once.
            if browser.displayedShowsTopControlsBar { CompactTopBar().transition(.identity) }
            if browser.displayedShowsTopTabBar { TopTabBar().transition(.identity) }
            // AppKit keeps the logical density while dragging; feeding it the preview would
            // call updateSidebarDensity and fight the divider's own frame updates.
            WindowColumns(browser: browser, sidebarDocked: docked, panelOpen: browser.panel != nil,
                          sidebarCompact: browser.tabDensity == .compact)
        }
        .background { background }
        // A single page's beam is above both the page column and the window-level address bar, so
        // its upward falloff can reflect in the URL pill instead of being clipped at the page card.
        .overlay(alignment: .topLeading) {
            WindowProgressGlow(browser: browser, topChromeHeight: topChromeHeight)
        }
        // Two-finger swipes at the screen's right edge open and close the right-hand panel.
        .overlay { PanelEdgeSwipe() }
        .overlay(alignment: .leading) {
            // While the sidebar is undocked it peeks over the page from the left edge. In compact
            // mode the rail is the sidebar, so the peek slides the rail itself out — the same
            // strip the bar's button hides, never the full sidebar over it.
            // Under a window-level bar (Multiple or Collapsed) the peek starts below the bar,
            // so the card never covers the bar's traffic lights.
            // Only tab bar offers no edge peek: ⌘S switches to Single toolbar instead, so the
            // peek stays out of the way there.
            if !docked, !browser.displayedShowsTopTabBar {
                let barHeight = topChromeHeight
                peekingSidebar
                    .padding(.top, barHeight)
            }
        }
        // Over the page's top-left corner, below any bar above the page, near the site icon it flies into.
        .overlay(alignment: .topLeading) {
            let barHeight = topChromeHeight
            BoostHint()
                .padding(.leading, (docked ? browser.effectiveSidebarWidth : 0) + PageCard.inset + 12)
                .padding(.top, barHeight + PageCard.inset + 12)
        }
        .overlay {
            if let mode = browser.commandBar {
                CommandBar(mode: mode)
                    .id(mode)
                    // Fade only: scaling here grew the dimming's edges too. The sheet settles in by itself.
                    .transition(.opacity)
            }
        }
        .overlay {
            if let phase = browser.intro {
                IntroOverlay(phase: phase)
                    .transition(.identity)
            }
        }
        .animation(Motion.snappy, value: browser.commandBar)
        .animation(Motion.dock, value: browser.isSidebarDocked)
        // One layout value drives the window-level chrome and the columns together. Layout-owned
        // bars use explicit identity transitions: an outgoing native window-button host must not
        // remain alive beside the incoming sidebar's buttons while SwiftUI animates the frames.
        .animation(Motion.dock, value: browser.displayedLayout)
        .ignoresSafeArea()
        .background(WindowAccessor { window in configure(window) })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let window = note.object as? NSWindow, window === browser.nsWindow { browser.library.markActive(browser) }
        }
        // Full screen swaps the sidebar's traffic lights for the title bar's, and AppKit rebuilds the
        // title bar on the way in and out.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            fullScreenChanged(note, to: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            fullScreenChanged(note, to: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            fullScreenChanged(note, to: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            fullScreenChanged(note, to: false)
        }
        .sheet(item: Binding(
            get: { browser.activePrompt },
            // Dismissed without a button (Esc): answer it, so the page isn't left waiting.
            set: { if $0 == nil, browser.activePrompt != nil { browser.answer(.cancel) } })) { prompt in
            PromptSheet(prompt: prompt)
                .environment(browser)
        }
        .sheet(isPresented: $browser.isArchivePresented) {
            ArchiveSheet().environment(browser)
        }
        // A space switch must not dismiss the peek itself: swiping in the sidebar keeps it open
        // until a fresh hover-out, which the pointer timer above already handles.
        // The layout is shared by every window; each picks up its new layout's own docked choice.
        .onChange(of: browser.showsTopTabBar) { browser.adoptLayoutDockState() }
        // A space set to Light or Dark switches the window as you move to it, or as you change its theme.
        .onChange(of: SpacePalette.appearance(for: browser.currentSpace)?.name) {
            if let window = browser.nsWindow { configure(window) }
        }
    }

    /// Total window-level chrome above the page. The derived flags keep the bars mutually exclusive,
    /// but summing makes the overlay geometry correct if that ever changes.
    private var topChromeHeight: CGFloat {
        (browser.displayedShowsTopControlsBar ? CompactTopBar.outerHeight : 0)
            + (browser.displayedShowsTopTabBar
               ? TopTabBar.height(for: browser.displayedAddressBarPlacement) : 0)
    }

    /// The space's colour and shade over the window material. It tints the sidebar and the frame
    /// around the page, never the icons or the page itself.
    private var surface: (color: NSColor, opacity: Double, isDark: Bool) {
        SpacePalette.surface(for: browser.currentSpace, dark: colorScheme == .dark)
    }

    private var background: some View {
        ZStack {
            WindowMaterial(material: .sidebar)
            // Neutral until the intro reaches the sidebar, then the tint comes in.
            Color(nsColor: surface.color)
                .opacity(browser.isIntroHoldingSidebar ? 0 : surface.opacity)
                .animation(Motion.spring, value: browser.selectedSpaceID)
                .animation(.easeInOut(duration: 0.5), value: browser.isIntroHoldingSidebar)
        }
        .ignoresSafeArea()
    }

    /// With the sidebar hidden, pointing at the window's left edge slides it over the page, like Arc.
    @ViewBuilder private var peekingSidebar: some View {
        ZStack(alignment: .leading) {
            Color.clear
                .frame(width: 10)
                .contentShape(.rect)
                .onHover { inside in
                    peekReveal?.cancel()
                    guard inside, !browser.isSidebarPeeking else { return }
                    peekReveal = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(SidebarPeek.revealDwell))
                        // Still at the edge, not just crossing it on the way somewhere else.
                        guard !Task.isCancelled, !browser.isSidebarPeeking, pointerInLeftEdge(width: 10) else { return }
                        withAnimation(Motion.peek) { browser.isSidebarPeeking = true }
                    }
                }
            if browser.isSidebarPeeking {
                Sidebar(isFloating: true)
                    .spaceContrast()
                    // The rail peeks at the rail's width, the full sidebar at its own.
                    .frame(width: browser.effectiveSidebarWidth)
                    .background {
                        ZStack {
                            WindowMaterial(material: .popover)
                            Color(nsColor: surface.color).opacity(surface.opacity)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.2), radius: 16, x: 4)
                    .padding(6)
                    .contentShape(.rect)
                    .transition(.move(edge: .leading))
            }
        }
        .frame(maxHeight: .infinity)
        // While the sidebar is out, look at where the pointer is several times a second and slide the
        // sidebar back once nothing has held it open for a moment. Hover events can't be trusted for
        // this: the sidebar only hears "left" if the pointer went into it first, and a pointer that
        // brushed the edge and moved on never did, which used to leave the sidebar stuck open.
        .task(id: browser.isSidebarPeeking) {
            guard browser.isSidebarPeeking else { return }
            var away: TimeInterval = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(SidebarPeek.checkEvery))
                guard !Task.isCancelled, browser.isSidebarPeeking else { return }
                let holds = SidebarPeek.Holds(
                    // The sidebar (or rail) plus its margin.
                    pointerInside: pointerInLeftEdge(width: browser.effectiveSidebarWidth + 12),
                    popoverOpen: sidebarPopoverOpen,
                    // A menu or a drag runs the main run loop in this mode until it ends.
                    tracking: RunLoop.main.currentMode == .eventTracking,
                    heldOpen: browser.isSidebarPeekHeld)
                away = SidebarPeek.away(after: holds, previous: away, step: SidebarPeek.checkEvery)
                if SidebarPeek.shouldHide(away: away) {
                    withAnimation(Motion.peek) { browser.isSidebarPeeking = false }
                    return
                }
            }
        }
    }

    /// Whether the pointer is within `width` of the window's left edge, at any height. This is where
    /// the pointer really is, rather than what the last hover event said. In full screen the pointer
    /// rests against the screen's edge, in the gap beside the floating sidebar, so the edge itself
    /// counts as inside.
    private func pointerInLeftEdge(width: CGFloat) -> Bool {
        guard let window = browser.nsWindow, let content = window.contentView else { return false }
        let p = window.mouseLocationOutsideOfEventStream
        return p.x >= -1 && p.x <= width && p.y >= 0 && p.y <= content.bounds.height
    }

    /// A popover from the sidebar (extensions, say) is open. It reaches past the sidebar, and hiding
    /// the sidebar under it would pull away its anchor.
    private var sidebarPopoverOpen: Bool {
        // Only popovers: in full screen the window also has AppKit's drop-down title bar as a child.
        browser.nsWindow?.childWindows?.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } == true
    }

    private func configure(_ window: NSWindow) {
        if browser.nsWindow !== window {
            browser.nsWindow = window
            // Each window keeps its own place; SwiftUI restores the frames.
            window.tabbingMode = .disallowed
            // Closing the window is what archives its tabs. SwiftUI's onDisappear can come late or
            // not at all, so listen to AppKit directly.
            browser.closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak browser] _ in
                MainActor.assumeIsolated { if let browser { browser.library.unregister(browser) } }
            }
            let other = browser.library.windows.first { $0 !== browser }?.nsWindow
            WindowSizing.attach(window, isNew: browser.isNewWindow, like: other)
        }
        // Only what changed: this runs on every update of the window's view, and resetting title bar
        // properties makes AppKit lay the title bar out again (in full screen, a visible flicker).
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if window.isMovableByWindowBackground { window.isMovableByWindowBackground = false }
        // The sidebar draws its own traffic lights (WindowButtons), which move with it, so in a window
        // the title bar's are hidden. In full screen the title bar's also drop down with the menu
        // bar, as in every app. AppKit rebuilds the title bar on the way in and out, so this runs then too.
        let fullScreen = window.styleMask.contains(.fullScreen) || browser.isFullScreen
        // Found while in a window, and kept: full screen moves the same buttons elsewhere.
        if !window.styleMask.contains(.fullScreen) {
            let found = WindowButtonsView.titleBarButtons(of: window)
            if found.count == 3 { browser.titleBarButtons = found }
        }
        for button in browser.titleBarButtons where button.isHidden == fullScreen {
            button.isHidden = !fullScreen
        }
        // A space set to Light or Dark keeps the whole window that way, sites included (WebKit follows
        // the view's appearance for prefers-color-scheme). Set on the content view, not the window: SwiftUI
        // resets NSWindow.appearance on its next update, which left a space stuck in Dark after going back
        // to Auto (the window read nil again, so nothing changed, while the views kept the dark scheme).
        let appearance = SpacePalette.appearance(for: browser.currentSpace)
        guard let content = window.contentView else { return }
        if content.appearance?.name != appearance?.name {
            // Cross-fade rather than snap, moving between a light space and a dark one.
            if window.isVisible, let layer = window.contentView?.superview?.layer ?? window.contentView?.layer {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.3
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "appearance")
            }
            content.appearance = appearance
        }
    }

    private func fullScreenChanged(_ note: Notification, to fullScreen: Bool) {
        guard let window = note.object as? NSWindow, window === browser.nsWindow else { return }
        if browser.isFullScreen != fullScreen { browser.isFullScreen = fullScreen }
        configure(window)
        // AppKit finishes moving the title bar after the notification; check the buttons once more.
        DispatchQueue.main.async { configure(window) }
    }
}

/// The single-page reflection at window level. Its 24 pt drawing region puts the page's top edge
/// 12 pt down from the region's top; the shader draws only a short, quiet pool into the chrome.
private struct WindowProgressGlow: View {
    let browser: Browser
    let topChromeHeight: CGFloat

    var body: some View {
        GeometryReader { proxy in
            if browser.shownTabs.count == 1, let tab = browser.currentTab {
                let docked = browser.isSidebarDocked && !browser.displayedShowsTopTabBar
                let leading = (docked ? browser.effectiveSidebarWidth : 0) + PageCard.inset
                let trailing = (browser.panel == nil ? 0 : browser.panelWidth) + PageCard.inset
                let width = max(0, proxy.size.width - leading - trailing)
                ProgressLine(isLoading: tab.isLoading, progress: tab.estimatedProgress,
                             beamHeight: 24, coreY: 12, upwardOnly: true)
                    .frame(width: width, height: 24)
                    .offset(x: leading, y: topChromeHeight + PageCard.inset - 12)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A new window (⌘N) takes the size of the window you were using, nudged down and right like a
/// cascade, or fills the screen's free space when no other window is open. Restored windows fill
/// the screen until the person sizes a window themselves; after that, SwiftUI's saved frames stand.
@MainActor
enum WindowSizing {
    private static let key = "windowSizedByPerson"
    private static var observing = false

    static func attach(_ window: NSWindow, isNew: Bool, like other: NSWindow?) {
        if !observing {
            observing = true
            NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: nil, queue: .main) { _ in
                UserDefaults.standard.set(true, forKey: key)
            }
        }
        guard isNew || !UserDefaults.standard.bool(forKey: key) else { return }
        // After SwiftUI has put back the saved frame (or placed the new window).
        Task { @MainActor in
            guard !window.styleMask.contains(.fullScreen) else { return }
            if isNew, let other, other !== window, !other.styleMask.contains(.fullScreen), let screen = other.screen {
                var frame = other.frame.offsetBy(dx: 24, dy: -24)
                if !screen.visibleFrame.contains(frame) { frame = other.frame }
                window.setFrame(frame, display: true, animate: false)
                return
            }
            guard let screen = other?.screen ?? window.screen ?? NSScreen.main else { return }
            window.setFrame(screen.visibleFrame, display: true, animate: false)
        }
    }
}
