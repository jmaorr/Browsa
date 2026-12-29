import SwiftUI
import AppKit
import WebKit
import BrowserCore
import BrowserEngine
import Suggest

/// Peek: Shift-click (or Option-click) a link to read it in a card over the page, like Arc's Peek and
/// Zen's Glance, which it's still called in the code. Esc (or a click outside) puts it away; ⌘Return or
/// the expand button makes it a tab.
@MainActor @Observable
final class GlanceSession: Identifiable, EnginePageDelegate {
    let id = UUID()
    let page: any EnginePage
    let isPrivate: Bool
    @ObservationIgnored weak var browser: Browser?

    init(url: URL, isPrivate: Bool, browser: Browser) {
        self.isPrivate = isPrivate
        self.browser = browser
        // The space's profile, so the Glance is signed in the same way and can become a tab there.
        let profile = isPrivate ? BrowsingProfile.ephemeral : browser.library.profile(for: browser.currentSpace)
        page = browser.engine.makePage(options: PageOptions(profile: profile, url: url),
                                       delegate: GlanceSession.placeholder)
        page.delegate = self
    }

    /// makePage needs a delegate before `self` exists.
    private static let placeholder = PlaceholderDelegate()
    private final class PlaceholderDelegate: EnginePageDelegate {}

    var url: URL? { page.state.url }

    // Links inside the Glance stay in it; new windows become tabs.
    func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
        if request.wantsNewTab {
            browser?.newTab(url: request.url, isPrivate: isPrivate, source: .link, select: request.wantsForeground)
            return .cancel
        }
        return .allow
    }

    func page(_ page: any EnginePage, openedPopup popup: any EnginePage, url: URL?) -> (any EnginePageDelegate)? {
        if let url { browser?.newTab(url: url, isPrivate: isPrivate, source: .link) }
        return nil
    }

    func page(_ page: any EnginePage, httpsPolicyFor url: URL) -> HTTPSPolicy {
        browser?.library.httpsPolicy(for: url, isPrivate: isPrivate) ?? .prefer
    }

    func page(_ page: any EnginePage, didFailWith error: NSError) {
        browser?.library.askAboutUnencrypted(error, in: page, isPrivate: isPrivate)
    }

    func pageDidRequestClose(_ page: any EnginePage) { browser?.closeGlance() }

    /// Blocking already applies (same rules as tabs); say so when a cookie banner goes, as tabs do.
    func pageDidDeclineCookieBanner(_ page: any EnginePage) {
        browser?.showToast(String(localized: "Cookie banner declined"))
    }
}

extension Browser {
    func openGlance(_ url: URL, isPrivate: Bool) {
        glance?.page.close()
        glance = GlanceSession(url: url, isPrivate: isPrivate, browser: self)
    }

    func closeGlance() {
        glance?.page.close()
        glance = nil
    }

    /// Keeps it: a new tab for what the Glance shows now.
    func expandGlance() {
        guard let g = glance else { return }
        let url = g.url
        closeGlance()
        if let url { newTab(url: url, isPrivate: g.isPrivate, source: .link) }
    }
}

/// The page fills the card to its edges. What you do with it floats on top in glass: a column on the card's right
/// edge, and the address at the bottom, which shows for a moment and comes back when the pointer is near.
struct GlanceOverlay: View {
    @Environment(Browser.self) private var browser
    let glance: GlanceSession
    @State private var monitor: Any?
    /// The address stays while the pointer is by it, and for a while after a page opens.
    @State private var nearAddress = false
    @State private var justArrived = true
    @State private var overReload = false
    /// Which page the address was last shown for.
    private var host: String { glance.page.state.url?.host() ?? "" }

    private static let corner: CGFloat = 16

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .contentShape(.rect)
                .ownCursorOverPage()
                .onTapGesture { browser.closeGlance() }
            card
                .overlay(alignment: .bottom) { address.ownCursorOverPage() }
                .overlay(alignment: .topTrailing) {
                    // Half on the card, half off it.
                    buttons.ownCursorOverPage().padding(.top, 10).offset(x: PeekButton.size / 2)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 18)
        }
        // The dimming stays inside the page card's rounded corners.
        .clipShape(.rect(cornerRadius: PageCard.radius, style: .continuous))
        .task(id: host) {
            withAnimation(Motion.snappy) { justArrived = true }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { withAnimation(Motion.snappy) { justArrived = false } }
        }
        .onAppear(perform: watchKeys)
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Peek")
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { browser.closeGlance() }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        return PageHost(view: glance.page.view, focusesPage: true)
            .overlay(alignment: .top) {
                ProgressLine(isLoading: glance.page.state.isLoading, progress: glance.page.state.progress)
            }
            .frame(maxWidth: 1100)
            .clipShape(shape)
            .background {
                shape.fill(Color(nsColor: .textBackgroundColor)).shadow(color: .black.opacity(0.4), radius: 32, y: 14)
            }
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
    }

    private var buttons: some View {
        VStack(spacing: 8) {
            PeekButton(symbol: "xmark", help: String(localized: "Close (Esc)")) { browser.closeGlance() }
            PeekButton(symbol: "arrow.up.left.and.arrow.down.right", help: String(localized: "Open as a Tab (⌘Return)")) { browser.expandGlance() }
            if let tab = browser.currentTab, !Welcome.isWelcome(tab.url), browser.shownTabs.count < SplitStore.maxPanes {
                PeekButton(symbol: "rectangle.split.2x1", help: String(localized: "Open in Split View")) { browser.expandGlanceIntoSplit() }
            }
            // Only once there's somewhere to go.
            if glance.page.state.canGoBack {
                PeekButton(symbol: "chevron.backward", help: String(localized: "Back")) { glance.page.goBack() }
            }
            if glance.page.state.canGoForward {
                PeekButton(symbol: "chevron.forward", help: String(localized: "Forward")) { glance.page.goForward() }
            }
        }
        .animation(Motion.snappy, value: glance.page.state.canGoBack)
        .animation(Motion.snappy, value: glance.page.state.canGoForward)
    }

    /// Where you are, and Reload. Always up while a page loads or isn't secure.
    private var address: some View {
        let state = glance.page.state
        let secure = state.url?.scheme == "https"
        let shows = !host.isEmpty && (nearAddress || justArrived || state.isLoading || !secure)
        return HStack(spacing: 7) {
            Image(systemName: secure ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(secure ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .accessibilityLabel(secure ? String(localized: "Secure") : String(localized: "Not secure"))
            Text(state.url.map(URLNormalizer.displayHost) ?? "").font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.head)
                .help(state.url?.absoluteString ?? "")
            Button { if state.isLoading { glance.page.stopLoading() } else { glance.page.reload() } } label: {
                Image(systemName: state.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                    .background(.white.opacity(overReload ? 0.22 : 0), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.snappy) { overReload = h } }
            .help(state.isLoading ? String(localized: "Stop") : String(localized: "Reload"))
            .accessibilityLabel(state.isLoading ? String(localized: "Stop") : String(localized: "Reload"))
        }
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 32)
        .frame(maxWidth: 320)
        .fixedSize()
        .peekGlass(in: .capsule)
        .opacity(shows ? 1 : 0)
        .offset(y: shows || Motion.reduced ? 0 : 8)
        .allowsHitTesting(shows)
        .padding(.horizontal, 40).padding(.top, 24).padding(.bottom, 14)
        // Noticed in the space around it too, without taking the page's clicks there.
        .background(PointerNear { near in
            withAnimation(Motion.snappy) { nearAddress = near }
        })
    }

    /// Esc closes, ⌘Return keeps it as a tab, while this window is key.
    private func watchKeys() {
        let window = browser.nsWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window else { return event }
            if event.keyCode == 53 {
                MainActor.assumeIsolated { browser.closeGlance() }
                return nil
            }
            if event.keyCode == 36, event.modifierFlags.contains(.command) {
                MainActor.assumeIsolated { browser.expandGlance() }
                return nil
            }
            return event
        }
    }
}

/// Says when the pointer is over it, and lets every click through to the page below.
private struct PointerNear: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Sensor { Sensor() }
    func updateNSView(_ view: Sensor, context: Context) { view.onChange = onChange }

    static func dismantleNSView(_ view: Sensor, coordinator: ()) { view.stop() }

    /// Watches the pointer's moves in the window: the page under it takes the enter and leave events.
    final class Sensor: NSView {
        var onChange: ((Bool) -> Void)?
        private var monitor: Any?
        private var isNear = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseExited]) { [weak self] event in
                MainActor.assumeIsolated { self?.look(event) }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func look(_ event: NSEvent) {
            guard let window else { return }
            let near = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            guard near != isNear else { return }
            isNear = near
            onChange?(near)
        }
    }
}

/// A glass button on the card's edge.
private struct PeekButton: View {
    static let size: CGFloat = 38
    private static let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: Self.size, height: Self.size)
                // A see-through shade over the glass. Changing the glass's own tint makes macOS build it anew,
                // which flickers.
                .background(.black.opacity(hovering ? 0.38 : 0), in: Self.shape)
                .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .peekGlass(in: Self.shape)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}

private extension View {
    /// Clear glass, smoked: it lies over a page of any colour and over the dimmed one beside it, and white on it
    /// has to read on both.
    func peekGlass(in shape: some Shape) -> some View {
        foregroundStyle(.white)
            .glassEffect(.regular.tint(.black.opacity(0.5)), in: shape)
            .environment(\.colorScheme, .dark)
    }
}
