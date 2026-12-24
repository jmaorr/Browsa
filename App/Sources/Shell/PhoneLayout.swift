import SwiftUI
import BrowserCore
import Suggest

/// A phone with no vertical bar beside the page. Everything lives in one bar at the bottom, in
/// thumb reach, and the page has the rest of the screen.
///
/// - Bar: back, the address capsule, tabs, then plus on the outside.
/// - In the tab gallery it's the same bar. Tabs (now a tick) and plus stay exactly where they were, and the
///   Spaces take the place of back and the address.
/// - Scrolling down shrinks the capsule and hides the buttons, as on the outer display.
/// - The rest of the page's controls are in the address sheet, behind the capsule.
struct PhoneLayout: View {
    @Environment(BrowserState.self) private var browser
    @State private var topInset: CGFloat = 0
    @State private var bottomInset: CGFloat = 0

    private var compact: Bool { browser.currentTab?.isChromeCompact ?? false }

    var body: some View {
        ZStack {
            WebContentView(topObscuredInset: DuoLayout.shared.pageTop(topInset), bottomObscuredInset: BarMetrics.underCapsuleInset)
                .ignoresSafeArea(.all, edges: .vertical)
            TabGridOverlay()
            // Above the gallery and its flying picture, so the buttons stay in sight through the zoom.
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .bottom) { bar }
        }
        .pageColoredSurroundings(browser.tabGridLandingTab ?? browser.currentTab, galleryIsUp: browser.tabGridCoversPage)
        .onGeometryChange(for: CGFloat.self) { BarMetrics.topCornerInset($0) } action: { topInset = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
    }

    private var bar: some View {
        let galleryIsUp = browser.isTabSwitcherPresented
        let compact = compact && !galleryIsUp
        return HStack(spacing: 8) {
            // One slot, so what's in it can cross-fade without moving the buttons after it.
            ZStack(alignment: .leading) {
                if galleryIsUp { spaces.transition(.opacity) } else { pageControls.transition(.opacity) }
            }
            if !compact {
                TabsButton().glassCircleButton().transition(.opacity)
                NewTabButton().glassCircleButton().transition(.opacity)
            }
        }
        .frame(maxWidth: BarMetrics.floatingBarMaxWidth)
        .padding(.horizontal, 16)
        .animation(Motion.collapse, value: compact)
        .animation(Motion.zoom, value: galleryIsUp)
        .hiddenWhileKeyboardIsUp()
    }

    private var pageControls: some View {
        HStack(spacing: 8) {
            if !compact { HistoryButton(forward: false).glassCircleButton().transition(.opacity) }
            BottomBar(sideMargin: 0, compactDrop: BarMetrics.compactDrop(bottomInset: bottomInset))
            if !compact, browser.downloads.isIndicatorVisible {
                DownloadProgressButton().glassCircleButton().transition(.opacity)
            }
        }
    }

    /// In a capsule of their own, no wider than they need. The glass isn't interactive, so a long press on a
    /// Space reaches its menu. The gallery scrolls to the new Space's tab by itself.
    private var spaces: some View {
        SpaceSwitcher { space in withAnimation(Motion.snappy) { browser.selectSpace(space) } }
            .padding(.horizontal, 2)
            .frame(height: BarMetrics.capsuleHeight)
            .clipShape(.capsule)
            .glassEffect(.regular, in: .capsule)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The page's controls in the address sheet, for a layout with no room for them on the bar.
struct PageActionsRow: View {
    @Environment(BrowserState.self) private var browser
    let url: URL

    var body: some View {
        HStack(spacing: 0) {
            Button {
                browser.isNewTabSheetPresented = false
                browser.goForward()
            } label: {
                Label("Forward", systemImage: "chevron.forward").pageActionCell()
            }
            .disabled(!(browser.currentTab?.canGoForward ?? false))
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up").pageActionCell() }
            Button {
                browser.toggleSavedForCurrentTab()
            } label: {
                Label(browser.isSaved(url) ? "Unsave" : "Save",
                      systemImage: browser.isSaved(url) ? "bookmark.fill" : "bookmark").pageActionCell()
            }
            Button {
                browser.afterClosingNewTabSheet { browser.findInPage() }
            } label: {
                Label("Find on Page", systemImage: "doc.text.magnifyingglass").pageActionCell()
            }
            PageMenu(closesNewTabSheetFirst: true, fillsCell: true)
        }
        .labelStyle(.iconOnly)
        .frame(minHeight: 44)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }
}

extension View {
    /// A button in the page actions row takes its whole fifth of the row, not just its icon, so
    /// a tap anywhere in its slot lands. Only the icon was hit-testable before, and the More
    /// menu in particular needed several tries.
    func pageActionCell() -> some View {
        frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
    }
}

extension BrowserState {
    /// UIKit can't present another sheet until this one has gone.
    func afterClosingNewTabSheet(_ action: @escaping @MainActor () -> Void) {
        guard isNewTabSheetPresented else { return action() }
        isNewTabSheetPresented = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            action()
        }
    }
}
