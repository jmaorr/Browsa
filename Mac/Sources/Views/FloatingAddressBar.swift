import SwiftUI
import BrowserCore

/// The address bar as a capsule floating over the page. Back/forward sit at its left end, reload at
/// its right, and the sidebar pill's site, copy, zoom and extension controls come along. Auto-hide
/// first shrinks it to a small site-and-reload capsule, then hides it completely; scrolling up,
/// hovering it, pointing at the page's top edge, a tab switch or the command bar brings it back.
struct FloatingAddressBar: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    /// Idle seconds before auto-hide starts the shrink-and-dismiss sequence.
    static let idleSeconds: TimeInterval = 2

    var body: some View {
        let tab = browser.currentTab
        let compact = browser.floatingBarCompact && browser.addressBarAutoHide && !browser.floatingBarHidden
        Group {
            if compact {
                compactContent(tab: tab)
                    .transition(.opacity)
            } else {
                fullContent(tab: tab, zoom: browser.currentZoom,
                            isWelcome: Welcome.isWelcome(tab?.url) || LibraryPage.isLibrary(tab?.url))
                    .transition(.opacity)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, compact ? 10 : 8)
        .frame(height: compact ? 32 : 38)
        .frame(width: compact ? 240 : nil)
        .frame(maxWidth: compact ? nil : 560)
        .background {
            // Apple's glass draws its own edge. The material fallback needs no competing stroke;
            // a soft offset shadow separates it from the page without making it look outlined.
            if !browser.liquidGlass(for: .addressBar) {
                Capsule().fill(.regularMaterial)
            }
        }
        .liquidGlass(browser.liquidGlass(for: .addressBar), in: Capsule())
        .shadow(color: .black.opacity(compact ? 0.08 : 0.10), radius: compact ? 6 : 12, y: compact ? 2 : 3)
        // The floating capsule uses the same loader in both its full and compact states.
        .overlay(alignment: .bottom) {
            let height: CGFloat = compact ? 32 : 38
            ProgressLine(isLoading: tab?.isLoading == true, progress: tab?.estimatedProgress ?? 0,
                         beamHeight: height, insideField: true)
                .clipShape(Capsule())
                .allowsHitTesting(false)
        }
        .contentShape(.capsule)
        .onHover { inside in
            hovering = inside
            // Touching the small capsule expands it before any of its controls can be used.
            if inside { browser.revealFloatingBar() }
            else { browser.noteFloatingBarActivity() }
        }
        .animation(Motion.dock, value: compact)
        .animation(Motion.snappy, value: hovering)
        .onAppear { browser.revealFloatingBar() }
        // Idle auto-hide: about once a second, ask the browser to start the two-stage dismissal.
        .task(id: browser.floatingBarHidden) {
            guard !browser.floatingBarHidden else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, !browser.floatingBarHidden else { return }
                browser.hideFloatingBarIfIdle(hovering: hovering, idleSeconds: Self.idleSeconds)
            }
        }
        // The command bar and a tab switch always bring the full bar back.
        .onChange(of: browser.commandBar) { if browser.commandBar != nil { browser.revealFloatingBar() } }
        .onChange(of: browser.currentTab?.id) { browser.revealFloatingBar() }
        // A same-tab navigation or reload is a page entry too, not just a tab-switch.
        .onChange(of: browser.currentTab?.loadGeneration) { browser.revealFloatingBar() }
        .onChange(of: browser.addressBarAutoHide) { _, enabled in
            if !enabled { browser.resetFloatingBar() }
        }
    }

    /// The short-lived intermediate state: enough context to know where the bar went, without a
    /// row of shrunken controls that would be impossible to read or hit.
    private func compactContent(tab: BrowserTab?) -> some View {
        HStack(spacing: 6) {
            SiteMenu()
            Text(AddressPill.title(for: tab))
                .lineLimit(1)
                .foregroundStyle(tab?.url == nil ? .secondary : .primary)
            Spacer(minLength: 0)
            if tab?.isLoading == true {
                SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help("Stop", .stop)) { browser.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help("Reload", .reload), enabled: tab?.url != nil) { browser.reload() }
            }
        }
        .contentShape(.rect)
        .onTapGesture { browser.revealFloatingBar() }
        .help("Show the full address bar")
    }

    private func fullContent(tab: BrowserTab?, zoom: Double, isWelcome: Bool) -> some View {
        HStack(spacing: 2) {
            SidebarIconButton(symbol: "chevron.left", help: Shortcuts.shared.help("Back", .back), enabled: tab?.canGoBack == true) { browser.goBack() }
            SidebarIconButton(symbol: "chevron.right", help: Shortcuts.shared.help("Forward", .forward), enabled: tab?.canGoForward == true) { browser.goForward() }
            // The address itself: the site icon opens the site menu, the text the URL editor,
            // exactly as in the sidebar's pill.
            HStack(spacing: 6) {
                SiteMenu()
                let devServer = RadarStore.shared.server(for: tab?.url)
                if let devServer, devServer.isWorktree {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .help(Text(verbatim: "Worktree of \(devServer.project), on localhost:\(devServer.port)"))
                }
                Text(AddressPill.title(for: tab))
                    .lineLimit(1)
                    .foregroundStyle(tab?.url == nil ? .secondary : .primary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            .onTapGesture { browser.showCommandBar(.editCurrent) }
            .help(Shortcuts.shared.help("Search or enter address", .openLocation))
            if hovering, tab?.url != nil, !isWelcome {
                CopyLinkButton()
                    .transition(.opacity)
            }
            if abs(zoom - 1) > 0.01 {
                Button("\(Int((zoom * 100).rounded()))%") { browser.zoom(0) }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Actual Size (⌘0)")
            }
            ForEach(browser.library.pinnedExtensions) { ext in
                PinnedExtensionIcon(ext: ext, pillHovered: hovering)
            }
            if tab?.isLoading == true {
                SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help("Stop", .stop)) { browser.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help("Reload", .reload), enabled: tab?.url != nil) { browser.reload() }
            }
            // TopTabBar already owns the extensions menu; the expanded sidebar needs it here.
            if !browser.showsTopTabBar { ExtensionsMenu() }
        }
    }
}
