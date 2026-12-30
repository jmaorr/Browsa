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
    /// The floating sidebar's corners.
    @State private var peekRadii = PageCardRadii.flat(PageCard.radius)

    var body: some View {
        @Bindable var browser = browser
        // Side-toolbar modes follow the window's docked choice and can peek from the left edge.
        // Only tab bar never has a sidebar column, even if an older saved dock flag says otherwise;
        // ⌘S switches to Single toolbar instead of docking a second tab strip.
        let docked = browser.isSidebarDocked && !browser.displayedShowsTopTabBar
        // Handoff: the page in front is offered to your other devices. Never a private one.
        let handoff = browser.currentTab.flatMap { t in t.isPrivate || t.url?.host() == nil || !["http", "https"].contains(t.url?.scheme) ? nil : t.url }
        VStack(spacing: 0) {
            // Multiple and Collapsed share the top navigation/address controls. Only tab bar uses
            // TopTabBar instead; the two tab strips are never rendered together. During a divider
            // drag every chrome view reads the same preview layout, so ownership changes once.
            if browser.displayedShowsTopControlsBar { CompactTopBar().transition(.identity) }
            if browser.displayedShowsTopTabBar { TopTabBar().transition(.identity) }
            // AppKit keeps the logical density while dragging; feeding it the preview would
            // call updateSidebarDensity and fight the divider's own frame updates.
            WindowColumns(browser: browser, sidebarDocked: docked, panelOpen: browser.panel != nil,
                          sidebarCompact: browser.tabDensity == .compact, tabLifted: browser.isDraggingTab)
        }
        .userActivity(NSUserActivityTypeBrowsingWeb, element: handoff) { url, activity in activity.webpageURL = url }
        .background { background }
        // A single page's beam is above both the page column and the window-level address bar, so
        // its upward falloff can reflect in the URL pill instead of being clipped at the page card.
        .overlay(alignment: .topLeading) {
            WindowProgressGlow(browser: browser, topChromeHeight: topChromeHeight)
        }
        // Swipes at the right edge open and close the right-hand panel, and by touch the left one brings out the sidebar.
        .overlay { PanelEdgeSwipe() }
        // Near that edge, a small handle says the panel is there; a click or a pull opens it.
        .overlay(alignment: .trailing) {
            if browser.panel == nil { PanelPullTab().ownCursorOverPage().transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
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
                    .ownCursorOverPage()
                    .padding(.top, barHeight)
            }
        }
        // Over the page's top-left corner, below any bar above the page, near the site icon it flies into.
        .overlay(alignment: .topLeading) {
            let barHeight = topChromeHeight
            BoostHint()
                .ownCursorOverPage()
                .modifier(BesideSidebar(docked: docked))
                .padding(.top, barHeight + PageCard.inset + 12)
        }
        // With tabs on top or a collapsed sidebar there's no room for the card in the window's own column.
        .overlay(alignment: .bottomLeading) {
            if browser.displayedShowsTopTabBar || browser.tabDensity == .compact {
                AnnouncementCard(isOverPage: true)
                    .frame(width: 260)
                    .ownCursorOverPage()
                    .modifier(BesideSidebar(docked: docked))
                    .padding(.bottom, PageCard.inset + 12)
            }
        }
        .overlay {
            if let mode = browser.commandBar {
                CommandBar(mode: mode)
                    .id(mode)
                    .ownCursorOverPage()
                    // Fade only: scaling here grew the dimming's edges too. The sheet settles in by itself.
                    .transition(.opacity)
            }
        }
        .overlay {
            if let phase = browser.intro {
                IntroOverlay(phase: phase)
                    .ownCursorOverPage()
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

    /// The space's colour and shade, over the window material. It tints the sidebar and the frame
    /// around the page, never the icons or the page itself.
    private var surface: (color: NSColor, opacity: Double, isDark: Bool) {
        SpacePalette.surface(for: browser.currentSpace, dark: colorScheme == .dark)
    }

    private var background: some View {
        ZStack {
            WindowMaterial(material: .sidebar)
            // Neutral until the intro reaches the sidebar, then the tint comes in.
            SurfaceTint(colours: SpacePalette.surfaceColors(for: browser.currentSpace, dark: colorScheme == .dark))
                .opacity(browser.isIntroHoldingSidebar ? 0 : surface.opacity)
                .animation(Motion.spring, value: browser.selectedSpaceID)
                .animation(.easeInOut(duration: 0.5), value: browser.isIntroHoldingSidebar)
            SurfaceGrain(amount: SpacePalette.grain(of: browser.currentSpace))
                .opacity(browser.isIntroHoldingSidebar ? 0 : 1)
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
                            SurfaceTint(colours: SpacePalette.surfaceColors(for: browser.currentSpace, dark: colorScheme == .dark)).opacity(surface.opacity)
                            SurfaceGrain(amount: SpacePalette.grain(of: browser.currentSpace))
                        }
                    }
                    // Let go of while a tab is dragged, so it can be taken out over the page.
                    .clipShape(PeekClip(radii: peekRadii, open: browser.isDraggingTab))
                    // Twice the width, as the clip keeps only its inner half.
                    .overlay(PageCardShape(radii: peekRadii).stroke(.primary.opacity(0.08), lineWidth: 2)
                        .clipShape(PageCardShape(radii: peekRadii)).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.2), radius: 16, x: 4)
                    .padding(PageCard.inset)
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
                    heldOpen: browser.isSidebarPeekHeld || browser.isDraggingTab
                        || (browser.isSidebarOutByTouch && TouchInput.shared.isInUse))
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
        let x = ReadingDirection.x(p.x, in: content.bounds.width)
        return x >= -1 && x <= width && p.y >= 0 && p.y <= content.bounds.height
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
        TouchInput.watch(window)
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

/// Keeps something at the page's leading edge. A modifier of its own: the sidebar's width changes on every frame
/// of a drag, and read in the window's body it would re-render the whole window.
private struct BesideSidebar: ViewModifier {
    @Environment(Browser.self) private var browser
    let docked: Bool

    func body(content: Content) -> some View {
        content.padding(.leading, (docked ? browser.effectiveSidebarWidth : 0) + PageCard.inset + 12)
    }
}

/// The part of the page beam's light above the page edge, drawn in the chrome. Its 40 pt region puts
/// the page's top edge 28 pt down and the beam's centre line 1 pt below that, as on the page; the
/// shader draws only what's above the edge, so the two layers meet without a seam.
private struct WindowProgressGlow: View {
    let browser: Browser
    let topChromeHeight: CGFloat

    var body: some View {
        GeometryReader { proxy in
            // Not with the integrated bar: the page's top edge, and its line, are under the bar.
            if !browser.displayedUsesIntegratedAddressBar, let tab = browser.currentTab, let span = browser.singlePageSpan(windowWidth: proxy.size.width) {
                ProgressLine(isLoading: tab.isLoading, progress: tab.estimatedProgress,
                             beamHeight: 40, coreY: 29, upwardOnly: true)
                    .id(tab.id)
                    .frame(width: span.upperBound - span.lowerBound, height: 40)
                    .offset(x: span.lowerBound, y: topChromeHeight + PageCard.inset - 28)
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

extension Browser {
    /// The single shown page's horizontal span in window coordinates: what the page beam runs along.
    /// Nil with two pages side by side, or before the window has a width.
    func singlePageSpan(windowWidth: CGFloat) -> ClosedRange<CGFloat>? {
        guard shownTabs.count == 1, windowWidth > 0 else { return nil }
        let docked = isSidebarDocked && !displayedShowsTopTabBar
        let leading = (docked ? effectiveSidebarWidth : 0) + PageCard.inset
        let trailing = (panel == nil ? 0 : panelWidth) + PageCard.inset
        return leading...max(leading, windowWidth - trailing)
    }
}

/// The floating sidebar's rounded card, or no edge at all while a dragged tab may leave it.
private struct PeekClip: Shape {
    let radii: PageCardRadii
    let open: Bool

    func path(in rect: CGRect) -> Path {
        open ? Path(rect.insetBy(dx: -10_000, dy: -10_000))
            : PageCardShape(radii: radii).path(in: rect)
    }
}

/// A slim bar that appears in the window's right edge, level with the pointer, while the panel is closed.
/// The whole edge beside it takes the click, so there's nothing to aim for: push the pointer to the right
/// and press. Pulling it left works too. The panel opens on the tool used last.
struct PanelPullTab: View {
    @Environment(Browser.self) private var browser
    @State private var near = false
    @State private var hovering = false
    @State private var pull: CGFloat = 0
    /// The pointer's height, from the top.
    @State private var level: CGFloat = 0
    @State private var reveal: Task<Void, Never>?

    /// How close to the edge brings it out.
    private static let reach: CGFloat = 56
    /// The strip that takes the click: the window's own margin, and a little of the page once the bar shows.
    private static let strip: CGFloat = 14

    var body: some View {
        ZStack(alignment: .trailing) {
            RightEdgeTracker { y in
                if let y {
                    // It appears where the pointer is, then follows it.
                    if near { withAnimation(Motion.snappy) { level = y } } else { level = y }
                }
                let inside = y != nil
                guard inside != near else { reveal?.cancel(); return }
                reveal?.cancel()
                // A moment's wait, so crossing the edge on the way out doesn't flash it.
                reveal = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(inside ? 60 : 220))
                    guard !Task.isCancelled else { return }
                    withAnimation(Motion.snappy) { near = inside }
                }
            }
            .frame(width: Self.reach)
            button
        }
        .frame(maxHeight: .infinity)
    }

    private var button: some View {
        let height: CGFloat = hovering ? 56 : 36
        let shows = near || pull > 0
        return Button { open() } label: {
            GeometryReader { geo in
                Capsule()
                    .fill(.white.opacity(hovering ? 1 : 0.8))
                    // Readable on a white page as well as on a dark one.
                    .shadow(color: .black.opacity(0.45), radius: 1.5)
                    .frame(width: (hovering ? 6 : 4) + pull / 4, height: height)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 2)
                    .offset(x: -pull / 2, y: min(max(12, level - height / 2), max(12, geo.size.height - height - 12)))
                    .opacity(shows ? 1 : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(width: shows ? Self.strip : PageCard.inset)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .onChanged { pull = min(40, max(0, -$0.translation.width * ReadingDirection.sign)) }
            .onEnded { _ in
                let far = pull > 16
                withAnimation(Motion.snappy) { pull = 0 }
                if far { open() }
            })
        .help(Shortcuts.shared.help(String(localized: "Show Tools"), .panel))
        .accessibilityLabel("Show Tools")
    }

    private func open() { if browser.panel == nil { browser.togglePanel() } }
}

/// The pointer's height over this strip, whatever view is on top of it, or nil once it leaves. Never takes a click.
private struct RightEdgeTracker: NSViewRepresentable {
    let onChange: (CGFloat?) -> Void

    func makeNSView(context: Context) -> Tracker { let v = Tracker(); v.onChange = onChange; return v }
    func updateNSView(_ view: Tracker, context: Context) { view.onChange = onChange }

    final class Tracker: NSView {
        var onChange: (CGFloat?) -> Void = { _ in }
        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        private func report(_ event: NSEvent) {
            // Not in the middle of a drag, such as the page's own scroll bar.
            if NSEvent.pressedMouseButtons == 0 { onChange(convert(event.locationInWindow, from: nil).y) }
        }

        override func mouseEntered(with event: NSEvent) { report(event) }
        override func mouseMoved(with event: NSEvent) { report(event) }
        override func mouseExited(with event: NSEvent) { onChange(nil) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
