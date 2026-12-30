import SwiftUI
import BrowserCore

/// The address bar as a rounded glass bar over the page, for when you want it. Nothing covers the page the rest
/// of the time: near its top a small handle shows, the one a split's panes have, and a click grows it into the
/// bar. Scrolling up a little way, or to the top, brings it out too. A click on the page, scrolling down or
/// Escape shrinks it back. Back, forward and reload sit at its left
/// end, and the sidebar pill's site, copy, zoom and extension controls come along.
struct FloatingAddressBar: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    /// A squircle rather than a pill.
    private static let radius: CGFloat = 13
    private static let height: CGFloat = 38
    private static let handle = CGSize(width: 34, height: 18)

    var body: some View {
        let open = browser.floatingBarOpen
        GeometryReader { geo in
            // Watches the pointer without taking it: the page keeps every hover and click.
            PageHoverTracker { point in browser.showFloatingHandle(point.map { $0.y < SplitPages.handleDepth } ?? false) }
                .overlay(alignment: .top) {
                    if open || browser.floatingHandleShown || !browser.addressBarAutoHide {
                        surface(open: open, width: min(560, max(200, geo.size.width - 32)))
                            .padding(.top, open ? 10 : 6)
                            // In from under the page's top edge, and back up behind it.
                            .transition(.offset(y: -16).combined(with: .scale(scale: 0.7, anchor: .top)).combined(with: .opacity))
                    }
                }
        }
        // What the bar shows would be another page's.
        .onChange(of: browser.currentTab?.id) { browser.setFloatingBar(open: false) }
        .onChange(of: browser.commandBar != nil) { _, showing in if showing { browser.setFloatingBar(open: false) } }
        .onAppear { UserScroll.watch() }
        .onDisappear { browser.resetFloatingBar() }
    }

    /// The handle and the bar are one piece of glass that changes size, so one grows out of the other. What's in the
    /// bar keeps the bar's full width all along and is uncovered, instead of being squeezed.
    private func surface(open: Bool, width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: open ? Self.radius : Self.handle.height / 2, style: .continuous)
        let isGlass = browser.liquidGlass(for: .addressBar)
        return Color.clear
            .frame(width: open ? width : Self.handle.width, height: open ? Self.height : Self.handle.height)
            .overlay {
                if open {
                    bar.frame(width: width, height: Self.height).transition(.blurReplace)
                } else {
                    Button { browser.setFloatingBar(open: true) } label: { PageHandleLabel() }
                        .buttonStyle(.plain)
                        .help("Show the full address bar")
                        .accessibilityLabel(Text("Show the full address bar"))
                        .transition(.blurReplace)
                }
            }
            .clipShape(shape)
            .background { if !isGlass { shape.fill(.regularMaterial) } }
            .liquidGlass(isGlass, in: shape, floats: true)
            .background { if open { OutsideClickWatcher { browser.setFloatingBar(open: false) } } }
            .contentShape(shape)
            .ownCursorOverPage()
            .onHover { hovering = $0 }
            .animation(Motion.snappy, value: hovering)
    }

    private var bar: some View {
        let tab = browser.currentTab
        return fullContent(tab: tab, zoom: browser.currentZoom,
                           isWelcome: Welcome.isWelcome(tab?.url) || BuiltInPage.isOne(tab?.url))
            .font(.system(size: 13))
            // The buttons sit 6 in from the bar's edge, so their corners are 6 less than its own.
            .environment(\.iconButtonRadius, Self.radius - 6)
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                ProgressLine(isLoading: tab?.isLoading == true, progress: tab?.estimatedProgress ?? 0,
                             beamHeight: Self.height, insideField: true)
                    .id(tab?.id)
                    .allowsHitTesting(false)
            }
    }

    private func fullContent(tab: BrowserTab?, zoom: Double, isWelcome: Bool) -> some View {
        HStack(spacing: 2) {
            SidebarIconButton(symbol: "chevron.backward", help: Shortcuts.shared.help(String(localized: "Back"), .back), enabled: tab?.canGoBack == true) { browser.goBack() }
            SidebarIconButton(symbol: "chevron.forward", help: Shortcuts.shared.help(String(localized: "Forward"), .forward), enabled: tab?.canGoForward == true) { browser.goForward() }
            if tab?.isLoading == true {
                SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Stop"), .stop)) { browser.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help(String(localized: "Reload"), .reload), enabled: tab?.url != nil) { browser.reload() }
            }
            // The address itself: the site icon opens the site menu, the text the URL editor,
            // exactly as in the sidebar's pill.
            HStack(spacing: 6) {
                SiteMenu()
                let devServer = RadarStore.shared.server(for: tab?.url)
                if let devServer, devServer.isWorktree {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .help(Text("Worktree of \(devServer.project), on localhost:\(String(devServer.port))"))
                }
                Text(AddressPill.title(for: tab))
                    .lineLimit(1)
                    .foregroundStyle(tab?.url == nil ? .secondary : .primary)
            }
            // Right after the address, in room kept free on both sides: the address stays put when the
            // button appears, and a long one stops short of it.
            .overlay(alignment: .trailing) {
                if hovering, tab?.url != nil, !isWelcome {
                    CopyLinkButton()
                        .fixedSize()
                        .offset(x: 30)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 30)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .onTapGesture { browser.showCommandBar(.editCurrent) }
            .help(Shortcuts.shared.help(String(localized: "Search or enter address"), .openLocation))
            if abs(zoom - 1) > 0.01 {
                Button("\(Int((zoom * 100).rounded()))%") { browser.zoom(0) }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Actual Size (⌘0)")
            }
            HStack(spacing: 6) {
                ForEach(browser.library.pinnedExtensions) { ext in
                    PinnedExtensionIcon(ext: ext, pillHovered: hovering)
                }
            }
            .padding(.horizontal, browser.library.pinnedExtensions.isEmpty ? 0 : 4)
            // TopTabBar already owns the extensions menu; the expanded sidebar needs it here.
            if !browser.showsTopTabBar { ExtensionsMenu() }
        }
    }
}

/// Whether the person is behind a scroll (fingers, the run-out of a flick, a mouse wheel), rather than the page.
@MainActor enum UserScroll {
    private static var last = Date.distantPast
    private static var monitor: Any?

    private static var lastTouch = Date.distantPast

    /// The page reports a scroll up to 50 ms after it, and later when it's busy. The run-out of a finger's flick isn't
    /// reported at all, so a finger counts for longer.
    static var isRecent: Bool { Date.now.timeIntervalSince(last) < 0.3 || Date.now.timeIntervalSince(lastTouch) < 1.5 }

    /// A finger moved up or down. It sends no scroll events (see `TouchInput`).
    static func noteTouch() { lastTouch = .now }

    static func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { note(event) }
            return event
        }
    }

    static func note(_ event: NSEvent) {
        if event.scrollingDeltaY != 0 { last = .now }
    }
}
