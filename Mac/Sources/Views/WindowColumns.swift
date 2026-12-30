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
    /// A tab dragged out of the sidebar is drawn by the sidebar, so its column stops clipping.
    var tabLifted = false

    func makeNSViewController(context: Context) -> ColumnsController {
        ColumnsController(browser: browser, sidebarDocked: sidebarDocked, panelOpen: panelOpen, compact: sidebarCompact)
    }

    func updateNSViewController(_ controller: ColumnsController, context: Context) {
        controller.setSidebar(docked: sidebarDocked, compact: sidebarCompact)
        controller.setPanel(open: panelOpen)
        controller.setTabLifted(tabLifted)
    }
}

@MainActor
final class ColumnsController: NSSplitViewController {
    private let browser: Browser
    private let sidebarItem: NSSplitViewItem
    private let pageItem: NSSplitViewItem
    private let panelItem: NSSplitViewItem
    private var startsDocked: Bool
    private var startsOpen: Bool
    private var compact: Bool
    private var tabLifted = false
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
    private var sidebarWidthLink: CADisplayLink?
    /// The width animation under way: where from, where to, and when it began.
    private var sidebarWidthMove: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?

    // MARK: Edge swipe detection

    /// Monitors trackpad swipes near the window's right edge to toggle the panel.
    /// Only fires when the cursor is *inside* the window, so it coexists with
    /// macOS Notification Center (which claims swipes from the screen edge).
    private let swipeMonitor = SwipeMonitorToken()
    /// Monitors clicks in a narrow right-edge zone to open the panel. Kept much
    /// narrower than the swipe zone so the web view's scrollbar thumb — which
    /// sits a few points in from the edge — stays fully clickable and draggable.
    private let clickMonitor = SwipeMonitorToken()
    private var lastSwipeTrigger: Date = .distantPast
    private let swipeEdgeWidth: CGFloat = 32
    /// Click zone is intentionally narrow: the scrollbar thumb occupies roughly
    /// the rightmost 15pt, so anything wider would swallow scrollbar drags.
    private let clickEdgeWidth: CGFloat = 6
    private let swipeMinDelta: CGFloat = 25
    private let swipeCooldown: TimeInterval = 0.8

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

        startSwipeMonitor()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Edge swipe monitor

    /// Starts monitoring for horizontal trackpad swipes near the window's right edge.
    /// A deliberate leftward swipe toggles the panel. The velocity threshold and
    /// cooldown prevent accidental triggers; checking the cursor is inside the window
    /// means macOS Notification Center (screen-edge swipes) still works independently.
    private func startSwipeMonitor() {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            guard let window = self.view.window,
                  event.window === window else { return event }

            // Cursor must be within the right edge zone of the window.
            let location = window.mouseLocationOutsideOfEventStream
            let distanceFromRight = window.frame.width - ReadingDirection.x(location.x, in: window.frame.width)
            guard distanceFromRight >= 0 && distanceFromRight <= self.swipeEdgeWidth else {
                return event
            }

            // Must be a deliberate horizontal swipe, not a scroll.
            let deltaX = event.scrollingDeltaX * ReadingDirection.sign
            guard abs(deltaX) >= self.swipeMinDelta else { return event }

            // Determine swipe direction. With natural scrolling, swiping left
            // (fingers move left) produces positive deltaX.
            let isLeftward = event.isDirectionInvertedFromDevice ? deltaX > 0 : deltaX < 0
            guard isLeftward else { return event }

            // Cooldown to prevent rapid-fire toggling.
            let now = Date()
            guard now.timeIntervalSince(self.lastSwipeTrigger) > self.swipeCooldown else {
                return event
            }

            self.lastSwipeTrigger = now
            DispatchQueue.main.async {
                self.browser.togglePanel()
            }

            // Consume the event so the page doesn't also scroll horizontally.
            return nil
        }
        swipeMonitor.token = monitor

        // Edge-click to open the panel. Only fires when the panel is closed and
        // the click lands in the narrow edge zone — wide enough to be a useful
        // target, narrow enough that the scrollbar thumb (which sits further in)
        // remains fully interactive.
        let clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return event }
            guard let window = self.view.window,
                  event.window === window else { return event }
            guard self.browser.panel == nil else { return event }

            let location = window.mouseLocationOutsideOfEventStream
            let distanceFromRight = window.frame.width - ReadingDirection.x(location.x, in: window.frame.width)
            guard distanceFromRight >= 0 && distanceFromRight <= self.clickEdgeWidth else {
                return event
            }

            DispatchQueue.main.async {
                self.browser.togglePanel()
            }
            return nil
        }
        self.clickMonitor.token = clickMonitor
    }

    deinit {
        swipeMonitor.cleanup()
        clickMonitor.cleanup()
    }

    private static func host<V: View>(_ view: V, _ browser: Browser) -> NSViewController {
        let host = NSHostingController(rootView: view.environment(browser).environment(browser.library)
            .followsReduceMotion()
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
        // The grips over the dividers aren't columns.
        split.arrangesAllSubviews = false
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
            sidebarGrip.dragEnded()
            panelGrip.dragEnded()
        }
        split.touchDivider = { [weak self] in self?.divider(touchedAt: $0) }
        split.onTouchDrag = { [weak self] divider, held in
            guard let self else { return }
            (divider == 0 ? sidebarGrip : panelGrip).hold(held)
        }
        splitView = split
        super.loadView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addSplitViewItem(sidebarItem)
        addSplitViewItem(pageItem)
        addSplitViewItem(panelItem)
        splitView.addSubview(sidebarGrip)
        splitView.addSubview(panelGrip)
    }

    private let sidebarGrip = DividerGrip()
    private let panelGrip = DividerGrip()

    /// Over the gap between the page and each open column.
    private func placeGrips() {
        let page = pageItem.viewController.view.convert(pageItem.viewController.view.bounds, to: splitView)
        for (grip, item) in [(sidebarGrip, sidebarItem), (panelGrip, panelItem)] {
            grip.isHidden = item.isCollapsed || item.viewController.view.isHidden
            guard !grip.isHidden else { continue }
            let column = item.viewController.view.convert(item.viewController.view.bounds, to: splitView)
            let gap = column.midX < page.midX ? column.maxX : page.maxX
            grip.frame = CGRect(x: gap - Self.gripOverhang, y: 0,
                                width: splitView.dividerThickness + 2 * Self.gripOverhang, height: splitView.bounds.height)
        }
    }

    /// The divider of an open column with a finger at `point`, and where it is now. A finger can land well over the
    /// column, but hardly over the page, whose own swipes start at its edges.
    private func divider(touchedAt point: NSPoint) -> (index: Int, position: CGFloat)? {
        for (index, grip) in [sidebarGrip, panelGrip].enumerated() where !grip.isHidden {
            let gap = grip.frame.insetBy(dx: Self.gripOverhang, dy: 0)
            let columnOnLeft = (index == 0) != ReadingDirection.isRightToLeft
            // The rail is mostly icons, with little edge to spare.
            let over: CGFloat = index == 0 && compact ? 10 : 22
            let left: CGFloat = columnOnLeft ? over : 8, right: CGFloat = columnOnLeft ? 8 : over
            guard point.x >= gap.minX - left, point.x <= gap.maxX + right else { continue }
            return (index, index == 0 ? sidebarItem.viewController.view.frame.width
                        : splitView.bounds.width - panelItem.viewController.view.frame.width - splitView.dividerThickness)
        }
        return nil
    }

    /// How far a divider can be caught past the gap on either side.
    private static let gripOverhang: CGFloat = 3

    /// Sets the saved widths once there's a size to set them in, then collapses what starts closed.
    /// Collapsed columns come back at the width they had, so both are placed open first.
    override func viewDidLayout() {
        super.viewDidLayout()
        // Never let a transition or a stale dock flag show a side tab strip beside TopTabBar.
        sidebarItem.viewController.view.isHidden = browser.displayedShowsTopTabBar
        updateSidebarClip()
        placeGrips()
        guard !placed, splitView.bounds.width > 0 else {
            restoreSqueezedSidebar()
            return
        }
        placed = true
        splitView.setPosition(browser.effectiveSidebarWidth, ofDividerAt: 0)
        splitView.setPosition(splitView.bounds.width - browser.panelWidth - splitView.dividerThickness, ofDividerAt: 1)
        sidebarItem.isCollapsed = !startsDocked
        panelItem.isCollapsed = !startsOpen
    }

    func setTabLifted(_ lifted: Bool) {
        guard lifted != tabLifted else { return }
        tabLifted = lifted
        updateSidebarClip()
    }

    private func updateSidebarClip() {
        // The compact rail's hover close badge overhangs its tile's top-right corner, past the
        // column's edge into the divider strip — and the split view clips each item's content to
        // the column, which sliced the badge in half. Lift that clip up the item's view chain
        // (compact, or while a tab is dragged, which may go anywhere in the window). The rail's own scroll and list clips still handle scrolling and
        // space-switch animations.
        if browser.displayedTabDensity == .compact || tabLifted {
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
        moveToWanted(sidebarItem)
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
        sidebarWidthLink?.invalidate()
        sidebarWidthLink = nil
        sidebarWidthMove = nil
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
        let duration = Motion.reduced ? 0.0 : Motion.dockDuration
        animatingSidebarWidth = true
        browser.liveSidebarWidth = startWidth
        sidebarAnimationWebViews = (splitView as? ColumnsSplitView)?.beginLiveResize() ?? []
        browser.beginSidebarMove()
        // A display link doesn't tick for a window that isn't on screen, so there the width is just set.
        guard duration > 0, abs(targetWidth - startWidth) > 0.5, view.window?.occlusionState.contains(.visible) == true else {
            splitView.setPosition(targetWidth, ofDividerAt: 0)
            finishSidebarWidthAnimation(generation: generation, targetWidth: targetWidth)
            return
        }
        sidebarWidthMove = (startWidth, targetWidth, CACurrentMediaTime())
        // In step with the screen, 120 Hz ones too.
        let link = splitView.displayLink(target: WidthTicker(self), selector: #selector(WidthTicker.tick))
        sidebarWidthLink = link
        link.add(to: .main, forMode: .common)
    }

    /// The same spring as `Motion.dock`, which moves the bars and the page's top at the same time.
    private static let dockSpring = Spring.smooth(duration: Motion.dockDuration)

    /// A display link keeps its target. Through this it doesn't keep the window's columns, should the window
    /// close halfway.
    private final class WidthTicker: NSObject {
        weak var columns: ColumnsController?
        init(_ columns: ColumnsController) { self.columns = columns }

        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let columns else { return link.invalidate() }
            columns.stepSidebarWidth(link)
        }
    }

    private func stepSidebarWidth(_ link: CADisplayLink) {
        guard let move = sidebarWidthMove else { return }
        let distance = move.to - move.from
        let moved = Self.dockSpring.value(target: distance, time: max(0, link.targetTimestamp - move.start))
        if abs(distance - moved) < 0.5 {
            finishSidebarWidthAnimation(generation: sidebarWidthAnimationGeneration, targetWidth: move.to)
        } else {
            splitView.setPosition(move.from + moved, ofDividerAt: 0)
        }
    }

    private func finishSidebarWidthAnimation(generation: Int, targetWidth: CGFloat) {
        guard sidebarWidthAnimationGeneration == generation else { return }
        sidebarWidthLink?.invalidate()
        sidebarWidthLink = nil
        sidebarWidthMove = nil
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
            density = boundedWidth >= Self.railSwitchWidth ? .comfortable : nil
        } else {
            // The full sidebar stays full until the drag gets close to the rail, not at its own
            // minimum width: narrowing it a little shouldn't flip it to icons.
            density = boundedWidth < Self.railSwitchWidth ? .compact : nil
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
            // A drag past the minimum has already given the column its new comfortable width; a
            // shorter one keeps the saved width, so the sidebar opens as it was before the rail.
            let dragged = sidebarItem.viewController.view.frame.width
            if dragged >= Sidebar.minimumWidth { browser.sidebarWidth = dragged }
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
        moveToWanted(panelItem)
    }

    /// The column's hard minimum is the rail's width so a drag can reach it. That also lets AppKit
    /// squeeze a resting full sidebar while the window is still being sized at launch, leaving the
    /// full sidebar cut off in a column narrower than it can draw. When at rest and there's room
    /// for the page beside it, put the column back at the width the layout wants.
    private func restoreSqueezedSidebar() {
        guard placed, !draggingDivider, !animatingSidebarWidth, !sidebarItem.isCollapsed else { return }
        let wanted = browser.effectiveSidebarWidth
        guard sidebarItem.viewController.view.frame.width < wanted - 1 else { return }
        let panel = panelItem.isCollapsed ? 0 : panelItem.viewController.view.frame.width + splitView.dividerThickness
        let room = splitView.bounds.width - panel - splitView.dividerThickness - pageItem.minimumThickness
        guard room >= wanted else { return }
        // Deferred: moving a divider from inside layout would re-enter it.
        DispatchQueue.main.async { [weak self] in
            guard let self, !draggingDivider, !animatingSidebarWidth, !sidebarItem.isCollapsed,
                  sidebarItem.viewController.view.frame.width < browser.effectiveSidebarWidth - 1 else { return }
            splitView.setPosition(browser.effectiveSidebarWidth, ofDividerAt: 0)
        }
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

    /// Opens or closes a column, right after the SwiftUI update that asked for it. Moved within the update, the
    /// split view lays out at once and asks SwiftUI for sizes it's still working out, a cycle it warns about.
    private func moveToWanted(_ item: NSSplitViewItem) {
        guard item.isCollapsed != wantsCollapsed(item) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            animate(item, collapsed: wantsCollapsed(item))
        }
    }

    private func animate(_ item: NSSplitViewItem, collapsed: Bool) {
        guard item.isCollapsed != collapsed else { return }
        let webViews = (splitView as? ColumnsSplitView)?.beginLiveResize() ?? []
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reduced ? 0 : Motion.dockDuration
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

    /// How far past the rail a drag has to end for the release to open the full sidebar.
    private static let railExpandSlop: CGFloat = 24
    /// Where a live drag switches between the rail and the full sidebar, in both directions.
    private static let railSwitchWidth: CGFloat = TabDensity.compactRailWidth + 60

    private func saveWidths() {
        // Commit logical preferences only after AppKit finishes tracking, rather than changing
        // them from inside its resize notification. A plain drag still saves the comfortable width.
        if let density = pendingDensity {
            commitDensity(density)
        } else if compact {
            // Dragging the rail outwards and letting go means "expand": short of the full
            // sidebar's minimum width it still opens the full sidebar at its saved width. Only a
            // nudge settles back to the rail.
            if sidebarItem.viewController.view.frame.width >= TabDensity.compactRailWidth + Self.railExpandSlop {
                commitDensity(.comfortable)
            } else {
                updateSidebarDensity(compact: true)
            }
        } else if !sidebarItem.isCollapsed {
            // Let go between the switch point and the full sidebar's minimum: spring back to it.
            let width = sidebarItem.viewController.view.frame.width
            browser.sidebarWidth = max(width, Sidebar.minimumWidth)
            if width < Sidebar.minimumWidth { animateSidebarWidth(to: Sidebar.minimumWidth) }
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
        placeGrips()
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
        return proposedEffectiveRect.insetBy(dx: -Self.gripOverhang, dy: 0)
    }
}

/// Shows that a column's edge can be dragged: the resize cursor, and a small handle halfway down the gap.
/// It never takes a click, so the split view still does the dragging.
private final class DividerGrip: NSView {
    private static let size = CGSize(width: 4, height: 36)
    private let handle = CALayer()
    private var isShown = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        handle.cornerRadius = Self.size.width / 2
        handle.opacity = 0
        layer?.addSublayer(handle)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { handle.backgroundColor = NSColor.secondaryLabelColor.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { track(event) }
    override func mouseEntered(with event: NSEvent) { track(event) }
    override func mouseMoved(with event: NSEvent) { track(event) }
    // While a button is down the split view is dragging, and the pointer can be ahead of the gap.
    override func mouseExited(with event: NSEvent) { if NSEvent.pressedMouseButtons == 0 { show(false) } }
    override func viewDidHide() { super.viewDidHide(); show(false) }

    private func track(_ event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return show(false) }
        NSCursor.resizeLeftRight.set()
        show(true)
    }

    /// Shown while a finger drags the divider.
    func hold(_ held: Bool) { show(held) }

    /// After a drag, which ends without telling this view where the pointer is.
    func dragEnded() {
        guard let window, isShown else { return }
        show(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        handle.frame = CGRect(x: bounds.midX - Self.size.width / 2, y: bounds.midY - Self.size.height / 2,
                              width: Self.size.width, height: Self.size.height)
        CATransaction.commit()
    }

    private func show(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        CATransaction.begin()
        CATransaction.setAnimationDuration(Motion.reduced ? 0 : 0.15)
        handle.opacity = shown ? 0.7 : 0
        CATransaction.commit()
    }
}

/// The split view itself: clear dividers as wide as the gap around the page, and live-resize
/// signalling to the web views while one drags.
final class ColumnsSplitView: NSSplitView, TouchPanTarget {
    var pageView: () -> NSView? = { nil }
    /// Called before AppKit starts tracking the divider, including a plain click.
    var onDragBegan: () -> Void = {}
    /// After a click on a divider: whether it actually moved anything.
    var onDragEnded: (_ moved: Bool) -> Void = { _ in }
    /// The divider a finger at a point in this view would take hold of, and its position.
    var touchDivider: (NSPoint) -> (index: Int, position: CGFloat)? = { _ in nil }
    /// A finger took hold of a divider, or let go of it.
    var onTouchDrag: (_ divider: Int, _ held: Bool) -> Void = { _, _ in }
    private var touched: (index: Int, position: CGFloat)?
    private var touchedColumn = false
    /// What a drag by touch has to put right at its end. Nil until the finger moves the divider.
    private var touchDrag: (webViews: [NSView], before: [NSRect])?

    override var dividerThickness: CGFloat { PageCard.inset }
    override var dividerColor: NSColor { .clear }
    override func drawDivider(in rect: NSRect) {}

    /// NSSplitView tracks a divider drag inside `mouseDown`, so this brackets the whole drag.
    override func mouseDown(with event: NSEvent) {
        guard touchDrag == nil else { return }
        onDragBegan()
        let webViews = beginLiveResize()
        let before = subviews.map(\.frame)
        super.mouseDown(with: event)
        Self.endLiveResize(webViews)
        // A plain click on a divider (or the gap around the page) mustn't touch the app's state.
        onDragEnded(subviews.map(\.frame) != before)
    }

    // MARK: Touch. A finger never gets to `mouseDown`'s tracking in a way that can be counted on, so it has its own.

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { TouchInput.shared.add(self) }
    }

    func touchPan(startingAt point: NSPoint) -> TouchPanKind? {
        let point = convert(point, from: nil)
        guard touchDrag == nil, bounds.contains(point) else { return nil }
        touched = touchDivider(point)
        guard let touched else { return nil }
        let divider = ReadingDirection.isRightToLeft ? bounds.width - touched.position : touched.position
        touchedColumn = abs(point.x - divider) > 8
        return .divider
    }

    /// Further over the column there are tabs to hold. On the divider itself there's nothing else to do.
    var touchPanYieldsToHold: Bool { touchedColumn }

    func touchPanMoved(by dx: CGFloat) {
        guard let touched else { return }
        if touchDrag == nil {
            onDragBegan()
            touchDrag = (beginLiveResize(), subviews.map(\.frame))
            onTouchDrag(touched.index, true)
        }
        setPosition(touched.position + dx * ReadingDirection.sign, ofDividerAt: touched.index)
    }

    func touchPanEnded(cancelled: Bool) {
        guard let touched, let drag = touchDrag else { return }
        self.touched = nil
        touchDrag = nil
        Self.endLiveResize(drag.webViews)
        onTouchDrag(touched.index, false)
        onDragEnded(subviews.map(\.frame) != drag.before)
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
        SidebarIconButton(symbol: "sidebar.leading", help: Shortcuts.shared.help(browser.isSidebarDocked ? String(localized: "Hide Sidebar") : String(localized: "Keep Sidebar Open"), .sidebar)) {
            browser.toggleSidebar()
        }
        // The page-aligned region has a fixed width. Give its spare room to this spacer so the
        // window/sidebar controls stay left while navigation sits immediately before the URL bar.
        if alignsAddressWithPage {
            Spacer(minLength: 0)
        }
        SidebarIconButton(symbol: "chevron.backward", help: Shortcuts.shared.help(String(localized: "Back"), .back), enabled: browser.currentTab?.canGoBack == true) { browser.goBack() }
        SidebarIconButton(symbol: "chevron.forward", help: Shortcuts.shared.help(String(localized: "Forward"), .forward), enabled: browser.currentTab?.canGoForward == true) { browser.goForward() }
        if browser.currentTab?.isLoading == true {
            SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Stop"), .stop)) { browser.stopLoading() }
        } else {
            SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help(String(localized: "Reload"), .reload), enabled: browser.currentTab?.url != nil) { browser.reload() }
        }
    }

    var body: some View {
        let pageAligned = alignsAddressWithPage
        HStack(spacing: Self.itemSpacing) {
            HStack(spacing: Self.itemSpacing) { navigationControls }
                .modifier(SidebarColumn(isOn: pageAligned, less: Self.leadingInset + Self.itemSpacing + Self.addressLeadingInset - PageCard.inset))
            AddressPill(showsExtensionsMenu: false, trailingInset: 8, syncsWithPage: true)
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
        .background { SpaceSwipeArea(takesTouch: false) { browser.selectAdjacentSpace($0) } }
    }
}

/// As wide as the full sidebar below, less what's already used, and never narrower than its controls: the column
/// passes through less as it opens from the rail. A modifier of its own, so only the width follows a drag.
private struct SidebarColumn: ViewModifier {
    @Environment(Browser.self) private var browser
    let isOn: Bool
    let less: CGFloat

    func body(content: Content) -> some View {
        content.frame(width: isOn ? max(browser.effectiveSidebarWidth, Sidebar.minimumWidth) - less : nil, alignment: .leading)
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

extension EnvironmentValues {
    /// Whether the right panel is open. Closed, its last tool stays as it was (a half-written note, say), so a tool
    /// that measures or animates stops itself.
    @Entry var isPanelShown = true
}

/// The right panel's column. It keeps showing the last tool while it slides shut.
private struct PanelColumn: View {
    @Environment(Browser.self) private var browser
    @State private var lastTool = Preferences.lastPanelTool
    /// Open, or still sliding shut.
    @State private var isShown = false

    var body: some View {
        RightPanel(toolID: browser.panel ?? lastTool)
            .environment(\.isPanelShown, isShown || browser.panel != nil)
            // Never wider than the column: content that wants more is clipped, so the panel keeps its
            // left edge at any width.
            .frame(minWidth: 0, maxWidth: .infinity)
            // The divider's width is part of the panel's margin, or it would be wider beside the page than at
            // the window's edge.
            .padding(.leading, -PageCard.inset)
            .onChange(of: browser.panel) { _, new in if let new { lastTool = new } }
            .task(id: browser.panel == nil) {
                if browser.panel != nil { isShown = true; return }
                try? await Task.sleep(for: .seconds(0.6))
                if !Task.isCancelled { isShown = false }
            }
    }
}

// MARK: - Swipe Monitor Token

/// A Sendable wrapper around an NSEvent local monitor token, so it can be stored
/// on a @MainActor class and cleaned up from a nonisolated deinit.
///
/// The token is transferred to the main actor for removal, since NSEvent
/// monitors must be removed on the thread that created them.
final class SwipeMonitorToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _token: Any?

    var token: Any? {
        get { lock.withLock { _token } }
        set { lock.withLock { _token = newValue } }
    }

    /// Removes the monitor. Safe to call from any thread; the actual removal
    /// is dispatched to the main actor.
    func cleanup() {
        let t = lock.withLock { () -> Any? in
            let current = _token
            _token = nil
            return current
        }
        guard let t else { return }
        Task { @MainActor in
            NSEvent.removeMonitor(t)
        }
    }
}
