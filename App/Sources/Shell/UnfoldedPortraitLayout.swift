import SwiftUI
import BrowserCore

/// Inner display, portrait: the page gets the whole width and scrolls under the status bar.
///
/// - Bottom: `NoGutterBar`, with everything in reach. The top is just the status bar.
/// - The sidebar slides in over the page and never resizes it. Tap outside it to put it away. It's always
///   there, just off the screen: put in and taken out each time, it vanished instead of sliding away, and its
///   Space icons didn't move with the rest.
struct UnfoldedPortraitLayout: View {
    @Environment(BrowserState.self) private var browser
    @State private var isSidebarShown = false
    @State private var topInset: CGFloat = 0
    @State private var bottomInset: CGFloat = 0
    @AppStorage(SidebarWidth.key) private var chosenWidth = Double(SidebarWidth.standard)
    /// The width under your finger, while you drag the sidebar's edge.
    @State private var draggedWidth: CGFloat?
    @State private var layoutWidth: CGFloat = 0

    private var sidebarWidth: CGFloat { draggedWidth ?? fit(chosenWidth) }

    var body: some View {
        ZStack(alignment: .leading) {
            NavigationStack {
                page
                    .toolbar(.hidden, for: .navigationBar)
                    .duoVerticalBar(isOff: DuoLayout.shared.isFullWidth)
                    .pageColoredSurroundings(browser.currentTab)
            }
            Color.black.opacity(isSidebarShown ? 0.18 : 0)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { setSidebar(false) }
                .allowsHitTesting(isSidebarShown)
                .accessibilityHidden(true)
            sidebar
                // Its shadow too.
                .offset(x: isSidebarShown ? 0 : -(sidebarWidth + 60))
                .allowsHitTesting(isSidebarShown)
                .accessibilityHidden(!isSidebarShown)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layoutWidth = $0 }
        // Measured outside the stack, whose bar counts as safe area until it has finished hiding.
        .onGeometryChange(for: CGFloat.self) { BarMetrics.topCornerInset($0) } action: { topInset = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        // "Show All Tabs" (⇧⌘\\) means the sidebar here, not the grid.
        .onChange(of: browser.isTabSwitcherPresented) { _, wanted in
            guard wanted else { return }
            browser.isTabSwitcherPresented = false
            setSidebar(!isSidebarShown)
        }
        // Picking a tab puts the sidebar away. Changing space changes the tab too, but stays open.
        .onChange(of: browser.currentTab?.id) {
            let changedSpace = browser.lastSpaceSwitch.map { Date().timeIntervalSince($0.at) < 0.3 } ?? false
            if !changedSpace { setSidebar(false) }
        }
        .onChange(of: browser.isNewTabSheetPresented) { _, presented in if presented { setSidebar(false) } }
        .background {
            // Hardware keyboard: Cmd-S toggles the sidebar, like Arc.
            Button("") { setSidebar(!isSidebarShown) }.keyboardShortcut("s", modifiers: .command).hidden()
        }
    }

    private var page: some View {
        ZStack {
            WebContentView(topObscuredInset: DuoLayout.shared.pageTop(topInset), bottomObscuredInset: BarMetrics.underCapsuleInset)
                .ignoresSafeArea(.all, edges: .vertical)
            Color.clear
                .allowsHitTesting(false)
                .overlay(alignment: .bottom) { NoGutterBar(bottomInset: bottomInset) { setSidebar(!isSidebarShown) } }
        }
    }

    private var sidebar: some View {
        SidebarView(showsAddress: false)
            // Clears an iPad's status bar or window controls. The Duo has its time and camera on the other side.
            .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? topInset : 6)
            .padding(.bottom, 12)
            .frame(width: sidebarWidth)
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .vertical)
            .background {
                let shape = UnevenRoundedRectangle(bottomTrailingRadius: 24, topTrailingRadius: 24, style: .continuous)
                ZStack {
                    shape.fill(.regularMaterial)
                    shape.fill(SpacePalette.color(for: browser.currentSpace).opacity(SpacePalette.surfaceOpacity))
                }
                .shadow(color: .black.opacity(0.22), radius: 24, x: 8)
                .ignoresSafeArea()
            }
            .overlay(alignment: .trailing) {
                SidebarResizeHandle(isSidebarOpen: isSidebarShown, width: sidebarWidth, fit: fit) { draggedWidth = $0 } onEnd: {
                    chosenWidth = $0
                    draggedWidth = nil
                }
                .offset(x: SidebarResizeHandle.thickness / 2 - 6)
            }
    }

    /// Always leaves some of the page to tap.
    private func fit(_ width: CGFloat) -> CGFloat { SidebarWidth.fitted(width, in: layoutWidth, share: 0.65) }

    private func setSidebar(_ shown: Bool) {
        guard shown != isSidebarShown else { return }
        withAnimation(Motion.spring) { isSidebarShown = shown }
    }
}

/// The bottom bar for a big screen with no vertical bar beside the page: the sidebar button and
/// plus at the edges, in reach of your hands, with the arrows and address between them.
/// The rest of the page's controls are in the address sheet, as on a phone.
struct NoGutterBar: View {
    @Environment(BrowserState.self) private var browser
    var bottomInset: CGFloat
    var onToggleSidebar: () -> Void

    private var compact: Bool { browser.currentTab?.isChromeCompact ?? false }

    var body: some View {
        HStack(spacing: 8) {
            if !compact {
                SidebarButton(action: onToggleSidebar)
                    .glassCircleButton()
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            if !compact {
                HStack(spacing: 0) {
                    HistoryButton(forward: false).frame(width: 42, height: BarMetrics.capsuleHeight).contentShape(.rect)
                    HistoryButton(forward: true).frame(width: 42, height: BarMetrics.capsuleHeight).contentShape(.rect)
                }
                .labelStyle(.iconOnly)
                .fontWeight(.medium)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.opacity)
            }
            BottomBar(sideMargin: 0, compactDrop: BarMetrics.compactDrop(bottomInset: bottomInset))
                .frame(maxWidth: compact ? nil : BarMetrics.noGutterAddressWidth)
            Spacer(minLength: 0)
            if !compact {
                if browser.downloads.isIndicatorVisible {
                    DownloadProgressButton().glassCircleButton().transition(.opacity)
                }
                NewTabButton().glassCircleButton().transition(.opacity)
            }
        }
        .padding(.horizontal, 16)
        .animation(Motion.collapse, value: compact)
        .hiddenWhileKeyboardIsUp()
    }
}
