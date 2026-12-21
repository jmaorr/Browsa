import SwiftUI
import AppKit
import WebKit
import BrowserCore

/// The window's three columns, sidebar | page | panel, on AppKit's split view.
///
/// Resizing a column moves frames directly, at the display's frame rate, with no SwiftUI layout
/// pass in between. While a divider drags, the web views are told a live resize is under way, the
/// same signal a window resize gives them, so the page reflows the way it does then.
/// Each column's content is still SwiftUI.
struct WindowColumns: NSViewControllerRepresentable {
    let browser: Browser
    /// Passed in, rather than read inside, so a change reaches `updateNSViewController`.
    let sidebarDocked: Bool
    let panelOpen: Bool
    /// Compact mode docks the narrow icon rail instead of the full-width sidebar.
    let sidebarCompact: Bool

    func makeNSViewController(context: Context) -> ColumnsController {
        ColumnsController(browser: browser, sidebarDocked: sidebarDocked, panelOpen: panelOpen, compact: sidebarCompact)
    }

    func updateNSViewController(_ controller: ColumnsController, context: Context) {
        controller.setSidebar(docked: sidebarDocked, compact: sidebarCompact)
        controller.setPanel(open: panelOpen)
    }
}

final class ColumnsController: NSSplitViewController {
    private let browser: Browser
    private let sidebarItem: NSSplitViewItem
    private let pageItem: NSSplitViewItem
    private let panelItem: NSSplitViewItem
    private var startsDocked: Bool
    private var startsOpen: Bool
    private var compact: Bool
    private var placed = false
    private var draggingDivider = false
    private var pendingDensity: TabDensity?
    private var layoutBeforeRail: LayoutPreferences?
    /// The logical layout at mouse-down. Previews and reversal always derive from this, while
    /// `layoutBeforeRail` remains the restorable layout from the last completed collapse.
    private var dragSourceLayout: LayoutPreferences?
    private var animatingSidebarWidth = false
    private var sidebarWidthAnimationGeneration = 0
    private var sidebarAnimationWebViews: [NSView] = []
    private var sidebarWidthTimer: Timer?

    init(browser: Browser, sidebarDocked: Bool, panelOpen: Bool, compact: Bool) {
        self.browser = browser
        startsDocked = sidebarDocked
        startsOpen = panelOpen
        self.compact = compact
        sidebarItem = NSSplitViewItem(viewController: Self.host(Sidebar().spaceContrast(), browser))
        pageItem = NSSplitViewItem(viewController: Self.host(PageColumn(), browser))
        panelItem = NSSplitViewItem(viewController: Self.host(PanelColumn(), browser))
        super.init(nibName: nil, bundle: nil)

        // Hiding stays programmatic (the toolbar button and shortcut). A divider drag past the
        // expanded minimum becomes the compact rail instead of collapsing the column to zero.
        sidebarItem.canCollapse = false
        // Keep AppKit's hard limits outside the density thresholds. The delegate below clamps
        // ordinary resizing and detects a drag past either threshold; clamping here first would
        // hide the very proposal that signals the snap.
        sidebarItem.minimumThickness = TabDensity.compactRailWidth
        sidebarItem.maximumThickness = 420
        // The page takes up a window resize; the side columns keep their widths.
        sidebarItem.holdingPriority = .init(260)
        pageItem.holdingPriority = .init(240)
        pageItem.minimumThickness = 320
        panelItem.canCollapse = true
        panelItem.minimumThickness = 240
        panelItem.maximumThickness = 560
        // Between the page's and the sidebar's: with the sidebar's priority, dragging the panel's divider
        // couldn't widen it (the panel slid over, leaving an empty strip at the window edge, then snapped
        // back). Still above the page's, so a window resize goes to the page.
        panelItem.holdingPriority = .init(250)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func host<V: View>(_ view: V, _ browser: Browser) -> NSViewController {
        let host = NSHostingController(rootView: view.environment(browser).environment(browser.library)
            .ignoresSafeArea())
        // The split view sets the frames; SwiftUI mustn't add size constraints of its own.
        host.sizingOptions = []
        // Each hosting view would otherwise inset its content by the transparent title bar, which
        // pushes the columns down and leaves a gap above the traffic-light row.
        host.safeAreaRegions = []
        host.view.wantsLayer = true
        host.view.layer?.backgroundColor = .clear
        return host
    }

    override func loadView() {
        let split = ColumnsSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.pageView = { [weak self] in self?.pageItem.viewController.view }
        split.onDragBegan = { [weak self] in
            guard let self else { return }
            cancelSidebarWidthAnimation()
            dragSourceLayout = logicalLayout
            draggingDivider = true
            pendingDensity = nil
            browser.setSidebarPreviewLayout(dragSourceLayout)
            updateLiveSidebarWidth()
        }
        split.onDragEnded = { [weak self] moved in
            guard let self else { return }
            draggingDivider = false
            if moved { saveWidths() }
            finishSidebarDrag()
        }
        splitView = split
        super.loadView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addSplitViewItem(sidebarItem)
        addSplitViewItem(pageItem)
        addSplitViewItem(panelItem)
    }

    /// Sets the saved widths once there's a size to set them in, then collapses what starts closed.
    /// Collapsed columns come back at the width they had, so both are placed open first.
    override func viewDidLayout() {
        super.viewDidLayout()
        // Never let a transition or a stale dock flag show a side tab strip beside TopTabBar.
        sidebarItem.viewController.view.isHidden = browser.displayedShowsTopTabBar
        // The compact rail's hover close badge overhangs its tile's top-right corner, past the
        // column's edge into the divider strip — and the split view clips each item's content to
        // the column, which sliced the badge in half. Lift that clip up the item's view chain
        // (compact only). The rail's own scroll and list clips still handle scrolling and
        // space-switch animations.
        if browser.displayedTabDensity == .compact {
            let sidebarView = sidebarItem.viewController.view
            // NSSplitViewItem's wrapper is not layer-backed by default. Create its layer before
            // changing masks/zPosition; otherwise both are no-ops and the adjacent column paints
            // over the badge at the column edge.
            sidebarView.superview?.wantsLayer = true
            var view: NSView? = sidebarView
            while let v = view {
                v.layer?.masksToBounds = false
                if v == splitView { break }
                view = v.superview
            }
            // The badge overhangs the wrapper's 52pt frame into the divider strip. Disabling
            // masks alone doesn't change the wrapper's compositing order against the adjacent
            // column, which can still paint over that overhang at x52. Keep the compact rail's
            // wrapper above its neighbours so the whole badge stays visible; its frame and the
            // split positions are unchanged.
            sidebarView.superview?.layer?.zPosition = 1
        } else {
            let wrapper = sidebarItem.viewController.view.superview
            // Restore the split view's normal column clip after compact mode made the wrapper
            // layer-backed so its badge could overhang.
            wrapper?.layer?.masksToBounds = true
            wrapper?.layer?.zPosition = 0
        }
        guard !placed, splitView.bounds.width > 0 else { return }
        placed = true
        splitView.setPosition(browser.effectiveSidebarWidth, ofDividerAt: 0)
        splitView.setPosition(splitView.bounds.width - browser.panelWidth - splitView.dividerThickness, ofDividerAt: 1)
        sidebarItem.isCollapsed = !startsDocked
        panelItem.isCollapsed = !startsOpen
    }

    func setSidebar(docked: Bool, compact: Bool) {
        let topTabs = browser.showsTopTabBar
        startsDocked = topTabs ? false : docked
        sidebarItem.viewController.view.isHidden = topTabs
        if compact != self.compact {
            updateSidebarDensity(compact: compact)
        }
        if topTabs {
            // No collapse animation here: even a transient second tab strip is unwanted.
            if placed { sidebarItem.isCollapsed = true }
            return
        }
        guard placed else { return }
        animate(sidebarItem, collapsed: !docked)
    }

    private func updateSidebarDensity(compact: Bool, reopen: Bool = false) {
        self.compact = compact
        sidebarItem.minimumThickness = TabDensity.compactRailWidth
        sidebarItem.maximumThickness = 420
        if reopen { sidebarItem.isCollapsed = false }
        // Re-place the column at the width the new density wants (rail or saved width). Keep the
        // current live width until the animation replaces it: clearing it here would make the
        // rendered density and the column geometry disagree for a frame.
        if placed, !sidebarItem.isCollapsed {
            let targetWidth = compact ? TabDensity.compactRailWidth : browser.sidebarWidth
            animateSidebarWidth(to: targetWidth)
        }
    }

    private func cancelSidebarWidthAnimation() {
        sidebarWidthAnimationGeneration += 1
        sidebarWidthTimer?.invalidate()
        sidebarWidthTimer = nil
        guard animatingSidebarWidth || !sidebarAnimationWebViews.isEmpty else { return }
        animatingSidebarWidth = false
        ColumnsSplitView.endLiveResize(sidebarAnimationWebViews)
        sidebarAnimationWebViews = []
        browser.endSidebarMove(after: 0)
    }

    private func animateSidebarWidth(to targetWidth: CGFloat) {
        cancelSidebarWidthAnimation()
        let generation = sidebarWidthAnimationGeneration
        let startWidth = sidebarItem.viewController.view.frame.width
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : Motion.dockDuration
        animatingSidebarWidth = true
        browser.liveSidebarWidth = startWidth
        sidebarAnimationWebViews = (splitView as? ColumnsSplitView)?.beginLiveResize() ?? []
        browser.beginSidebarMove()
        guard duration > 0, abs(targetWidth - startWidth) > 0.5 else {
            splitView.setPosition(targetWidth, ofDividerAt: 0)
            finishSidebarWidthAnimation(generation: generation, targetWidth: targetWidth)
            return
        }
        let startedAt = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sidebarWidthAnimationGeneration == generation else { return }
                let progress = min(1, Date().timeIntervalSince(startedAt) / duration)
                let eased = Self.easeInOut(CGFloat(progress))
                self.splitView.setPosition(startWidth + (targetWidth - startWidth) * eased, ofDividerAt: 0)
                if progress >= 1 {
                    self.finishSidebarWidthAnimation(generation: generation, targetWidth: targetWidth)
                }
            }
        }
        sidebarWidthTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private static func easeInOut(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    private func finishSidebarWidthAnimation(generation: Int, targetWidth: CGFloat) {
        guard sidebarWidthAnimationGeneration == generation else { return }
        sidebarWidthTimer?.invalidate()
        sidebarWidthTimer = nil
        animatingSidebarWidth = false
        splitView.setPosition(targetWidth, ofDividerAt: 0)
        ColumnsSplitView.endLiveResize(sidebarAnimationWebViews)
        sidebarAnimationWebViews = []
        browser.liveSidebarWidth = nil
        browser.setSidebarPreviewLayout(nil)
        browser.endSidebarMove(after: 0.04)
        settle()
    }

    private var logicalLayout: LayoutPreferences {
        LayoutPreferences(tabLayout: browser.tabLayout,
                          tabDensity: browser.tabDensity,
                          addressBarPlacement: browser.addressBarPlacement)
    }

    /// The one target used by both the live preview and the release commit. In particular, an
    /// expansion restores the same address ownership that was previewed, and reversing a drag
    /// derives from the mouse-down layout rather than from an already-previewed density.
    private func layout(for density: TabDensity, source: LayoutPreferences) -> LayoutPreferences {
        if density == .compact {
            return LayoutPreferences(tabLayout: .sidebar,
                                     tabDensity: .compact,
                                     addressBarPlacement: .top).validated()
        }
        if source.tabDensity == .compact, let previous = layoutBeforeRail {
            return previous.validated()
        }
        return LayoutPreferences(tabLayout: .sidebar,
                                 tabDensity: .comfortable,
                                 addressBarPlacement: source.addressBarPlacement).validated()
    }

    private func updateSidebarPreview(for width: CGFloat) {
        guard draggingDivider else { return }
        let source = dragSourceLayout ?? logicalLayout
        let boundedWidth = min(max(width, TabDensity.compactRailWidth), 420)
        let density: TabDensity?
        if source.tabDensity == .compact {
            density = boundedWidth >= Sidebar.minimumWidth ? .comfortable : nil
        } else {
            density = boundedWidth < Sidebar.minimumWidth ? .compact : nil
        }
        pendingDensity = density
        browser.setSidebarPreviewLayout(density.map { layout(for: $0, source: source) } ?? source)
    }

    private func commitDensity(_ density: TabDensity) {
        let source = dragSourceLayout ?? logicalLayout
        // Compute this before touching layoutBeforeRail: it is the exact preview being replaced.
        let target = layout(for: density, source: source)
        pendingDensity = nil
        // A shared layout update normally reapplies the global dock preference. This gesture
        // must not hide a window whose own docked choice had diverged from that preference.
        let dockStates = browser.library.windows.map { ($0, $0.isSidebarDocked) }
        if density == .compact {
            if source.tabDensity != .compact { layoutBeforeRail = source }
        } else {
            // The expansion drag has already given the column its new comfortable width.
            browser.sidebarWidth = max(Sidebar.minimumWidth, sidebarItem.viewController.view.frame.width)
        }
        browser.setSidebarPreviewLayout(target)
        browser.library.applyLayoutPreferences(target)
        if density == .comfortable, source.tabDensity == .compact { layoutBeforeRail = nil }
        updateSidebarDensity(compact: density == .compact, reopen: true)
        for (window, docked) in dockStates { window.setLayoutDockState(docked) }
    }

    private func finishSidebarDrag() {
        pendingDensity = nil
        dragSourceLayout = nil
        // The logical target now equals the preview, so clearing it does not change displayedLayout
        // or restart its animation. A width animation, if any, still owns the live width.
        browser.setSidebarPreviewLayout(nil)
        if !animatingSidebarWidth { browser.liveSidebarWidth = nil }
    }

    func setPanel(open: Bool) {
        startsOpen = open
        guard placed else { return }
        animate(panelItem, collapsed: !open)
    }

    /// An interrupted animation (another toggle, a layout pass) can leave a column where it was: put
    /// both on what the app now wants.
    /// An open column also gets its saved width back, which an interrupted collapse can shrink.
    private func settle() {
        for item in [sidebarItem, panelItem] where item.isCollapsed != wantsCollapsed(item) {
            item.isCollapsed = wantsCollapsed(item)
        }
        if !sidebarItem.isCollapsed, abs(sidebarItem.viewController.view.frame.width - browser.effectiveSidebarWidth) > 1 {
            splitView.setPosition(browser.effectiveSidebarWidth, ofDividerAt: 0)
        }
        if !panelItem.isCollapsed, abs(panelItem.viewController.view.frame.width - browser.panelWidth) > 1 {
            splitView.setPosition(splitView.bounds.width - browser.panelWidth - splitView.dividerThickness, ofDividerAt: 1)
        }
    }

    /// Whether `item` should be collapsed, from the app's state (not from the split view, which can be
    /// mid-animation).
    private func wantsCollapsed(_ item: NSSplitViewItem) -> Bool {
        item === sidebarItem ? !startsDocked : !startsOpen
    }

    private func animate(_ item: NSSplitViewItem, collapsed: Bool) {
        guard item.isCollapsed != collapsed else { return }
        let webViews = (splitView as? ColumnsSplitView)?.beginLiveResize() ?? []
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.dockDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            item.animator().isCollapsed = collapsed
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                ColumnsSplitView.endLiveResize(webViews)
                self?.settle()
            }
        }
    }

    private func updateLiveSidebarWidth() {
        guard !sidebarItem.isCollapsed else { return }
        let width = sidebarItem.viewController.view.frame.width
        browser.liveSidebarWidth = width
        updateSidebarPreview(for: width)
    }

    private func saveWidths() {
        // Commit logical preferences only after AppKit finishes tracking, rather than changing
        // them from inside its resize notification. A plain drag still saves the comfortable width.
        if let density = pendingDensity {
            commitDensity(density)
        } else if compact {
            // A rail drag that didn't cross the expansion threshold settles back to the rail.
            updateSidebarDensity(compact: true)
        } else if !sidebarItem.isCollapsed {
            browser.sidebarWidth = sidebarItem.viewController.view.frame.width
        }
        if !panelItem.isCollapsed { browser.panelWidth = panelItem.viewController.view.frame.width }
        // The right panel keeps its drag-to-hide behavior; the sidebar's button owns hiding.
        if panelItem.isCollapsed, browser.panel != nil { browser.panel = nil }
    }

    // MARK: Split view delegate

    override func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat,
                            ofSubviewAt dividerIndex: Int) -> CGFloat {
        // NSSplitViewController doesn't implement this optional delegate method, so calling super
        // raises an unrecognized-selector exception. Returning the proposal is AppKit's default.
        guard dividerIndex == 0, !sidebarItem.isCollapsed else { return proposedPosition }
        let railWidth = TabDensity.compactRailWidth
        let boundedPosition = min(max(proposedPosition, railWidth), 420)
        if animatingSidebarWidth {
            // Let the animation pass through intermediate widths; the resting clamp resumes at
            // completion, when the logical density and target width already agree.
            return boundedPosition
        }
        guard draggingDivider else {
            // At rest the rail stays fixed and the comfortable column keeps its normal minimum.
            return compact ? railWidth : min(max(proposedPosition, Sidebar.minimumWidth), 420)
        }
        // Follow the pointer through intermediate widths instead of snapping the frame at the
        // threshold. Every view previews the same target; logical preferences commit on release.
        updateSidebarPreview(for: boundedPosition)
        return boundedPosition
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard draggingDivider || animatingSidebarWidth else { return }
        updateLiveSidebarWidth()
    }

    /// Collapsed columns keep their divider: it's the gap between the page and the window edge.
    override func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool { false }

    /// A collapsed column's divider can't be dragged open; the buttons and shortcuts open it.
    override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                            forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
        let neighbour = dividerIndex == 0 ? sidebarItem : panelItem
        if neighbour.isCollapsed { return .zero }
        // A little wider than drawn, so the edge is easy to catch.
        return proposedEffectiveRect.insetBy(dx: -3, dy: 0)
    }
}

/// The split view itself: clear dividers as wide as the gap around the page, and live-resize
/// signalling to the web views while one drags.
final class ColumnsSplitView: NSSplitView {
    var pageView: () -> NSView? = { nil }
    /// Called before AppKit starts tracking the divider, including a plain click.
    var onDragBegan: () -> Void = {}
    /// After a click on a divider: whether it actually moved anything.
    var onDragEnded: (_ moved: Bool) -> Void = { _ in }

    override var dividerThickness: CGFloat { PageCard.inset }
    override var dividerColor: NSColor { .clear }
    override func drawDivider(in rect: NSRect) {}

    /// NSSplitView tracks a divider drag inside `mouseDown`, so this brackets the whole drag.
    override func mouseDown(with event: NSEvent) {
        onDragBegan()
        let webViews = beginLiveResize()
        let before = subviews.map(\.frame)
        super.mouseDown(with: event)
        Self.endLiveResize(webViews)
        // A plain click on a divider (or the gap around the page) mustn't touch the app's state.
        onDragEnded(subviews.map(\.frame) != before)
    }

    /// Tells every web view in the page column that a live resize has started, like a window resize.
    func beginLiveResize() -> [NSView] {
        guard let root = pageView() else { return [] }
        let webViews = Self.webViews(in: root)
        webViews.forEach { $0.viewWillStartLiveResize() }
        return webViews
    }

    static func endLiveResize(_ webViews: [NSView]) {
        webViews.forEach { $0.viewDidEndLiveResize() }
    }

    private static func webViews(in view: NSView) -> [NSView] {
        if view is WKWebView { return [view] }
        return view.subviews.flatMap(webViews)
    }
}

// MARK: - Columns

/// Sidebar layouts with a top address put navigation across the whole window rather than
/// duplicating it in the sidebar; the density choice independently selects full rows or the rail.
/// The bar carries the traffic lights too: AppKit's window buttons need 60 pt plus their gap
/// (WindowButtons.width is 74), which the 52 pt rail could never fit, so they live here at the
/// window's top-left and the rail below starts with its New Tab button.
struct CompactTopBar: View {
    @Environment(Browser.self) private var browser

    /// The bar's full height including its top padding, for overlays that must clear it.
    static let outerHeight: CGFloat = 38
    private static let leadingInset: CGFloat = 10
    private static let itemSpacing: CGFloat = 2
    private static let addressLeadingInset: CGFloat = 6

    /// An expanded sidebar sits below this bar. Keep its controls in the sidebar's column and
    /// start the address at the page column's leading edge; the compact rail is too narrow to split.
    private var alignsAddressWithPage: Bool {
        browser.displayedTabLayout == .sidebar && browser.displayedTabDensity == .comfortable
            && browser.displayedShowsTopControlsBar && browser.isSidebarDocked
    }

    @ViewBuilder private var navigationControls: some View {
        WindowButtons(isFullScreen: browser.isFullScreen)
            .frame(width: WindowButtons.width, height: 28)
        SidebarIconButton(symbol: "sidebar.left", help: Shortcuts.shared.help(browser.isSidebarDocked ? "Hide Sidebar" : "Keep Sidebar Open", .sidebar)) {
            browser.toggleSidebar()
        }
        // The page-aligned region has a fixed width. Give its spare room to this spacer so the
        // window/sidebar controls stay left while navigation sits immediately before the URL bar.
        if alignsAddressWithPage {
            Spacer(minLength: 0)
        }
        SidebarIconButton(symbol: "chevron.left", help: Shortcuts.shared.help("Back", .back), enabled: browser.currentTab?.canGoBack == true) { browser.goBack() }
        SidebarIconButton(symbol: "chevron.right", help: Shortcuts.shared.help("Forward", .forward), enabled: browser.currentTab?.canGoForward == true) { browser.goForward() }
        if browser.currentTab?.isLoading == true {
            SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help("Stop", .stop)) { browser.stopLoading() }
        } else {
            SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help("Reload", .reload), enabled: browser.currentTab?.url != nil) { browser.reload() }
        }
    }

    var body: some View {
        let pageAligned = alignsAddressWithPage
        HStack(spacing: Self.itemSpacing) {
            HStack(spacing: Self.itemSpacing) { navigationControls }
                .frame(width: pageAligned ? max(0, browser.effectiveSidebarWidth + PageCard.inset - Self.leadingInset - Self.itemSpacing - Self.addressLeadingInset) : nil,
                       alignment: .leading)
            AddressPill(showsExtensionsMenu: false, trailingInset: 8)
                .frame(maxWidth: .infinity)
                .padding(.leading, Self.addressLeadingInset)
            // The extensions menu belongs beside the URL pill, not inside its glass.
            ExtensionsMenu()
                .padding(.leading, 2)
        }
        .frame(height: Self.outerHeight - 6)
        .padding(.top, 6)
        .padding(.leading, Self.leadingInset)
        .padding(.trailing, 12)
        // No bar-owned background or glass: the window's shared surface continues behind the
        // controls and into the page, leaving the URL pill as the only glass element here.
        // Swiping sideways across the bar changes space, as in the sidebar and the top tab bar.
        .background { SpaceSwipeArea { browser.selectAdjacentSpace($0) } }
    }
}

/// The page, with the gap above and below it. The dividers make the gaps at its sides.
/// Both tab bars live at the window level (BrowserWindow), so they can span the sidebar column as
/// well as the page; this column is the page alone.
private struct PageColumn: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        PageArea()
            .background(PageCardMarker(browser: browser))
            .padding(.vertical, PageCard.inset)
    }
}

/// The right panel's column. It keeps showing the last tool while it slides shut.
private struct PanelColumn: View {
    @Environment(Browser.self) private var browser
    @State private var lastTool = Preferences.lastPanelTool

    var body: some View {
        RightPanel(toolID: browser.panel ?? lastTool)
            // Never wider than the column: content that wants more is clipped inside the card, so
            // the card keeps its left edge and rounded corners at any width.
            .frame(minWidth: 0, maxWidth: .infinity)
            .padding(.vertical, PageCard.inset)
            .padding(.trailing, PageCard.inset)
            .onChange(of: browser.panel) { _, new in if let new { lastTool = new } }
    }
}
