import SwiftUI
import BrowserCore
import Suggest
import Account
import SyncWiring

struct RootView: View {
    @Environment(BrowserState.self) private var browser
    @Environment(AccountManager.self) private var account
    /// Browsa Sync; nil in a build that can't sign in. Passed into the Settings sheet like the account.
    @Environment(SyncCoordinator.self) private var sync: SyncCoordinator?
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge
    @AppStorage(ReaderView.fullScreenKey) private var readerFullScreen = false
    /// Light, Dark or Automatic, from Settings.
    @AppStorage(AppearanceChoice.key) private var appearance = AppearanceChoice.automatic
    /// The window's appearance, for Adaptive Dark Mode, which repaints pages only in Dark Mode.
    @Environment(\.colorScheme) private var colorScheme
    /// Reader is between its sheet and its full-screen cover.
    @State private var readerSwapping = false

    var body: some View {
        @Bindable var browser = browser
        PostureReader { posture in
            Group {
                switch posture {
                case .unfolded: UnfoldedLayout()
                case .folded: FoldedLayout()
                }
            }
            // Pages ask for the desktop site on the inner display, mobile on the outer.
            .onChange(of: posture, initial: true) { _, p in
                browser.isUnfolded = (p == .unfolded)
            }
        }
        // One sheet for both layouts, so an open sheet (and its typed text) survives a fold.
        .sheet(isPresented: $browser.isNewTabSheetPresented) {
            NewTabSheet(engine: browser.suggest,
                        isPrivate: browser.currentSpace.isPrivate,
                        initialText: browser.newTabSheetEditsCurrentTab ? (browser.currentTab?.url?.absoluteString ?? "") : "",
                        morphFrom: browser.newTabSheetEditsCurrentTab ? browser.currentTab?.url : nil,
                        showsPageActions: verticalBarEdge == nil)
        }
        .sheet(isPresented: $browser.isSettingsPresented) {
            // Settings keeps the system's control colours.
            SettingsView().tint(Color?.none)
                // Settings › Sync hosts the sign-in views; pass the account (and sync) in explicitly.
                .environment(account)
                .environment(sync)
        }
        .sheet(isPresented: $browser.isArchivePresented) {
            ArchiveView()
        }
        // Reader in a sheet, or filling the screen. Its full-screen button swaps one for the other.
        .sheet(item: readerBinding(fullScreen: false)) { ReaderView(article: $0) }
        .fullScreenCover(item: readerBinding(fullScreen: true)) { ReaderView(article: $0) }
        .onChange(of: readerFullScreen) { swapReaderPresentation() }
        .background { WindowAppearance(choice: appearance).accessibilityHidden(true) }
        // Adaptive Dark Mode follows Light and Dark Mode, which WebKit's switch doesn't by itself.
        .onChange(of: colorScheme, initial: true) { _, scheme in browser.systemIsDark = scheme == .dark }
        .sheet(isPresented: $browser.isDownloadsPresented) {
            DownloadsView()
        }
        .sheet(isPresented: $browser.isSavedPresented) {
            SavedSitesView()
        }
        // A light tap when a download lands, like Safari's downloads button bounce.
        .sensoryFeedback(.success, trigger: browser.downloads.lastFinished)
        // Page dialogs, permission requests and logins, one at a time.
        .modifier(WebPromptAlert())
        .overlay { ToastOverlay() }
        // Neutral chrome, like Safari. A space's colour only tints the sidebar's background.
        .tint(.primary)
    }
}

extension RootView {
    /// The open article, for whichever presentation Reader is using.
    private func readerBinding(fullScreen: Bool) -> Binding<ReaderArticle?> {
        Binding {
            readerSwapping || readerFullScreen != fullScreen ? nil : browser.readerArticle
        } set: { article in
            // Only a real dismissal (Close, or swiping the sheet away) closes Reader.
            guard article == nil, !readerSwapping, readerFullScreen == fullScreen else { return }
            browser.readerArticle = nil
        }
    }

    /// Takes Reader down from one presentation without animation, then puts it up in the other
    /// once UIKit has finished, since it can't present while a dismissal is still running.
    private func swapReaderPresentation() {
        guard browser.readerArticle != nil else { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) { readerSwapping = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            withTransaction(t) { readerSwapping = false }
        }
    }
}

/// Shows the selected tab's web view, or the start page when there's no tab.
struct WebContentView: View {
    @Environment(BrowserState.self) private var browser
    var topObscuredInset: CGFloat = 0
    var bottomObscuredInset: CGFloat = 0

    var body: some View {
        if let tab = browser.currentTab {
            WebViewHost(session: browser.session(for: tab), topObscuredInset: topObscuredInset,
                        bottomObscuredInset: bottomObscuredInset,
                        // Fixed footers ride above the bar, and drop down with it when it shrinks.
                        bottomCoveredInset: GutterlessTrial.shared.isClear(tab) ? 0 : GutterlessTrial.shared.isCompact(tab)
                            ? min(bottomObscuredInset, BarMetrics.compactCoveredInset) : bottomObscuredInset)
                .id(tab.id)
                // Swipe between tabs on the bottom pill slides the pages too.
                .transition(Motion.tabPush(forward: browser.lastTabSwipeForward))
                .overlay {
                    if let error = tab.loadError {
                        ErrorPage(tab: tab, error: error).transition(.opacity)
                    }
                }
                .animation(Motion.snappy, value: tab.loadError)
                // A tab that hasn't loaded yet shows its last picture, not a blank page.
                .overlay {
                    if tab.isAwaitingFirstPaint, let image = browser.thumbnails[tab.id] {
                        Color.clear
                            // Runs under the status bar like the page it stands in for, rather than
                            // being pushed below it.
                            .overlay(alignment: .top) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .ignoresSafeArea(.container, edges: .vertical)
                            }
                            .clipped()
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.snappy, value: tab.isAwaitingFirstPaint)
        } else {
            StartPage()
        }
    }
}

extension View {
    /// Runs the page's background colour out under the system's bars, like Safari, and matches the
    /// status items to it so they stay readable whatever the app's own appearance.
    func pageColoredSurroundings(_ tab: BrowserTab?, isEnabled: Bool = true, galleryIsUp: Bool = false) -> some View {
        let color = isEnabled && !galleryIsUp ? tab?.pageBackground : nil
        // One colour view whose colour changes, rather than one view swapped for another, so the
        // gallery's grey blends into the page's colour over a zoom instead of cutting.
        let fill: Color = galleryIsUp ? Color(.systemGroupedBackground) : color.map { Color(cgColor: $0) } ?? .clear
        return self
            .background { fill.ignoresSafeArea() }
            .toolbarColorScheme(color.map { $0.isLight ? .light : .dark }, for: .navigationBar)
    }
}

private extension CGColor {
    var isLight: Bool {
        var white: CGFloat = 1
        UIColor(cgColor: self).getWhite(&white, alpha: nil)
        return white > 0.5
    }
}

/// Empty state: big plus, plus favourites for one-tap access. In Private, it says what that means.
struct StartPage: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        let isPrivate = browser.currentSpace.isPrivate
        VStack(spacing: 24) {
            Spacer()
            if isPrivate { PrivateNote() }
            FavoriteTiles()
                .frame(maxWidth: 420)
            Button { browser.presentNewTab() } label: {
                Label(isPrivate ? "New Private Tab" : "New Tab", systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .buttonStyle(.glass)
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

/// What the empty Private Space says about itself.
private struct PrivateNote: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Private")
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text("Browsa doesn't keep history from private tabs. Their cookies and sign-ins go when you close the last one.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
    }
}

enum SpacePalette {
    static let colors: [Color] = [.indigo, .orange, .teal, .pink, .green, .purple]
    static func color(_ i: Int) -> Color { colors[((i % colors.count) + colors.count) % colors.count] }
    /// The sidebar's tint for a space. Private is a neutral grey, like Safari's dark private bar.
    /// Comes from the Mac's theme (hue and shade) when it set one, else the palette colour (`SpaceColors`).
    @MainActor static func color(for space: Space) -> Color {
        switch SpaceColors.accent(for: space) {
        case .gray: .gray
        case .palette(let i): color(i)
        case .rgb(let c): Color(red: c.red, green: c.green, blue: c.blue)
        }
    }
    /// How strongly that tint washes the sidebar and the background around the page. Just a hint.
    static let surfaceOpacity = 0.08
}
