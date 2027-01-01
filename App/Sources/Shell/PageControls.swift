import AVKit
import SwiftUI
import WebKit
import BrowserCore
import Suggest

/// Back and forward that work like Safari's: tap to go one step, press and hold for the
/// page's history. `Menu(primaryAction:)` gives exactly that with the system's own menu.
struct HistoryButton: View {
    @Environment(BrowserState.self) private var browser
    let forward: Bool

    var body: some View {
        let tab = browser.currentTab
        // A link opened this tab, and this is its first page: back to the tab it came from.
        let opener = forward ? nil : browser.tabToGoBackTo
        let canGo = opener != nil || (forward ? (tab?.canGoForward ?? false) : (tab?.canGoBack ?? false))
        // The page is out of sight behind the tab gallery.
        let enabled = canGo && !browser.tabGridCoversPage
        Menu {
            if let tab {
                let wv = browser.session(for: tab).webView
                // Nearest first, like Safari's list.
                let items = forward ? wv.backForwardList.forwardList : wv.backForwardList.backList.reversed()
                ForEach(Array(items.prefix(15).enumerated()), id: \.offset) { _, item in
                    Button {
                        wv.go(to: item)
                    } label: {
                        Text(item.title?.isEmpty == false ? item.title! : URLNormalizer.displayHost(item.url))
                        Text(URLNormalizer.displayHost(item.url))
                    }
                }
                if let opener {
                    Button { browser.goBack() } label: {
                        Text(opener.displayTitle)
                        if let url = opener.url { Text(URLNormalizer.displayHost(url)) }
                    }
                }
            }
        } label: {
            Label(forward ? "Forward" : "Back", systemImage: forward ? "chevron.forward" : "chevron.backward")
        } primaryAction: {
            forward ? browser.goForward() : browser.goBack()
        }
        .disabled(!enabled)
        // Going back or forward in this tab, not landing on another tab (from the gallery, say).
        .sensoryFeedback(.selection, trigger: HistoryStep(tab: tab?.id, url: tab?.url)) { old, new in
            old.tab == new.tab && old.url != new.url
        }
    }
}

private struct HistoryStep: Equatable {
    let tab: UUID?
    let url: URL?
}

/// Opens and closes the tab gallery. Hold it for your recent tabs. Holds no count, so it reads the
/// same however many tabs are open. While the gallery is up it turns into a tick that closes it, so
/// the gallery needs no Done button.
struct TabsButton: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        let open = browser.isTabSwitcherPresented
        Menu {
            if !open { RecentTabsMenu() }
        } label: {
            Label(open ? "Done" : "Tabs", systemImage: open ? "checkmark" : "square.on.square")
                .contentTransition(.symbolEffect(.replace))
        } primaryAction: {
            browser.isTabSwitcherPresented.toggle()
        }
        .accessibilityValue(open ? "" : "\(browser.currentSpace.allTabs.count) open")
        .sensoryFeedback(.selection, trigger: open)
    }
}

/// What holding a tabs or sidebar button offers: the current tab, then the ones you were just on.
/// Press, slide to one and let go, like back and forward's history.
struct RecentTabsMenu: View {
    @Environment(BrowserState.self) private var browser
    private static let limit = 6

    var body: some View {
        let current = browser.currentTab
        let recent = browser.currentSpace.allTabs.sorted { a, b in
            if a.id == current?.id { return true }
            if b.id == current?.id { return false }
            return a.lastActive > b.lastActive
        }
        ForEach(recent.prefix(Self.limit)) { tab in
            Button {
                withAnimation(Motion.snappy) { browser.select(tab) }
            } label: {
                if tab.id == current?.id {
                    Label(tab.displayTitle, systemImage: "checkmark")
                } else {
                    Text(tab.displayTitle)
                }
                if let url = tab.url { Text(URLNormalizer.displayHost(url)) }
            }
        }
    }
}

/// Shows in the toolbar while something downloads. A ring fills around the arrow (a spinner if the
/// server didn't give a size), then a tick shows for 5 s and a plain downloads icon for the rest of two minutes (a failure keeps
/// its warning throughout). Tap for the downloads list.
struct DownloadProgressButton: View {
    @Environment(BrowserState.self) private var browser

    var body: some View {
        let progress = browser.downloads.runningProgress
        // Newest first, so this is whichever download ended last.
        let failed = browser.downloads.items.first.map { if case .failed = $0.state { true } else { false } } ?? false
        Button { browser.isDownloadsPresented = true } label: {
            ZStack {
                if let progress, progress == 0 {
                    ProgressView().controlSize(.small)
                } else if let progress {
                    Circle().stroke(.quaternary, lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(Motion.snappy, value: progress)
                    Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                } else {
                    Image(systemName: failed ? "exclamationmark.circle.fill"
                          : browser.downloads.isShowingFinishTick ? "checkmark.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 22))
                        .contentTransition(.symbolEffect(.replace))
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 22, height: 22)
            .animation(Motion.bouncy, value: progress == nil)
        }
        .accessibilityLabel("Downloads")
        .accessibilityValue(progress.map { "\(Int($0 * 100)) percent" } ?? (failed ? "Failed" : "Finished"))
    }
}

/// Everything else about the page, in one native menu.
struct PageMenu: View {
    @Environment(BrowserState.self) private var browser
    /// In the address sheet, where anything that opens a sheet of its own has to wait for it to go.
    var closesNewTabSheetFirst = false
    /// In the address sheet's page actions row: the whole slot is the button, not just the dots.
    var fillsCell = false

    private func presenting(_ action: @escaping @MainActor () -> Void) {
        if closesNewTabSheetFirst { browser.afterClosingNewTabSheet(action) } else { action() }
    }

    var body: some View {
        let tab = browser.currentTab
        Menu {
            if let tab, let url = tab.url {
                Section {
                    Button("Copy Link", systemImage: "link") {
                        browser.copyToPasteboard(url); browser.showToast("Link copied")
                    }
                    ShareLink(item: url)
                    if tab.isFile {
                        Button("Download File", systemImage: "arrow.down.circle") {
                            presenting { browser.downloadFile(in: tab) }
                        }
                    }
                }
                Section { ZoomControls(tab: tab) }
                if AVPictureInPictureController.isPictureInPictureSupported(), tab.media.hasVideo || tab.media.isPictureInPicture {
                    Section {
                        Button(tab.media.isPictureInPicture ? "Put Video Back in Page" : "Picture in Picture",
                               systemImage: tab.media.isPictureInPicture ? "pip.exit" : "pip.enter") {
                            presenting { browser.togglePictureInPicture(tab) }
                        }
                    }
                }
                Section {
                    Button(browser.isSaved(url) ? "Unsave" : "Save",
                           systemImage: browser.isSaved(url) ? "bookmark.slash" : "bookmark") {
                        browser.toggleSavedForCurrentTab()
                    }
                    Button(browser.isFavorite(url) ? "Remove from Favourites" : "Add to Favourites",
                           systemImage: browser.isFavorite(url) ? "star.slash" : "star") {
                        browser.toggleFavoriteForCurrentTab()
                    }
                    Button("Show Reader", systemImage: "doc.plaintext") { presenting { browser.showReader() } }
                    Button("Find on Page", systemImage: "doc.text.magnifyingglass") { presenting { browser.findInPage() } }
                    Button(tab.isDesktopSite ? "Request Mobile Site" : "Request Desktop Site",
                           systemImage: tab.isDesktopSite ? "iphone" : "desktopcomputer") { browser.toggleDesktopSite() }
                    if DuoLayout.shared.isDuo, url.host()?.isEmpty == false { siteLayoutButton }
                    Button("Reload", systemImage: "arrow.clockwise") { browser.reload() }
                }
                Section {
                    // Safari puts this in the page menu too: the quick fix when blocking breaks a site.
                    Button(browser.blockingDisabledForCurrentSite ? "Turn On Blockers for This Site" : "Turn Off Blockers for This Site",
                           systemImage: browser.blockingDisabledForCurrentSite ? "shield.lefthalf.filled" : "shield.slash") {
                        browser.toggleBlockingForCurrentSite()
                    }
                }
            }
            Section {
                Button("Saved", systemImage: "bookmark") { presenting { browser.isSavedPresented = true } }
                Button("Downloads", systemImage: "arrow.down.circle") { presenting { browser.isDownloadsPresented = true } }
                Button("Settings", systemImage: "gearshape") { presenting { browser.isSettingsPresented = true } }
            }
        } label: {
            if fillsCell {
                Label("More", systemImage: "ellipsis").pageActionCell()
            } else {
                Label("More", systemImage: "ellipsis")
            }
        }
    }

    /// The other layout, for a site that looks wrong in this one.
    private var siteLayoutButton: some View {
        let duo = DuoLayout.shared
        let goesFullWidth = !duo.isFullWidth
        return Button(goesFullWidth ? "Use Full Width for This Site" : "Use Side Controls for This Site",
                      systemImage: goesFullWidth ? "arrow.left.and.right.square" : "sidebar.trailing") {
            presenting { browser.setSiteFullWidth(goesFullWidth, usually: duo.isUsuallyFullWidth) }
        }
    }
}

/// Smaller, the size now (tap for actual size) and bigger, side by side in the page menu. The menu stays
/// open, so you can keep tapping until the page looks right.
private struct ZoomControls: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab

    var body: some View {
        ControlGroup {
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { browser.zoomPage(.smaller) }
                .disabled(!PageZoom.canStep(from: tab.pageZoom, .smaller))
            Button(PageZoom.percent(tab.pageZoom), systemImage: "1.magnifyingglass") { browser.zoomPage(.actualSize) }
                .disabled(!PageZoom.canStep(from: tab.pageZoom, .actualSize))
                .accessibilityLabel("Actual Size")
                .accessibilityValue(PageZoom.percent(tab.pageZoom))
            Button("Zoom In", systemImage: "plus.magnifyingglass") { browser.zoomPage(.bigger) }
                .disabled(!PageZoom.canStep(from: tab.pageZoom, .bigger))
        }
        .menuActionDismissBehavior(.disabled)
    }
}

/// Reload, or stop while the page is loading. Sits at the trailing end of the address capsule.
struct ReloadButton: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab

    var body: some View {
        Button(tab.isLoading ? "Stop" : "Reload", systemImage: tab.isLoading ? "xmark" : "arrow.clockwise") {
            tab.isLoading ? browser.stopLoading() : browser.reload()
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .tapArea(width: 32, height: 32)
    }
}

/// Page load progress: a thin line along the bottom of the address capsule, which clips it.
struct LoadingStrip: View {
    let tab: BrowserTab

    var body: some View {
        Rectangle()
            .fill(.blue)
            .frame(height: 3)
            .scaleEffect(x: max(0.03, tab.estimatedProgress), anchor: .leading)
            .opacity(tab.isLoading ? 1 : 0)
            .animation(Motion.snappy, value: tab.estimatedProgress)
            .animation(Motion.snappy, value: tab.isLoading)
            .allowsHitTesting(false)
    }
}

extension View {
    /// An icon button floating in its own glass circle, the same height as the address capsule.
    func glassCircleButton() -> some View {
        labelStyle(.iconOnly)
            .fontWeight(.medium)
            .tapArea(width: BarMetrics.capsuleHeight, height: BarMetrics.capsuleHeight, in: .circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }

    /// Makes a button or a menu this size, and all of it answers a tap. A `frame` put round a button only
    /// adds empty space: the glass behind it still bounced when touched, but only a tap on the icon did anything.
    func tapArea(width: CGFloat, height: CGFloat, in shape: some Shape = .rect) -> some View {
        menuStyle(.button).buttonStyle(TapAreaStyle(width: width, height: height, shape: shape))
    }

    /// Like Safari, a web form's keyboard takes the bar's place rather than pushing it up the page.
    func hiddenWhileKeyboardIsUp() -> some View { modifier(HiddenWhileKeyboardIsUp()) }
}

private struct TapAreaStyle<S: Shape>: ButtonStyle {
    let width: CGFloat
    let height: CGFloat
    let shape: S
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: width, height: height)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.3)
    }
}

private struct HiddenWhileKeyboardIsUp: ViewModifier {
    @State private var keyboardUp = false
    @Environment(\.posture) private var posture

    func body(content: Content) -> some View {
        content
            .opacity(keyboardUp ? 0 : 1)
            .allowsHitTesting(!keyboardUp)
            // The frame, not show/hide: folding or unfolding with a field focused can move the
            // keyboard between displays without a matching hide, which used to leave the bar gone.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                let up = Self.isOnScreen(note)
                guard up != keyboardUp else { return }
                if up { keyboardUp = true } else { withAnimation(Motion.snappy) { keyboardUp = false } }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(Motion.snappy) { keyboardUp = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                keyboardUp = false
            }
            // A new display: if the keyboard is still up there, it says so again.
            .onChange(of: posture) { keyboardUp = false }
    }

    private static func isOnScreen(_ note: Notification) -> Bool {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return false }
        // A hardware keyboard leaves only a short shortcuts bar, which doesn't cover the bar.
        let screen = (note.object as? UIScreen)?.bounds ?? end
        return end.height > 80 && end.minY < screen.maxY - 1
    }
}
