import SwiftUI
import BrowserCore

// THROWAWAY: a trial of Browsa without the Duo's gutter, to compare a few versions on a real device.
// Not for release. Pick a version from the page menu, Layout Trial.

@MainActor @Observable final class GutterlessTrial {
    static let shared = GutterlessTrial()

    enum Style: String, CaseIterable, Identifiable {
        case gutter, bar, pill, clear
        var id: String { rawValue }
        var title: String {
            switch self {
            case .gutter: "Gutter (as now)"
            case .bar: "Floating bar"
            case .pill: "Small pill"
            case .clear: "Everything hides"
            }
        }
        var symbol: String {
            switch self {
            case .gutter: "sidebar.trailing"
            case .bar: "dock.rectangle"
            case .pill: "capsule"
            case .clear: "rectangle"
            }
        }
    }

    private static let key = "trial.gutterless"
    private static let statusKey = "trial.hidesStatusBar"

    var style: Style {
        didSet {
            UserDefaults.standard.set(style.rawValue, forKey: Self.key)
            pillIsOpen = false
            putAway = false
        }
    }
    /// Keeps the time, signal and battery hidden all the time, in every version.
    var hidesStatusBar: Bool { didSet { UserDefaults.standard.set(hidesStatusBar, forKey: Self.statusKey) } }
    /// The welcome screen, where the layout is chosen, while it's up.
    var welcome: LayoutWelcomeOccasion?
    let reveal = LayoutWelcomeReveal()
    /// Picked on the welcome screen. Applied once it has gone, so the change can be seen.
    private var picked: BrowsingLayout?

    /// The choice as people see it. The trial's other gutterless versions all count as full width.
    var layout: BrowsingLayout { hidesGutter ? .fullWidth : .sideControls }

    func pick(_ layout: BrowsingLayout) { picked = layout }

    func welcomeClosed() {
        reveal.answered()
        defer { picked = nil }
        guard let picked, picked != layout else { return }
        withAnimation(Motion.spring) { style = picked == .fullWidth ? .bar : .gutter }
    }

    /// Small pill: tapped open to the whole bar. Scrolling down shuts it again.
    var pillIsOpen = false
    /// Everything hides: swiped away by hand, for a page too short to scroll.
    var putAway = false

    var hidesGutter: Bool { style != .gutter }

    /// How far down a page starts. The system goes on keeping the status bar's strip clear with the time and
    /// battery hidden, for the camera, but there's nothing in it to clear, so the page starts at the top.
    func pageTop(_ inset: CGFloat) -> CGFloat { hidesGutter && hidesStatusBar ? 0 : inset }

    private init() {
        style = UserDefaults.standard.string(forKey: Self.key).flatMap(Style.init) ?? .gutter
        hidesStatusBar = UserDefaults.standard.object(forKey: Self.statusKey) as? Bool ?? true
    }

    /// The bar is down to its small pill.
    func isCompact(_ tab: BrowserTab?) -> Bool {
        guard let tab else { return false }
        return tab.isChromeCompact || (style == .pill && !pillIsOpen && tab.url != nil)
    }

    /// Nothing but the page is showing.
    func isClear(_ tab: BrowserTab?) -> Bool {
        guard style == .clear, let tab, tab.url != nil else { return false }
        return tab.isChromeCompact || putAway
    }

    func open(_ tab: BrowserTab, in browser: BrowserState) {
        withAnimation(Motion.collapse) {
            pillIsOpen = true
            putAway = false
            browser.session(for: tab).expandChrome()
        }
    }
}

/// The versions to try, in the page menu.
struct GutterlessTrialMenu: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        @Bindable var trial = GutterlessTrial.shared
        Menu("Layout Trial", systemImage: "rectangle.on.rectangle") {
            Picker("Layout Trial", selection: $trial.style) {
                ForEach(GutterlessTrial.Style.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            Toggle("Hide Time and Battery", systemImage: "clock", isOn: $trial.hidesStatusBar)
            Section("Replay Welcome") {
                Button("As New (Quit and Reopen)", systemImage: "sparkles") {
                    trial.reveal.replay(asNew: true)
                    browser.showToast("Quit Browsa, then open it")
                }
                Button("As Returning (Leave and Come Back)", systemImage: "gift") {
                    trial.reveal.replay(asNew: false)
                    browser.showToast("Go to the Home Screen, then come back")
                }
            }
        }
    }
}

/// Everything hides: hides the bar and the system's own overlays with the page scrolled down, and leaves
/// a small handle to bring them back.
struct GutterlessTrialBar<Bar: View>: View {
    @Environment(BrowserState.self) private var browser
    @ViewBuilder var bar: () -> Bar

    var body: some View {
        let trial = GutterlessTrial.shared
        let tab = browser.currentTab
        let clear = trial.isClear(tab) && !browser.isTabSwitcherPresented
        ZStack(alignment: .bottom) {
            bar()
                .opacity(clear ? 0 : 1)
                .offset(y: clear ? 60 : 0)
                .allowsHitTesting(!clear)
                .accessibilityHidden(clear)
            if clear, let tab {
                Capsule()
                    .fill(.primary.opacity(0.35))
                    .frame(width: 44, height: 5)
                    .padding(.horizontal, 48)
                    .padding(.vertical, 18)
                    .contentShape(.rect)
                    .onTapGesture { trial.open(tab, in: browser) }
                    .gesture(DragGesture(minimumDistance: 8).onEnded { v in
                        if v.translation.height < 0 { trial.open(tab, in: browser) }
                    })
                    .accessibilityElement()
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Show Controls")
                    .accessibilityAction { trial.open(tab, in: browser) }
                    .transition(.opacity)
            }
        }
        .animation(Motion.collapse, value: clear)
        // Scrolling down shuts an opened pill; so does another tab or page.
        .onChange(of: tab?.isChromeCompact) { _, compact in if compact == true { trial.pillIsOpen = false } }
        .onChange(of: tab?.id) { trial.pillIsOpen = false; trial.putAway = false }
        .onChange(of: tab?.url) { trial.pillIsOpen = false; trial.putAway = false }
    }
}

/// Tells every layout whether the gutter is off, and hides the status bar and home indicator when
/// everything hides.
struct GutterlessTrialRoot: View {
    var body: some View {
        let trial = GutterlessTrial.shared
        ZStack {
            // Someone new answers before there's a browser behind it, so nothing flashes past first.
            if trial.reveal.comesFirst {
                LayoutWelcomeCover(occasion: .firstLaunch) {
                    withAnimation(.smooth(duration: 0.5)) { trial.welcomeClosed() }
                }
                .transition(.asymmetric(insertion: .identity, removal: .opacity.combined(with: .scale(scale: 1.08))))
                .zIndex(1)
            } else {
                GutterlessTrialBrowser().transition(.identity)
            }
        }
    }
}

private struct GutterlessTrialBrowser: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.scenePhase) private var scenePhase
    /// Only an iPhone Duo has one.
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge

    private struct Moment: Equatable { let visit: Int, hasBar: Bool }

    var body: some View {
        let trial = GutterlessTrial.shared
        let clear = trial.isClear(browser.currentTab) && !browser.isTabSwitcherPresented
        RootView()
            .duoVerticalBar(isOff: trial.hidesGutter)
            .statusBarHidden(clear || trial.hidesStatusBar)
            .persistentSystemOverlays(clear ? .hidden : .automatic)
            .environment(\.gutterIsOff, trial.hidesGutter)
            .modifier(LayoutWelcome())
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: trial.reveal.wentToBackground()
                case .active: trial.reveal.cameToFront()
                default: break
                }
            }
            .task(id: Moment(visit: trial.reveal.visit, hasBar: verticalBarEdge != nil)) {
                if verticalBarEdge != nil { trial.reveal.sawVerticalBar() }
                // Lets the page settle, and a link that opened Browsa arrive.
                do { try await Task.sleep(for: .seconds(0.8)) } catch { return }
                // Already doing something: next time, rather than the moment they finish.
                guard !browser.isShowingSheet else { return }
                trial.welcome = trial.reveal.due
            }
    }
}

private extension BrowserState {
    var isShowingSheet: Bool {
        isNewTabSheetPresented || isSettingsPresented || isArchivePresented || isDownloadsPresented || isSavedPresented
            || isTabSwitcherPresented || readerArticle != nil
    }
}

/// Presents the welcome screen. Apart from the root, so opening it doesn't redraw the browser.
private struct LayoutWelcome: ViewModifier {
    func body(content: Content) -> some View {
        @Bindable var trial = GutterlessTrial.shared
        content.fullScreenCover(item: $trial.welcome, onDismiss: trial.welcomeClosed) { occasion in
            LayoutWelcomeCover(occasion: occasion) { trial.welcome = nil }
        }
    }
}

private struct LayoutWelcomeCover: View {
    let occasion: LayoutWelcomeOccasion
    let close: () -> Void

    var body: some View {
        let trial = GutterlessTrial.shared
        LayoutWelcomeScreen(occasion: occasion, current: trial.layout, showsClock: !trial.hidesStatusBar) { layout in
            if let layout { trial.pick(layout) }
            close()
        }
        // It has no buttons for the gutter, so it takes the whole screen in either layout.
        .duoVerticalBar(isOff: true)
        .statusBarHidden(trial.hidesStatusBar)
    }
}

/// The layout in Settings, which opens the same screen.
struct LayoutSettingsRow: View {
    @State private var isShown = false

    var body: some View {
        let trial = GutterlessTrial.shared
        Button { isShown = true } label: {
            LabeledContent("Layout") {
                Text(trial.layout == .fullWidth ? "Full width" : "Side controls")
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .fullScreenCover(isPresented: $isShown, onDismiss: trial.welcomeClosed) {
            LayoutWelcomeCover(occasion: .settings) { isShown = false }
        }
    }
}
