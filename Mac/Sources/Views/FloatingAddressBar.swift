import SwiftUI
import BrowserCore

/// The address bar as a capsule floating over the top of the page (Settings › Tabs & Windows ›
/// Address bar), offered with the expanded sidebar instead of its own address pill. Back and
/// forward sit at its left end and reload at its right, and the pill's own controls — the site
/// menu, copy link, zoom, pinned extensions, the extensions menu — come along, so nothing the
/// sidebar pill offered is lost. Auto-hide tucks it away on scroll-down or idle; scrolling up,
/// the pointer at the top of the page, a tab switch or the command bar bring it back.
struct FloatingAddressBar: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    /// Idle seconds before auto-hide tucks the bar away.
    static let idleSeconds: TimeInterval = 4

    var body: some View {
        let tab = browser.currentTab
        let zoom = browser.currentZoom
        let isWelcome = Welcome.isWelcome(tab?.url) || LibraryPage.isLibrary(tab?.url)
        HStack(spacing: 2) {
            SidebarIconButton(symbol: "chevron.left", help: Shortcuts.shared.help("Back", .back), enabled: tab?.canGoBack == true) { browser.goBack() }
            SidebarIconButton(symbol: "chevron.right", help: Shortcuts.shared.help("Forward", .forward), enabled: tab?.canGoForward == true) { browser.goForward() }
            // The address itself: the site icon opens the site menu, the text the URL editor,
            // exactly as in the sidebar's pill.
            HStack(spacing: 6) {
                SiteMenu()
                let devServer = RadarStore.shared.server(for: tab?.url)
                if let devServer, devServer.isWorktree {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 10)).foregroundStyle(.secondary)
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
                Button { browser.copyCurrentLink() } label: { Image(systemName: "link") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(Shortcuts.shared.help("Copy Link", .copyLink))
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
            ExtensionsMenu()
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: 38)
        .frame(maxWidth: 560)
        .background {
            // With Liquid Glass on, the glass modifier below draws the capsule; otherwise a
            // frosted material keeps it readable over the page.
            if !browser.liquidGlass {
                Capsule().fill(.regularMaterial)
                Capsule().strokeBorder(.primary.opacity(0.1))
            }
        }
        .liquidGlass(browser.liquidGlass, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .contentShape(.capsule)
        .onHover { inside in
            hovering = inside
            if inside { browser.noteFloatingBarActivity() }
        }
        .animation(Motion.snappy, value: hovering)
        // Idle auto-hide: about once a second, ask the browser to tuck the bar away if nothing
        // has held it open. The task restarts whenever the bar is revealed.
        .task(id: browser.floatingBarHidden) {
            guard !browser.floatingBarHidden else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, !browser.floatingBarHidden else { return }
                browser.hideFloatingBarIfIdle(hovering: hovering, idleSeconds: Self.idleSeconds)
            }
        }
        // The command bar and a tab switch always bring the bar back.
        .onChange(of: browser.commandBar) { if browser.commandBar != nil { browser.revealFloatingBar() } }
        .onChange(of: browser.currentTab?.id) { browser.revealFloatingBar() }
    }
}
