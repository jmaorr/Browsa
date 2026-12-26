import SwiftUI
import AppKit
import WebKit
import BrowserCore

// MARK: - Page column

/// Split View's page column: two or three page cards side by side, with the window's usual gap
/// between them. The gaps are dividers you can drag (double-click one to even the panes up), with a
/// button in the middle that unlinks the pages on either side.
/// Clicking into a pane brings it to the front: the address bar, find, Reader and ⌘W act on it.
struct SplitPages: View {
    @Environment(Browser.self) private var browser
    let tabs: [BrowserTab]
    /// The pane widths when a divider drag started.
    @State private var dragStart: [Double]?
    /// The widths while a divider is dragged. Kept here and saved once when the drag ends, so the
    /// sidebar and everything else watching splits doesn't redraw on every frame of the drag.
    @State private var liveWidths: [Double]?
    @State private var liveWebViews: [NSView] = []
    /// The pane whose handle shows: the one the pointer is near the top of. One at a time.
    @State private var handlePane: Int?
    /// The pane whose control panel is open. Its handle stays out whatever the pointer does.
    @State private var panelPane: Int?
    /// The pane whose panel just closed: its pill stays a moment so the panel can shrink back into it.
    @State private var closingPane: Int?
    /// The pane being moved by its controls, how far it's been pulled, and the place it would take. The split itself
    /// only changes once it has landed.
    @State private var movingPane: UUID?
    @State private var pull: CGFloat = 0
    @State private var landing = 0
    @State private var isSettling = false

    private static let minimumPane: CGFloat = 240
    /// How far the divider's grab zone reaches over each pane, past the visible gap.
    static let grabOverhang: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let gap = PageCard.inset
            // A tab held over the split: the pages make room for it, at the widths they'll have (`SplitDropPreview`).
            let drop = browser.splitDrop
            let shares = tabs.count + (drop == nil ? 0 : 1)
            let available = max(1, geo.size.width - gap * CGFloat(shares - 1))
            let room = available / CGFloat(shares) + gap
            let widths = drop != nil ? tabs.map { _ in 1 / Double(shares) } : liveWidths.flatMap { $0.count == tabs.count ? $0 : nil } ?? browser.splitWidths(tabs)
            HStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { i, tab in
                    SplitPane(tab: tab, index: i, count: tabs.count, isFront: tab.id == browser.currentTab?.id,
                              showsHandle: handlePane == i || panelPane == i || closingPane == i || movingPane == tab.id,
                              isMoving: movingPane == tab.id,
                              onMove: { movePane(tab, i, by: $0, widths: widths.map { available * $0 }, gap: gap) },
                              onLand: { landPane(tab, i, widths: widths.map { available * $0 }, gap: gap) },
                              panelOpen: Binding(get: { panelPane == i }, set: { open in
                                  withAnimation(Motion.snappy) {
                                      if open {
                                          panelPane = i
                                      } else if panelPane == i {
                                          panelPane = nil
                                          closingPane = i
                                      }
                                  }
                                  if !open {
                                      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                          if closingPane == i { withAnimation(Motion.snappy) { closingPane = nil } }
                                      }
                                  }
                              }))
                        .frame(width: max(0, available * widths[i]))
                        .padding(.leading, drop == i ? room : 0)
                        .padding(.trailing, i == tabs.count - 1 && drop == tabs.count ? room : 0)
                        .offset(x: paneOffset(i, tab, widths: widths.map { available * $0 }, gap: gap))
                        .zIndex(movingPane == tab.id ? 2 : 0)
                    if i < tabs.count - 1 {
                        // The gap is only 6pt, so the grab zone reaches a few points over each
                        // pane's edge, and sits above the pages so they can't take the cursor.
                        Color.clear
                            .frame(width: gap)
                            .overlay {
                                SplitDivider(
                                    onDrag: { drag(i, by: $0, available: available) },
                                    onEnd: endDrag,
                                    onDoubleClick: { withAnimation(Motion.snappy) { browser.evenSplit(tabs) } },
                                    onUnlink: { withAnimation(Motion.snappy) { browser.unlinkSplit(after: tabs[i]) } })
                                    // Wide enough for the scissors; only the grab zone and the button itself take clicks.
                                    .frame(width: SplitDivider.Handle.buttonSize + 8)
                            }
                            .zIndex(1)
                    }
                }
            }
            .coordinateSpace(.named(Self.space))
            // One watcher for the whole split decides which handle shows. Hover tracking per pane
            // over the web views misses moves and sticks; an AppKit tracking area doesn't.
            .overlay {
                PageHoverTracker { point in
                    guard movingPane == nil else { return }
                    let pane = point.flatMap { p in
                        p.y < Self.handleDepth + (browser.displayedUsesIntegratedAddressBar ? IntegratedAddressBar.height : 0) ? paneIndex(atX: ReadingDirection.x(p.x, in: geo.size.width), widths: widths, available: available, gap: gap) : nil
                    }
                    if pane != handlePane { withAnimation(Motion.snappy) { handlePane = pane } }
                }
            }
            // Under the first pane's top edge when it isn't opened from the sidebar.
            .overlay(alignment: .topLeading) {
                Color.clear.frame(width: 60, height: 1).padding(.leading, 24).allowsHitTesting(false)
                    .modifier(SplitStylePopover(tabs: tabs, fromSidebar: false, edge: .bottom))
            }
            .onChange(of: tabs.map(\.id)) { panelPane = nil; handlePane = nil; closingPane = nil }
        }
    }

    static let space = "split"

    // MARK: Moving a pane by its controls

    private func paneOffset(_ i: Int, _ tab: BrowserTab, widths: [CGFloat], gap: CGFloat) -> CGFloat {
        guard let movingPane, let from = tabs.firstIndex(where: { $0.id == movingPane }) else { return 0 }
        if i == from { return pull }
        // The ones it has passed step into the room it left.
        if i > from, i <= landing { return -(widths[from] + gap) }
        if i < from, i >= landing { return widths[from] + gap }
        return 0
    }

    private func movePane(_ tab: BrowserTab, _ i: Int, by dx: CGFloat, widths: [CGFloat], gap: CGFloat) {
        guard !isSettling else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if movingPane != tab.id { movingPane = tab.id; landing = i }
            pull = dx
        }
        func middle(_ k: Int) -> CGFloat { widths[..<k].reduce(0) { $0 + $1 + gap } + widths[k] / 2 }
        // Past half of the next one, it takes that one's place.
        let edge = middle(i) + dx + (dx > 0 ? 1 : -1) * widths[i] / 2
        var place = i
        if dx > 0 { while place + 1 < tabs.count, edge > middle(place + 1) { place += 1 } }
        else { while place > 0, edge < middle(place - 1) { place -= 1 } }
        if place != landing { withAnimation(Motion.snappy) { landing = place } }
    }

    private func landPane(_ tab: BrowserTab, _ i: Int, widths: [CGFloat], gap: CGFloat) {
        guard movingPane == tab.id, !isSettling else { return }
        isSettling = true
        let place = landing
        let home = place > i ? widths[(i + 1)...place].reduce(0) { $0 + $1 + gap } : -widths[place..<i].reduce(0) { $0 + $1 + gap }
        withAnimation(Motion.snappy) { pull = home } completion: {
            // Everything is already where it belongs, so the real change shows nothing.
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                for _ in 0..<abs(place - i) { browser.shiftPane(tab, by: place > i ? 1 : -1) }
                movingPane = nil
                pull = 0
                isSettling = false
            }
        }
    }

    /// How far down from a pane's top edge its handle appears.
    static let handleDepth: CGFloat = 44

    /// The pane under `x`, or nil over a gap.
    private func paneIndex(atX x: CGFloat, widths: [Double], available: CGFloat, gap: CGFloat) -> Int? {
        var left: CGFloat = 0
        for (i, w) in widths.enumerated() {
            let right = left + available * w
            if x >= left && x < right { return i }
            left = right + gap
        }
        return nil
    }

    /// Moves the line between pane `i` and the next: one grows as much as the other shrinks.
    private func drag(_ i: Int, by dx: CGFloat, available: CGFloat) {
        if dragStart == nil {
            dragStart = browser.splitWidths(tabs)
            liveWebViews = tabs.compactMap { browser.library.existingController(for: $0)?.page.view }
            // As with a window resize, so the pages reflow the way they do then.
            liveWebViews.forEach { $0.viewWillStartLiveResize() }
        }
        guard var widths = dragStart else { return }
        let pair = widths[i] + widths[i + 1]
        let least = min(pair / 2, Double(Self.minimumPane / available))
        let left = min(max(widths[i] + Double(dx / available), least), pair - least)
        widths[i] = left
        widths[i + 1] = pair - left
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { liveWidths = widths }
    }

    private func endDrag() {
        if let liveWidths { browser.setSplitWidths(liveWidths, for: tabs) }
        liveWidths = nil
        dragStart = nil
        liveWebViews.forEach { $0.viewDidEndLiveResize() }
        liveWebViews = []
    }
}

/// One pane: a page card that comes to the front when clicked. Its controls sit behind a small
/// handle that shows while the pointer is near the pane's top edge (SplitPages decides), and open
/// into a glass panel when it's clicked.
private struct SplitPane: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let index: Int
    let count: Int
    let isFront: Bool
    let showsHandle: Bool
    let isMoving: Bool
    let onMove: (CGFloat) -> Void
    let onLand: () -> Void
    @Binding var panelOpen: Bool
    @GestureState private var held = false
    /// The pointer is on the controls.
    @State private var overControls = false
    @State private var radii = PageCardRadii.flat(PageCard.radius)

    var body: some View {
        PageCardView(tab: tab, isFront: isFront, inSplit: true)
            // The pane in front gets a quiet outline, so it's clear which one the keys go to.
            .overlay {
                PageCardShape(radii: radii)
                    .stroke(Color.primary.opacity(isFront ? 0.16 : 0), lineWidth: 1)
                    // Keep the original inside outline; PageCardShape is not an InsettableShape.
                    .clipShape(PageCardShape(radii: radii))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                if showsHandle {
                    PaneControls(tab: tab, index: index, count: count, open: $panelOpen)
                        // Ahead of the buttons: a click is still theirs, a pull moves the page.
                        .highPriorityGesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(SplitPages.space))
                            .updating($held) { _, held, _ in held = true }
                            .onChanged { onMove($0.translation.width * ReadingDirection.sign) }
                            .onEnded { _ in onLand() })
                        // A drag can end without saying so.
                        .onChange(of: held) { _, now in if !now { onLand() } }
                        .pointerStyle(isMoving ? .grabActive : nil)
                        // They're in the strip along the top that macOS moves the window by. It decides that at the
                        // press, before any gesture, so the window is held still from when the pointer arrives.
                        .onHover { overControls = $0 }
                        .onChange(of: overControls || isMoving) { _, hold in browser.nsWindow?.isMovable = !hold }
                        .onDisappear { overControls = false; browser.nsWindow?.isMovable = true }
                        .padding(.top, 6 + (browser.displayedUsesIntegratedAddressBar ? IntegratedAddressBar.height : 0))
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .top)))
                }
            }
            // On a plain shape behind the pane: on the pane itself the live page would be redrawn off screen
            // for it on every frame of the drag.
            .background {
                PageCardShape(radii: radii)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
                    .opacity(isMoving ? 1 : 0)
            }
            .background(PaneClickWatcher { if !isFront { browser.select(tab) } })
            .animation(Motion.snappy, value: isFront)
    }
}

/// A pane's controls: a small glass grip that morphs into a glass panel hanging from the top of
/// the pane. The panel has the page's controls (back, forward, reload, and the address with its
/// copy link, site menu and extensions) and the pane's Split View actions. Escape or a click
/// outside it morphs it back.
struct PaneControls: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let index: Int
    let count: Int
    @Binding var open: Bool
    @Namespace private var glass

    static let panelWidth: CGFloat = 340

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            if open {
                panel
                    .glassEffect(.regular, in: .rect(cornerRadius: 20, style: .continuous))
                    .glassEffectID("controls", in: glass)
                    .background(OutsideClickWatcher { open = false })
            } else {
                Button {
                    // The panel's address and page buttons act on the tab in front.
                    if !isFront { browser.select(tab) }
                    open = true
                } label: {
                    PageHandleLabel()
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("controls", in: glass)
                .help("Page and Split View controls. Drag to move this page.")
            }
        }
        // Whatever takes the front pane away from this tab closes the panel: its address would
        // show another page.
        .onChange(of: browser.currentTab?.id) { _, id in if open, id != tab.id { open = false } }
        .onChange(of: browser.commandBar != nil) { _, showing in if showing { open = false } }
    }

    private var isFront: Bool { browser.currentTab?.id == tab.id }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                iconButton("chevron.backward", String(localized: "Back"), enabled: tab.canGoBack) { browser.goBack() }
                iconButton("chevron.forward", String(localized: "Forward"), enabled: tab.canGoForward) { browser.goForward() }
                Spacer(minLength: 0)
                iconButton(tab.isLoading ? "xmark" : "arrow.clockwise", tab.isLoading ? String(localized: "Stop") : String(localized: "Reload")) {
                    if tab.isLoading { browser.stopLoading() } else { browser.reload() }
                }
            }
            AddressPill(inPanel: true)
                .padding(.bottom, 6)
            HStack(spacing: 6) {
                ForEach(SplitAction.all(for: tab, index: index, count: count)) { item in
                    Button { act { item.run(browser, tab) } } label: {
                        // The word goes under its icon: side by side, four or five of these don't fit the panel.
                        VStack(spacing: 5) {
                            Image(systemName: item.symbol).font(.system(size: 14, weight: .medium)).frame(height: 16)
                            Text(item.shortTitle).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PanelButtonStyle(isTile: true))
                    .help(item.title)
                }
            }
        }
        .padding(14)
        .frame(width: Self.panelWidth, alignment: .leading)
    }

    /// Behind each button in the panel, so it holds its own against the glass.
    /// Behind every button and the address in the panel, the same for each: near white in light
    /// mode, a lifted grey in dark, so they stand out on the glass.
    static let solidFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.14)
            : NSColor(white: 1, alpha: 0.85)
    })
    private func iconButton(_ symbol: String, _ help: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 18, height: 16)
        }
        .buttonStyle(PanelButtonStyle())
        .disabled(!enabled)
        .help(help)
    }

    private func act(_ action: () -> Void) {
        withAnimation(Motion.snappy) {
            open = false
            action()
        }
    }
}

/// The small grip at the top of a page that its controls or address bar open from.
struct PageHandleLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 18)
            .contentShape(.capsule)
    }
}

/// What can be done to a split from one of its tabs, worded the same in the pane's panel and the
/// tab's sidebar menu.
struct SplitAction: Identifiable {
    let id: String
    /// In the sidebar menu.
    let title: String
    /// On the pane panel's buttons, all in one row.
    let shortTitle: String
    let symbol: String
    let run: @MainActor (Browser, BrowserTab) -> Void

    @MainActor static func all(for tab: BrowserTab, index: Int, count: Int) -> [SplitAction] {
        var items: [SplitAction] = []
        if count < SplitStore.maxPanes {
            items.append(SplitAction(id: "add", title: String(localized: "Add a Tab"), shortTitle: String(localized: "Add"), symbol: "plus") { b, t in b.addPane(toSplitOf: t) })
        }
        if count == 2 {
            items.append(SplitAction(id: "swap", title: String(localized: "Swap Sides"), shortTitle: String(localized: "Swap"), symbol: "arrow.left.arrow.right") { b, t in
                b.shiftPane(t, by: index == 0 ? 1 : -1)
            })
        } else {
            // Named by where they go on screen, so in a mirrored window left is the next one along.
            let mirrored = ReadingDirection.isRightToLeft
            if mirrored ? index < count - 1 : index > 0 {
                items.append(SplitAction(id: "left", title: String(localized: "Move Left"), shortTitle: String(localized: "Left"), symbol: "arrow.left") { b, t in b.shiftPane(t, by: ReadingDirection.isRightToLeft ? 1 : -1) })
            }
            if mirrored ? index > 0 : index < count - 1 {
                items.append(SplitAction(id: "right", title: String(localized: "Move Right"), shortTitle: String(localized: "Right"), symbol: "arrow.right") { b, t in b.shiftPane(t, by: ReadingDirection.isRightToLeft ? -1 : 1) })
            }
        }
        if !tab.isPrivate {
            items.append(SplitAction(id: "style", title: String(localized: "Name and Colour…"), shortTitle: String(localized: "Style"), symbol: "paintpalette") { b, t in
                b.styleSplit(containing: t, fromSidebar: false)
            })
        }
        items.append(SplitAction(id: "separate", title: String(localized: "Separate Tabs"), shortTitle: String(localized: "Separate"), symbol: "arrow.trianglehead.branch") { b, t in
            b.separateSplit(containing: t)
        })
        items.append(SplitAction(id: "close", title: tab.isPinned ? String(localized: "Unload This Tab") : String(localized: "Close This Tab"),
                                 shortTitle: tab.isPinned ? String(localized: "Unload") : String(localized: "Close"), symbol: tab.isPinned ? "minus" : "xmark") { b, t in b.close(t) })
        return items
    }
}

/// The panel's buttons: a solid capsule, or a tile with the address's corners for an icon over a word.
/// The same fill for every one whatever its state; a press darkens it a touch and a disabled button
/// only fades its label.
private struct PanelButtonStyle: ButtonStyle {
    var isTile = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = isTile ? AnyShape(.rect(cornerRadius: 9, style: .continuous)) : AnyShape(.capsule)
        configuration.label
            .padding(.horizontal, isTile ? 3 : 10)
            .frame(minHeight: isTile ? 52 : 26)
            .foregroundStyle(isEnabled ? .primary : .tertiary)
            .background(PaneControls.solidFill, in: shape)
            .overlay(shape.fill(.black.opacity(configuration.isPressed ? 0.06 : 0)))
            .contentShape(shape)
    }
}

/// Tells where the pointer is over the page or the split (top-left origin), or nil once it leaves.
/// A tracking area reaches its owner wherever the pointer is in its rect, whatever view is on
/// top, so the pages can't swallow the moves. Never takes a click.
struct PageHoverTracker: NSViewRepresentable {
    let onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.onMove = onMove
        return view
    }

    func updateNSView(_ view: Tracker, context: Context) { view.onMove = onMove }

    final class Tracker: NSView {
        var onMove: (CGPoint?) -> Void = { _ in }

        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) { report(event) }
        override func mouseMoved(with event: NSEvent) { report(event) }
        override func mouseDragged(with event: NSEvent) { report(event) }
        override func mouseExited(with event: NSEvent) { onMove(nil) }

        private func report(_ event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            onMove(bounds.contains(point) ? point : nil)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Calls back on Escape, or a click anywhere outside this view's frame, while it's on screen.
/// The click still goes where it was headed.
struct OutsideClickWatcher: NSViewRepresentable {
    let onOutside: () -> Void

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.onOutside = onOutside
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) { view.onOutside = onOutside }

    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var onOutside: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                let isEscape = event.type == .keyDown && event.keyCode == 53
                if event.type == .keyDown && !isEscape { return event }
                let location = event.locationInWindow
                let eventWindow = event.window
                // A click in a menu or popup window from inside the panel isn't outside it.
                let swallow = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, eventWindow === window else { return false }
                    if isEscape { self.onOutside(); return true }
                    if !self.bounds.contains(self.convert(location, from: nil)) { self.onOutside() }
                    return false
                }
                return swallow ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The gap between two panes, as an AppKit view on top of the pages: it owns the resize cursor
/// (a page under the pointer can't reset it) and the drag, so the drag stays steady while the
/// panes reflow. A thin grabber shows in the gap while the pointer is on it, around a small button
/// that unlinks the two pages. The button is part of this view, so the pointer never has to leave
/// the gap (and lose it) to get there.
private struct SplitDivider: NSViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onDoubleClick: () -> Void
    let onUnlink: () -> Void

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        update(view)
        return view
    }

    func updateNSView(_ view: Handle, context: Context) { update(view) }

    private func update(_ view: Handle) {
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onDoubleClick = onDoubleClick
        view.onUnlink = onUnlink
    }

    final class Handle: NSView {
        var onDrag: (CGFloat) -> Void = { _ in }
        var onEnd: () -> Void = {}
        var onDoubleClick: () -> Void = {}
        var onUnlink: () -> Void = {}
        private var startX: CGFloat?
        /// Pressed on the button, not yet let go.
        private var pressing = false { didSet { updateGrabber() } }
        private var overButton = false { didSet { if overButton != oldValue { updateGrabber() } } }
        /// The line, above and below the scissors, so it doesn't run through them.
        private let grabbers = [CALayer(), CALayer()]
        private let glass = NSGlassEffectView()
        private let icon = NSImageView()
        static let buttonSize: CGFloat = 28
        /// The gap between the pages and a little over each one's edge.
        private var strip: CGRect { bounds.insetBy(dx: (bounds.width - PageCard.inset) / 2 - SplitPages.grabOverhang, dy: 0) }
        private var buttonFrame: CGRect {
            CGRect(x: bounds.midX - Self.buttonSize / 2, y: bounds.midY - Self.buttonSize / 2, width: Self.buttonSize, height: Self.buttonSize)
        }
        private func isOnButton(_ p: CGPoint) -> Bool { hypot(p.x - bounds.midX, p.y - bounds.midY) <= Self.buttonSize / 2 }
        private var hovering = false { didSet { updateGrabber() } }
        private var dragging = false { didSet { updateGrabber() } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for g in grabbers {
                g.cornerRadius = 1.5
                g.opacity = 0
                layer?.addSublayer(g)
            }
            let look = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            icon.image = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)?.withSymbolConfiguration(look)
            icon.imageScaling = .scaleNone
            icon.frame = CGRect(x: 0, y: 0, width: Self.buttonSize, height: Self.buttonSize)
            // Blades up, along the line they cut.
            icon.frameCenterRotation = 90
            let holder = NSView(frame: icon.frame)
            holder.addSubview(icon)
            glass.contentView = holder
            glass.cornerRadius = Self.buttonSize / 2
            glass.alphaValue = 0
            addSubview(glass)
            toolTip = String(localized: "Drag to resize, double-click to even up. Click the scissors to unlink the two pages.")
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(String(localized: "Unlink these pages"))
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let length = min(32, bounds.height / 8), gap = Self.buttonSize / 2 + 5
            glass.frame = buttonFrame
            grabbers[0].frame = CGRect(x: bounds.midX - 1.5, y: bounds.midY + gap, width: 3, height: length)
            grabbers[1].frame = CGRect(x: bounds.midX - 1.5, y: bounds.midY - gap - length, width: 3, height: length)
            CATransaction.commit()
        }

        override func updateLayer() {
            grabbers.forEach { $0.backgroundColor = NSColor.secondaryLabelColor.cgColor }
        }

        /// The page keeps its clicks everywhere but the grab zone, and the scissors while they show.
        override func hitTest(_ point: NSPoint) -> NSView? {
            let p = superview.map { convert(point, from: $0) } ?? point
            return strip.contains(p) || (glass.alphaValue > 0 && isOnButton(p)) ? self : nil
        }

        override func accessibilityPerformPress() -> Bool { onUnlink(); return true }

        private func updateGrabber() {
            grabbers.forEach { $0.opacity = (hovering || dragging) ? (dragging ? 0.8 : 0.5) : 0 }
            let shows = (hovering || pressing) && !dragging, lit = overButton || pressing
            glass.tintColor = lit ? .controlAccentColor : nil
            icon.contentTintColor = lit ? .white : .labelColor
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.reduced ? 0 : 0.15
                glass.animator().alphaValue = shows ? 1 : 0
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
            addTrackingArea(NSTrackingArea(rect: strip, options: [.cursorUpdate, .activeInKeyWindow], owner: self))
        }

        override func resetCursorRects() {
            addCursorRect(strip, cursor: .resizeLeftRight)
            addCursorRect(buttonFrame.intersection(strip), cursor: .arrow)
        }
        override func cursorUpdate(with event: NSEvent) { track(event) }
        override func mouseEntered(with event: NSEvent) { track(event) }
        override func mouseMoved(with event: NSEvent) { track(event) }
        override func mouseExited(with event: NSEvent) { hovering = false; overButton = false }

        private func track(_ event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            // The scissors only come out over the gap, and stay while the pointer is on them.
            let inside = strip.contains(p) || (hovering && isOnButton(p))
            if inside != hovering { hovering = inside }
            overButton = inside && isOnButton(p)
            guard inside else { return }
            (overButton ? NSCursor.arrow : .resizeLeftRight).set()
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if isOnButton(convert(event.locationInWindow, from: nil)) { pressing = true; startX = event.locationInWindow.x; return }
            if event.clickCount == 2 { onDoubleClick(); return }
            startX = event.locationInWindow.x
            dragging = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            if pressing {
                // A press that turns into a drag resizes, as anywhere else in the gap.
                guard abs(event.locationInWindow.x - startX) > 3 else { return }
                pressing = false
                dragging = true
            }
            NSCursor.resizeLeftRight.set()
            onDrag((event.locationInWindow.x - startX) * ReadingDirection.sign)
        }

        override func mouseUp(with event: NSEvent) {
            guard startX != nil else { return }
            startX = nil
            if pressing { pressing = false; onUnlink(); return }
            dragging = false
            onEnd()
        }
    }
}

/// Calls back when a click lands inside this view's frame, without taking the click: the page
/// under it still gets it. A web view handles its own clicks, so watching for them is the only way
/// to know a pane was clicked.
private struct PaneClickWatcher: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> Watcher {
        let view = Watcher()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: Watcher, context: Context) { view.onClick = onClick }

    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var onClick: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, event.window === window, !self.isHiddenOrHasHiddenAncestor else { return }
                    let point = self.convert(event.locationInWindow, from: nil)
                    if self.bounds.contains(point) { self.onClick() }
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        // Never in the way of the page above it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Sidebar

/// A sidebar row: one tab, or a whole split as one row.
struct SidebarRow: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let selected: Bool
    var isLifted = false

    var body: some View {
        let tabs = browser.rowTabs(tab)
        if tabs.count > 1 {
            SplitTabRow(tabs: tabs, selected: selected || tabs.contains { browser.currentTab?.id == $0.id }, isLifted: isLifted)
        } else {
            TabRow(tab: tab, selected: selected, isLifted: isLifted)
        }
    }
}

/// A split in the sidebar: its tabs as rows of their own, one under the other, joined by a thread
/// down the left. Click a tab to bring its pane to the front. Drag a tab out to unlink it; drag the
/// thread to move them all.
struct SplitTabRow: View {
    @Environment(Browser.self) private var browser
    let tabs: [BrowserTab]
    let selected: Bool
    var isLifted = false
    @State private var hovering = false

    static let padding: CGFloat = 3
    static let lineHeight: CGFloat = 30
    static let lineSpacing: CGFloat = 2
    /// The thread's own room, and what to take hold of to drag the whole row.
    private static let threadWidth: CGFloat = 15

    private var group: SplitStore.Group? { tabs.first.flatMap { browser.library.splits.group(containing: $0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let group, group.hasLook, !tabs[0].isPrivate { header(group) }
            threaded
        }
        .font(.system(size: 13))
        .padding(Self.padding)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(group?.tint.map { AnyShapeStyle($0.opacity(selected ? 0.28 : hovering ? 0.22 : 0.17)) }
                      ?? AnyShapeStyle(.primary.opacity(selected ? 0.1 : (hovering ? 0.07 : 0.045))))
        }
        .contentShape(.rect)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .modifier(SplitStylePopover(tabs: isLifted ? [] : tabs, fromSidebar: true, edge: .trailing))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group?.name ?? String(localized: "Split View"))
    }

    /// The split's icon and name, once it has a look. A click opens its popover.
    private func header(_ group: SplitStore.Group) -> some View {
        let tint = group.tint.map { AnyShapeStyle($0.mix(with: .primary, by: 0.4)) } ?? AnyShapeStyle(.secondary)
        return Button { browser.styleSplit(containing: tabs[0], fromSidebar: true) } label: {
            HStack(spacing: 7) {
                Image(systemName: group.symbol ?? "rectangle.split.2x1").font(.system(size: 11, weight: .semibold)).frame(width: 16)
                Text(group.name ?? String(localized: "Split View")).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6).frame(height: 24)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Name, colour and pages")
    }

    private var threaded: some View {
        HStack(spacing: 0) {
            Thread(line: Self.lineHeight)
                .stroke(.primary.opacity(selected ? 0.5 : 0.28), style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: Self.threadWidth)
                .contentShape(.rect)
                .help("Linked in Split View. Drag to move them together, or drag a tab out to unlink it.")
            VStack(spacing: Self.lineSpacing) {
                ForEach(tabs) { tab in
                    SplitTabSegment(tab: tab, rowSelected: selected, inFront: browser.currentTab?.id == tab.id, isLifted: isLifted)
                }
            }
        }
    }

    /// Out of the first tab's side, down past the others, into the last one's, touching each on the way.
    private struct Thread: Shape {
        let line: CGFloat

        func path(in rect: CGRect) -> Path {
            let left = rect.minX + 6, right = rect.maxX - 1, bend: CGFloat = 6
            let top = rect.minY + line / 2, bottom = rect.maxY - line / 2
            var path = Path()
            // One bracket from each tab to the next: in between, the line curves in to the tab and out again.
            var y = top
            while y < bottom - 1 {
                let next = min(y + line + SplitTabRow.lineSpacing, bottom)
                path.move(to: CGPoint(x: right, y: y))
                path.addArc(tangent1End: CGPoint(x: left, y: y), tangent2End: CGPoint(x: left, y: next), radius: bend)
                path.addArc(tangent1End: CGPoint(x: left, y: next), tangent2End: CGPoint(x: right, y: next), radius: bend)
                path.addLine(to: CGPoint(x: right, y: next))
                y = next
            }
            return path
        }
    }
}

/// One tab's line in a split's sidebar row. The one whose pane is in front stands out a little.
private struct SplitTabSegment: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    let tab: BrowserTab
    let rowSelected: Bool
    let inFront: Bool
    /// Part of a row that's being dragged whole.
    var isLifted = false
    @State private var hovering = false
    @GestureState private var held = false

    var body: some View {
        let pulled = dragging.isPulled(tab.id)
        HStack(spacing: 8) {
            ZStack {
                TabIcon(tab: tab, size: 16)
                    .opacity(tab.isLoading && tab.estimatedProgress < 0.5 ? 0.35 : 1)
                if tab.isLoading && tab.estimatedProgress < 0.5 { ProgressView().controlSize(.mini) }
            }
            .frame(width: 16, height: 16)
            Text(tab.displayTitle)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let call = tab.call {
                CallBadge(call: call)
            } else if tab.media.showsControls, !isLifted {
                TabMediaControls(tab: tab, hovering: hovering)
            }
            if hovering, !isLifted {
                Button { withAnimation(Motion.snappy) { browser.closeFromRow(tab) } } label: {
                    TabCloseGlyph(tab: tab)
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 18, height: 18)
                        .background(.primary.opacity(0.12), in: .rect(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(tab.isPinned ? String(localized: "Offload Tab (⌘-click to close it)") : Shortcuts.shared.help(String(localized: "Close Tab"), .close))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: SplitTabRow.lineHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowSelected && inFront ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovering ? 0.09 : 0)))
                .shadow(color: .black.opacity(rowSelected && inFront ? 0.08 : 0), radius: 1.5, y: 1)
        }
        .opacity(pulled ? 0.3 : 1)
        .contentShape(.rect)
        .overlay { PickedMark(tab: tab, cornerRadius: 8) }
        .onTapGesture { browser.clickTab(tab) }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .contextMenu { TabMenu(tab: tab) }
        .help(tab.displayTitle.isEmpty ? (tab.url?.absoluteString ?? String(localized: "New Tab")) : tab.displayTitle)
        .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
            if !isLifted { dragging.threadFrames[tab.id] = $0 }
        }
        // On the tab itself, so it wins over the row's own drag: this one comes out of the thread.
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragging.coordinateSpace))
            .updating($held) { _, held, _ in held = true }
            .onChanged { dragging.changed(tab, $0, in: space, browser: browser, fromThread: true) }
            .onEnded { _ in dragging.ended(tab, in: space, browser: browser) }, isEnabled: !isLifted)
        .onChange(of: held) { _, now in
            if !now, dragging.isPulled(tab.id) { dragging.ended(tab, in: space, browser: browser) }
        }
    }

    private var space: Space { browser.space(containing: tab) ?? browser.currentSpace }
}

/// A tab's Split View items, in its sidebar menu.
struct SplitViewMenuItems: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab

    var body: some View {
        let tabs = browser.rowTabs(tab)
        if tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            // The same actions as the pane's panel, less Close, which the menu already has.
            ForEach(SplitAction.all(for: tab, index: index, count: tabs.count).filter { $0.id != "close" }) { item in
                Button(item.title, systemImage: item.symbol) {
                    if item.id == "style" { browser.styleSplit(containing: tab, fromSidebar: browser.showsSplitRows); return }
                    withAnimation(Motion.snappy) { item.run(browser, tab) }
                }
            }
        } else if browser.canSplit(with: tab) {
            Button(browser.isSplit ? String(localized: "Add to Split View") : String(localized: "Open in Split View"), systemImage: "rectangle.split.2x1") {
                withAnimation(Motion.snappy) { browser.openInSplit(tab) }
            }
        }
    }
}
