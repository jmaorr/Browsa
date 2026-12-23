import SwiftUI
import BrowserCore

/// How Browsa uses the iPhone Duo's screen, kept on this device. No other device has the choice: an iPhone or
/// iPad without the Duo's side bar ignores it, even with the setting restored from a Duo's backup.
@MainActor @Observable final class DuoLayout {
    static let shared = DuoLayout()

    private static let layoutKey = "duoLayout"
    private static let clockKey = "duoLayoutHidesClock"

    private(set) var layout: BrowsingLayout {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: Self.layoutKey) }
    }
    /// The layout picked for the site you're on, if it isn't the usual one. True is full width.
    fileprivate(set) var siteFullWidth: Bool?
    /// Full width also hides the time, signal and battery, unless Settings says not to.
    var hidesClock: Bool { didSet { UserDefaults.standard.set(hidesClock, forKey: Self.clockKey) } }

    /// The welcome screen, where the layout is chosen, while it's up over the browser.
    var welcome: LayoutWelcomeOccasion?
    let reveal = LayoutWelcomeReveal()
    /// Picked on the welcome screen. Applied once it has gone, so the change can be seen.
    @ObservationIgnored private var picked: BrowsingLayout?

    private init() {
        layout = UserDefaults.standard.string(forKey: Self.layoutKey).flatMap(BrowsingLayout.init) ?? .sideControls
        hidesClock = UserDefaults.standard.object(forKey: Self.clockKey) as? Bool ?? true
    }

    var isDuo: Bool { reveal.isDuo }
    var isUsuallyFullWidth: Bool { layout == .fullWidth }
    var isFullWidth: Bool { isDuo && (siteFullWidth ?? isUsuallyFullWidth) }
    var hidesStatusBar: Bool { isFullWidth && hidesClock }

    /// How far down a page starts. The system goes on keeping the status bar's strip clear with the time and
    /// battery hidden, for the camera, but there's nothing in it to clear, so the page starts at the top.
    func pageTop(_ inset: CGFloat) -> CGFloat { hidesStatusBar ? 0 : inset }

    func pick(_ layout: BrowsingLayout) { picked = layout }

    func welcomeClosed() {
        reveal.answered()
        defer { picked = nil }
        guard let picked, picked != layout else { return }
        withAnimation(Motion.spring) { layout = picked }
    }
}

/// The browser, in the chosen layout, with the welcome screen before it or over it when it's due.
struct AppRoot: View {
    var body: some View {
        let duo = DuoLayout.shared
        ZStack {
            // Someone new answers before there's a browser behind it, so nothing flashes past first.
            if duo.reveal.comesFirst {
                LayoutWelcomeCover(occasion: .firstLaunch) {
                    withAnimation(.smooth(duration: 0.5)) { duo.welcomeClosed() }
                }
                .transition(.asymmetric(insertion: .identity, removal: .opacity.combined(with: .scale(scale: 1.08))))
                .zIndex(1)
            } else {
                BrowserRoot().transition(.identity)
            }
        }
    }
}

private struct BrowserRoot: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.scenePhase) private var scenePhase
    /// Only an iPhone Duo has one. Read out here, it's the system's own answer, whatever the layout.
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge

    private struct Moment: Equatable { let visit: Int, hasBar: Bool }

    var body: some View {
        let duo = DuoLayout.shared
        RootView()
            .duoVerticalBar(isOff: duo.isFullWidth)
            .statusBarHidden(duo.hidesStatusBar)
            .environment(\.gutterIsOff, duo.isFullWidth)
            .modifier(LayoutWelcome())
            .modifier(FollowsSiteLayout())
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: duo.reveal.wentToBackground()
                case .active: duo.reveal.cameToFront()
                default: break
                }
            }
            .task(id: Moment(visit: duo.reveal.visit, hasBar: verticalBarEdge != nil)) {
                if verticalBarEdge != nil { duo.reveal.sawVerticalBar() }
                // Lets the page settle, and a link that opened Browsa arrive.
                do { try await Task.sleep(for: .seconds(0.8)) } catch { return }
                // Already doing something: next time, rather than the moment they finish.
                guard !browser.isShowingSheet else { return }
                duo.welcome = duo.reveal.due
            }
    }
}

private extension BrowserState {
    var isShowingSheet: Bool {
        isNewTabSheetPresented || isSettingsPresented || isArchivePresented || isDownloadsPresented || isSavedPresented
            || isTabSwitcherPresented || readerArticle != nil
    }
}

/// Changes to a site's own layout as you go to it, and back as you leave. Apart from the root, so a new
/// address doesn't redraw the browser.
private struct FollowsSiteLayout: ViewModifier {
    @Environment(BrowserState.self) private var browser

    private struct Want: Equatable { let tab: UUID?, fullWidth: Bool?, waits: Bool }

    func body(content: Content) -> some View {
        // The tab gallery zooms into the page, so the page holds still until the gallery has gone.
        let want = Want(tab: browser.currentTab?.id, fullWidth: browser.siteFullWidth, waits: browser.tabGridIsOnScreen)
        content.onChange(of: want, initial: true) { old, want in
            let duo = DuoLayout.shared
            guard !want.waits, duo.siteFullWidth != want.fullWidth else { return }
            // Another tab, or the first one at launch, arrives already in its own layout. The page you're on
            // moves from one to the other.
            let isSamePage = old.tab == want.tab && old != want
            withAnimation(isSamePage ? Motion.spring : nil) { duo.siteFullWidth = want.fullWidth }
        }
    }
}

/// Presents the welcome screen. Apart from the root, so opening it doesn't redraw the browser.
private struct LayoutWelcome: ViewModifier {
    func body(content: Content) -> some View {
        @Bindable var duo = DuoLayout.shared
        content.fullScreenCover(item: $duo.welcome, onDismiss: duo.welcomeClosed) { occasion in
            LayoutWelcomeCover(occasion: occasion) { duo.welcome = nil }
        }
    }
}

private struct LayoutWelcomeCover: View {
    let occasion: LayoutWelcomeOccasion
    let close: () -> Void

    var body: some View {
        let duo = DuoLayout.shared
        LayoutWelcomeScreen(occasion: occasion, current: duo.layout, showsClock: !duo.hidesClock) { layout in
            if let layout { duo.pick(layout) }
            close()
        }
        // It has no buttons for the side bar, so it takes the whole screen in either layout.
        .duoVerticalBar(isOff: true)
        .statusBarHidden(duo.hidesClock)
    }
}

/// The layout in Settings, on an iPhone Duo. Choosing it opens the welcome screen again.
struct LayoutSettings: View {
    @State private var isShown = false

    var body: some View {
        @Bindable var duo = DuoLayout.shared
        if duo.isDuo {
            Section {
                Button { isShown = true } label: {
                    LabeledContent("Layout") {
                        Text(duo.layout == .fullWidth ? "Full width" : "Side controls")
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fullScreenCover(isPresented: $isShown, onDismiss: duo.welcomeClosed) {
                    LayoutWelcomeCover(occasion: .settings) { isShown = false }
                }
                if duo.layout == .fullWidth {
                    Toggle("Hide time and battery", isOn: $duo.hidesClock)
                }
            }
        }
    }
}
