import SwiftUI
import AppKit
import WebKit
import BrowserCore
import Suggest

/// The colour along a page's top edge, for a bar that sits right above the page and should look like
/// part of it (the integrated address bar, a little window's bar, Peek's).
@MainActor @Observable
final class PageSurface {
    private(set) var color: NSColor?
    var isDark: Bool { SpacePalette.luminance(color ?? .textBackgroundColor) < 0.5 }

    /// When a page last scrolled, which is when a settled page's top edge usually changes.
    private static var lastScroll = ContinuousClock.now
    static func pageScrolled() { lastScroll = .now }

    /// Follows the page for as long as the task runs: closely while it loads and settles, then after a
    /// scroll and with a rare look besides, so a header that changes colour takes the bar along. Each look
    /// is a snapshot of the page, so a page at rest gets few, and none while another app is in front.
    func follow(_ web: WKWebView?) async {
        guard let web else { color = nil; return }
        let start = ContinuousClock.now
        var isFirst = true
        var lastLook: ContinuousClock.Instant?
        while !Task.isCancelled {
            let settling = ContinuousClock.now - start < .seconds(4)
            // For a second after a scroll too: a header that fades in is still changing when the scroll ends.
            let scrolled = ContinuousClock.now - Self.lastScroll < .seconds(1)
            let due = lastLook.map { settling || scrolled || Self.lastScroll > $0 || (NSApp.isActive && ContinuousClock.now - $0 > .seconds(2)) } ?? true
            if due, let window = web.window, window.occlusionState.contains(.visible), web.bounds.width > 1 {
                lastLook = .now
                if let (found, share) = await Self.topEdge(of: web), !Task.isCancelled {
                    // One colour along most of the edge. A photo scrolling past isn't, and the bar
                    // keeps what it had rather than flicker along with it.
                    if share > 0.6 || (isFirst && color == nil) { set(found) }
                    isFirst = false
                }
            }
            try? await Task.sleep(for: .milliseconds(settling ? 120 : 300))
        }
    }

    private func set(_ next: NSColor) {
        if let color, Self.distance(color, next) < 0.01 { return }
        withAnimation(color == nil ? nil : .easeOut(duration: 0.18)) { color = next }
    }

    private static func distance(_ a: NSColor, _ b: NSColor) -> Double {
        abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
    }

    /// The middle colour of the page's top two points, and how much of the edge is close to it.
    private static func topEdge(of web: WKWebView) async -> (NSColor, Double)? {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: web.bounds.width, height: 2)
        configuration.afterScreenUpdates = false
        guard let image = try? await web.takeSnapshot(configuration: configuration)
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = 96
        var pixels = [UInt8](repeating: 0, count: width * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: 1))
            return true
        }
        guard drawn else { return nil }
        func channel(_ c: Int) -> [Int] { (0..<width).map { Int(pixels[$0 * 4 + c]) } }
        let r = channel(0), g = channel(1), b = channel(2)
        let middle = [r, g, b].map { $0.sorted()[width / 2] }
        let near = (0..<width).filter { abs(r[$0] - middle[0]) + abs(g[$0] - middle[1]) + abs(b[$0] - middle[2]) < 30 }.count
        let color = NSColor(srgbRed: CGFloat(middle[0]) / 255, green: CGFloat(middle[1]) / 255, blue: CGFloat(middle[2]) / 255, alpha: 1)
        return (color, Double(near) / Double(width))
    }
}

/// The address bar as part of the page: a plain bar across the card's top, in the colour of the page's
/// own top edge, with the site and the page's title. In Split View each pane has its own.
struct IntegratedAddressBar: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab?
    /// The tab the site menu and extensions act on. Other panes show only their own navigation.
    let isFront: Bool
    let corners: PageCardRadii
    @State private var surface = PageSurface()
    @State private var hovering = false

    static let height: CGFloat = 40

    private var web: WKWebView? {
        guard let tab, !Welcome.isWelcome(tab.url), !BuiltInPage.isOne(tab.url), tab.loadError == nil else { return nil }
        return browser.library.existingController(for: tab)?.page.view as? WKWebView
    }

    var body: some View {
        HStack(spacing: 2) {
            SidebarIconButton(symbol: "chevron.backward", help: Shortcuts.shared.help(String(localized: "Back"), .back), enabled: tab?.canGoBack == true) {
                act { browser.goBack() }
            }
            SidebarIconButton(symbol: "chevron.forward", help: Shortcuts.shared.help(String(localized: "Forward"), .forward), enabled: tab?.canGoForward == true) {
                act { browser.goForward() }
            }
            if tab?.isLoading == true {
                SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Stop"), .stop)) { act { browser.stopLoading() } }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help(String(localized: "Reload"), .reload), enabled: tab?.url != nil) {
                    act { browser.reload() }
                }
            }
            // The site menu: the lock and the site's icon, right before its address.
            if isFront { SiteMenu().fixedSize().padding(.leading, 8) }
            address
            if isFront { controls }
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(Color(nsColor: surface.color ?? .textBackgroundColor), in: PageCardShape(radii: corners))
        // Text that reads on the page's colour, whatever the window's appearance.
        .environment(\.colorScheme, surface.color.map { _ in surface.isDark ? .dark : .light } ?? windowScheme)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .task(id: "\(tab?.id.uuidString ?? "")-\(tab?.loadGeneration ?? 0)-\(tab?.isLoading == true)-\(web == nil)") {
            await surface.follow(web)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Address Bar")
    }

    @Environment(\.colorScheme) private var windowScheme

    /// The site, then the page's title behind a slash, quieter.
    private var address: some View {
        let site = AddressPill.title(for: tab)
        let title = tab?.displayTitle ?? ""
        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text(site)
                    .foregroundStyle(tab?.url == nil ? .secondary : .primary)
                    .layoutPriority(1)
                if tab?.url != nil, !title.isEmpty, title != site {
                    Text("/").foregroundStyle(.tertiary)
                    Text(title).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            if isFront, hovering, tab?.url != nil, !Welcome.isWelcome(tab?.url), !BuiltInPage.isOne(tab?.url) {
                CopyLinkButton().fixedSize().transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.leading, isFront ? 5 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { act { browser.showCommandBar(.editCurrent) } }
        .help(Shortcuts.shared.help(String(localized: "Search or enter address"), .openLocation))
    }

    private var controls: some View {
        HStack(spacing: 6) {
            let zoom = browser.currentZoom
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
            // The top tab bar has its own.
            if !browser.showsTopTabBar { ExtensionsMenu() }
        }
        .fixedSize()
    }

    /// On this pane's tab: one that isn't in front comes to the front first.
    private func act(_ action: () -> Void) {
        if let tab, !isFront { browser.select(tab) }
        action()
    }
}

/// A bar along the top of a small page (Peek, a little window) in the page's own colour: buttons on the
/// left and right, and something in the middle that stays in the middle as long as there's room.
struct PageColoredBar<Leading: View, Middle: View, Trailing: View>: View {
    let surface: PageSurface
    @ViewBuilder var leading: Leading
    @ViewBuilder var middle: Middle
    @ViewBuilder var trailing: Trailing
    @State private var leadingWidth: CGFloat = 0
    @State private var trailingWidth: CGFloat = 0
    @Environment(\.colorScheme) private var windowScheme

    var body: some View {
        let side = max(leadingWidth, trailingWidth) + 8
        ZStack {
            middle.padding(.horizontal, side)
            HStack(spacing: 2) {
                HStack(spacing: 2) { leading }
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leadingWidth = $0 }
                Spacer(minLength: 0)
                HStack(spacing: 2) { trailing }
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: IntegratedAddressBar.height)
        .background(Color(nsColor: surface.color ?? .textBackgroundColor))
        .environment(\.colorScheme, surface.color.map { _ in surface.isDark ? .dark : .light } ?? windowScheme)
    }
}

/// The site in the middle of such a bar, with a link icon that copies the address.
struct PageBarAddress: View {
    let url: URL?
    /// What a click on the name does, when there's something to do.
    var edit: (() -> Void)?
    @State private var copied = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if let url {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "link")
                        .font(.system(size: 11, weight: .medium))
                        .contentTransition(Motion.reduced ? .identity : .symbolEffect(.replace))
                        .frame(width: 22, height: 22)
                        .background(.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 6, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help(copied ? String(localized: "Copied") : String(localized: "Copy Link"))
                .accessibilityLabel("Copy Link")
                Text(LocalSites.isOn && LocalSites.isLocal(url) ? LocalSites.address(url) : URLNormalizer.displayHost(url)).lineLimit(1).truncationMode(.middle)
                    .contentShape(.rect)
                    .onTapGesture { edit?() }
            } else {
                Text("Search or enter address").onTapGesture { edit?() }
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private func copy() {
        guard let url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        withAnimation(Motion.snappy) { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(Motion.snappy) { copied = false }
        }
    }
}
