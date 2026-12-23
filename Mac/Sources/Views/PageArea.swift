import SwiftUI
import AppKit
import WebKit
import CoreImage
import BrowserCore
import BrowserEngine
import Extensibility

/// The page, as a card inset into the window, with its progress line, error page, find bar and toasts.
/// In Split View, two or three cards side by side (`SplitPages`).
struct PageArea: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let shown = browser.shownTabs
        Group {
            if shown.count > 1 {
                SplitPages(tabs: shown)
            } else {
                PageCardView(tab: browser.currentTab, isFront: true)
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = browser.toast {
                HStack(spacing: 12) {
                    Text(toast)
                    ForEach(browser.toastActions) { action in
                        Button(action.title) { browser.runToastAction(action) }
                            .buttonStyle(.plain)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(PanelFill(), in: .capsule)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast)
            }
        }
        .overlay(alignment: .bottomTrailing) { CallCapsule().padding(12) }
        // A tab held over the page: where it would open.
        .overlay {
            if let place = browser.splitDrop { SplitDropPreview(place: place, panes: shown.count + 1).transition(.opacity) }
        }
        .animation(Motion.snappy, value: browser.splitDrop)
        // The floating address bar shrinks to a small capsule before sliding away completely.
        .overlay(alignment: .top) {
            if browser.displayedUsesFloatingAddressBar {
                let hidden = browser.floatingBarHidden && browser.addressBarAutoHide
                let compact = browser.floatingBarCompact && browser.addressBarAutoHide && !hidden
                FloatingAddressBar()
                    .transition(.identity)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    // Lifts a little, shrinks towards the top edge and softens as it fades: it reads
                    // as tucking under the window's edge rather than sliding a long way off.
                    .scaleEffect(hidden ? 0.92 : 1, anchor: .top)
                    .offset(y: hidden ? -16 : 0)
                    .blur(radius: hidden ? 6 : 0)
                    .opacity(hidden ? 0 : 1)
                    .allowsHitTesting(!hidden)
                    .animation(Motion.dock, value: compact)
                    .animation(Browser.floatingBarMotion, value: hidden)
            }
        }
        // While auto-hide has tucked the bar away, pushing the pointer to the top edge brings it
        // back. Only a thin strip along the edge: the bar's own footprint is where sites put their
        // navigation, and pointing at those links mustn't summon the bar over them. The tracker
        // observes hover without hit-testing, so the page stays clickable underneath.
        .overlay(alignment: .top) {
            if browser.displayedUsesFloatingAddressBar, browser.addressBarAutoHide, browser.floatingBarHidden {
                FloatingBarRevealTracker { [weak browser] in browser?.revealFloatingBar() }
                    .frame(maxWidth: .infinity)
                    .frame(height: 6)
                    .transition(.identity)
            }
        }
        .overlay {
            if let glance = browser.glance {
                GlanceOverlay(glance: glance)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(Motion.snappy, value: browser.glance?.id)
        // Share the sidebar/chrome layout transaction; auto-hide keeps its own animations above.
        .animation(Motion.dock, value: browser.displayedLayout)
        .animation(Motion.snappy, value: browser.toast)
        .animation(Motion.snappy, value: browser.find != nil)
        .animation(Motion.snappy, value: browser.isReaderShowing)
    }
}

/// Where a tab dragged over the page would open: a pane-shaped pad. Over half of a single page; in a split, in the
/// room `SplitPages` makes.
private struct SplitDropPreview: View {
    let place: Int
    let panes: Int

    var body: some View {
        GeometryReader { geo in
            let width = max(0, (geo.size.width - PageCard.inset * CGFloat(panes - 1)) / CGFloat(panes))
            VStack(spacing: 8) {
                Image(systemName: panes > 2 ? "rectangle.split.3x1" : "rectangle.split.2x1")
                    .font(.system(size: 22, weight: .medium))
                Text(panes > 2 ? String(localized: "Add to Split View") : String(localized: "Open in Split View"))
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .frame(width: width, height: geo.size.height)
            .background(.regularMaterial, in: .rect(cornerRadius: PageCard.radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PageCard.radius, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 2)
            }
            .offset(x: CGFloat(place) * (width + PageCard.inset))
        }
        .allowsHitTesting(false)
    }
}

/// A hover-only region for revealing the hidden floating bar. Its tracking area still receives
/// mouse events when WebKit is above it, while `hitTest` lets every click pass through to the page.
private struct FloatingBarRevealTracker: NSViewRepresentable {
    let onReveal: () -> Void

    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.onReveal = onReveal
        return view
    }

    func updateNSView(_ view: Tracker, context: Context) { view.onReveal = onReveal }

    final class Tracker: NSView {
        var onReveal: () -> Void = {}

        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { onReveal() }
        override func mouseMoved(with event: NSEvent) { onReveal() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// One tab's page as a card: the page itself (or Welcome, the Library, an error), its progress line,
/// and, on the tab in front, Reader and the find bar.
struct PageCardView: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab?
    /// The tab the address bar, find and Reader act on. Always true outside Split View.
    let isFront: Bool
    /// One of several panes in Split View.
    var inSplit = false
    /// Split View uses the same radii for its front-pane outline.
    var onRadiiChange: ((PageCardRadii) -> Void)? = nil
    @State private var radii = PageCardRadii.flat(PageCard.radius)

    /// With the integrated address bar the page starts under it, so its top corners are square.
    private var integrated: Bool { browser.displayedUsesIntegratedAddressBar }
    private var pageRadii: PageCardRadii {
        guard integrated else { return radii }
        return PageCardRadii(topLeft: 0, topRight: 0, bottomLeft: radii.bottomLeft, bottomRight: radii.bottomRight)
    }

    var body: some View {
        VStack(spacing: 0) {
            if integrated {
                IntegratedAddressBar(tab: tab, isFront: isFront,
                                     corners: PageCardRadii(topLeft: radii.topLeft, topRight: radii.topRight, bottomLeft: 0, bottomRight: 0))
                    .transition(.identity)
            }
            page
        }
        // The shadow belongs to a plain shape behind the page. On the page itself it would be
        // redrawn offscreen every frame while the page resizes.
        .background {
            PageCardShape(radii: radii)
                .fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }

    @ViewBuilder private var page: some View {
        let radii = pageRadii
        let reading = isFront && browser.isReaderShowing
        let heldElsewhere = tab.map { browser.windowHolding($0) != nil } ?? false
        let failed = tab.map { $0.loadError != nil } ?? false
        // Every guard is part of the identity: when Reader closes, a tab returns to this window,
        // or a same-URL reload starts, the capture task must run again rather than stay retired.
        let captureID: String = "\(tab?.id.uuidString ?? "none"):\(tab?.url?.absoluteString ?? ""):\(tab?.loadGeneration ?? 0):\(tab?.isLoading ?? false):\(reading):\(heldElsewhere):\(failed)"
        ZStack {
            if tab.map({ Welcome.isWelcome($0.url) }) == true {
                WelcomePage()
            } else if tab.map({ LibraryPage.isLibrary($0.url) }) == true {
                LibraryView()
            } else if let tab, NotePage.isNote(tab.url) {
                NoteTabView(tab: tab).id(tab.id)
            } else if let tab, let other = browser.windowHolding(tab) {
                ShownElsewherePage(tab: tab, other: other)
            } else if let tab {
                let focuses = isFront && browser.commandBar == nil && browser.find == nil && browser.glance == nil
                // In a split each pane keeps its own width while the sidebar moves; it can't borrow the window's.
                let holds = !inSplit && browser.isSidebarMoving
                if reading, let reader = browser.reader {
                    PageHost(view: reader.page.view, focusesPage: focuses, holdsWidth: holds, radii: radii)
                } else {
                    PageHost(view: browser.controller(for: tab).page.view, focusesPage: focuses, holdsWidth: holds,
                             takesKeys: inSplit && isFront, radii: radii)
                }
                if let server = RadarStore.shared.server(for: tab.url), !server.isUp, !reading {
                    RadarStoppedPage(server: server)
                } else if let error = tab.loadError, !reading {
                    ErrorPage(error: error)
                }
            } else {
                EmptyPage()
            }
        }
        .background {
            PageCardGeometryReader(proledBottomCorners: browser.proledBottomCorners) { newRadii in
                guard self.radii != newRadii else { return }
                self.radii = newRadii
                onRadiiChange?(newRadii)
            }
        }
        // The strip the floating address bar sits in, clipped to the card's rounded top corners.
        .overlay(alignment: .top) {
            if isFront, !inSplit, !reading, tab?.url != nil, browser.displayedUsesFloatingAddressBar {
                FloatingBarBand()
            }
        }
        .clipShape(PageCardShape(radii: radii))
        .overlay(alignment: .top) {
            // Clipped to the card, so the line follows its rounded top corners.
            if let tab {
                ProgressLine(isLoading: tab.isLoading, progress: tab.estimatedProgress)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipShape(PageCardShape(radii: radii))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if let tab, !reading, !heldElsewhere { AgentPresenceView(tab: tab, radius: radii.topLeft).clipShape(PageCardShape(radii: radii)) }
        }
        .overlay(alignment: .top) { if isFront { AgentPageOverlay() } }
        .overlay {
            // Over everything else on the card, so the whole page can be dragged across.
            if isFront, browser.isSelectingCaptureArea, tab != nil {
                CaptureAreaOverlay()
                    .clipShape(PageCardShape(radii: radii))
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let url = tab?.url, !reading { StoreInstallBanner(pageURL: url, pageTitle: tab?.title ?? "").padding(.top, 10) }
        }
        .overlay(alignment: .topTrailing) {
            if reading {
                ReaderControls()
                    .padding(10)
                    .transition(.opacity)
            } else if isFront, browser.find != nil {
                FindBar()
                    .padding(10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .task(id: captureID) {
            guard let tab = self.tab,
                  !Welcome.isWelcome(tab.url),
                  !BuiltInPage.isOne(tab.url),
                  browser.windowHolding(tab) == nil,
                  tab.loadError == nil,
                  !reading
            else { return }
            // Capture only a page this card is actually showing. In particular, never call
            // controller(for:) here: a background tab must stay asleep until the user opens it.
            try? await Task.sleep(for: .milliseconds(300))
            // A hanging subresource must not leave a 10 Hz polling task alive indefinitely. After
            // ten seconds, capture what is painted; the normal load completion will retry afresh.
            let deadline = Date().addingTimeInterval(10)
            while !Task.isCancelled && browser.shownTabIDs.contains(tab.id) && Date() < deadline {
                guard let page = browser.library.existingController(for: tab)?.page else { return }
                if !page.state.isLoading { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled,
                  browser.shownTabIDs.contains(tab.id),
                  browser.windowHolding(tab) == nil,
                  tab.loadError == nil,
                  !reading,
                  let page = browser.library.existingController(for: tab)?.page,
                  page.view.window != nil
            else { return }
            // Let the final frame paint before saving the image hover will reuse later.
            let url = tab.url
            let generation = tab.loadGeneration
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, browser.shownTabIDs.contains(tab.id), page.view.window != nil,
                  browser.windowHolding(tab) == nil, tab.loadError == nil, !reading,
                  tab.url == url, tab.loadGeneration == generation
            else { return }
            if let image = await TabPreviewCard.capture(page: page),
               tab.url == url, tab.loadGeneration == generation, tab.loadError == nil {
                // A deadline capture of a still-loading page is only a short-lived fallback.
                TabPreviewCard.store(image, for: tab, keepUntilNavigation: !tab.isLoading)
            }
        }
    }
}

/// The page card's shape and its distance from the window edge.
enum PageCard {
    static let radius: CGFloat = 10
    static let inset: CGFloat = 6
}

/// Reader's text size and a way out, floating over the article.
private struct ReaderControls: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 12) {
            Button { browser.zoom(-1) } label: { Image(systemName: "textformat.size.smaller") }
                .help("Smaller Text (⌘-)")
            Button { browser.zoom(1) } label: { Image(systemName: "textformat.size.larger") }
                .help("Larger Text (⌘+)")
            Divider().frame(height: 14)
            Button { browser.closeReader() } label: { Image(systemName: "doc.plaintext.fill") }
                .help(Shortcuts.shared.help(String(localized: "Hide Reader"), .reader))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(PanelFill(), in: .capsule)
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// Holds the current page's view. Switching tabs swaps the view inside, so pages aren't rebuilt.
///
/// While the sidebar docks or hides (`holdsWidth`), the page keeps the widest size it will have and
/// the card clips it, so the web view lays out once instead of on every frame of the animation.
struct PageHost: NSViewRepresentable {
    let view: NSView
    let focusesPage: Bool
    var holdsWidth = false
    /// In Split View: becoming the pane in front gives this page the keys.
    var takesKeys = false
    var radii = PageCardRadii.flat(PageCard.radius)

    func makeNSView(context: Context) -> Container { Container(radii: radii) }

    func updateNSView(_ container: Container, context: Context) {
        container.show(view, focus: focusesPage)
        container.holdsWidth = holdsWidth
        container.setTakesKeys(takesKeys && focusesPage)
        container.setRadii(radii)
    }

    final class Container: NSView {
        var holdsWidth = false {
            didSet { if holdsWidth != oldValue { needsLayout = true } }
        }
        private var radii: PageCardRadii

        init(radii: PageCardRadii) {
            self.radii = radii
            super.init(frame: .zero)
            wantsLayer = true
            updateMask()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        private var takesKeys = false

        func setRadii(_ newRadii: PageCardRadii) {
            guard radii != newRadii else { return }
            radii = newRadii
            updateMask()
        }

        private func updateMask() {
            let all = [radii.topLeft, radii.topRight, radii.bottomLeft, radii.bottomRight]
            let radius = all.max() ?? 0
            if all.allSatisfy({ $0 == 0 || $0 == radius }) {
                // One radius, on all corners or some (square ones under the integrated address bar): the layer clips
                // that by itself. A mask would have the page drawn off screen on every frame.
                let top: (left: CACornerMask, right: CACornerMask) = isFlipped ? (.layerMinXMinYCorner, .layerMaxXMinYCorner) : (.layerMinXMaxYCorner, .layerMaxXMaxYCorner)
                let bottom: (left: CACornerMask, right: CACornerMask) = isFlipped ? (.layerMinXMaxYCorner, .layerMaxXMaxYCorner) : (.layerMinXMinYCorner, .layerMaxXMinYCorner)
                let corners = zip(all, [top.left, top.right, bottom.left, bottom.right]).filter { $0.0 > 0 }.map(\.1)
                layer?.mask = nil
                layer?.cornerRadius = radius
                layer?.maskedCorners = CACornerMask(corners)
                layer?.cornerCurve = .continuous
                layer?.masksToBounds = true
                return
            }
            layer?.cornerRadius = 0
            layer?.masksToBounds = false
            let mask = CAShapeLayer()
            mask.frame = bounds
            let source = PageCardShape(radii: radii).path(in: bounds).cgPath
            // PageCardShape uses SwiftUI's top-left coordinates; this NSView is bottom-left.
            // Flip only the mask path so the independent radii stay on the physical bottom corners.
            let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: isFlipped ? 1 : -1,
                                         tx: 0, ty: isFlipped ? 0 : bounds.height)
            let path = CGMutablePath()
            path.addPath(source, transform: flip)
            mask.path = path
            layer?.mask = mask
        }

        /// A pane coming to the front in Split View (picked in the sidebar, say) takes the keys from the one before.
        func setTakesKeys(_ takes: Bool) {
            defer { takesKeys = takes }
            guard takes, !takesKeys, let page = subviews.first, let window else { return }
            var responder = window.firstResponder as? NSView
            while let r = responder, r !== page { responder = r.superview }
            if responder == nil { focusPage(page) }
        }

        func show(_ page: NSView, focus: Bool) {
            if page.superview !== self {
                subviews.forEach { $0.removeFromSuperview() }
                page.removeFromSuperview()
                page.translatesAutoresizingMaskIntoConstraints = true
                page.autoresizingMask = []
                addSubview(page)
                catchUp = nil
                layoutPage()
                if focus { focusPage(page) }
            }
        }

        override func layout() {
            super.layout()
            layoutPage()
            updateMask()
        }

        /// Pinned to the leading edge, so the page moves with the card's edge and the far side is
        /// clipped rather than squeezed.
        private func layoutPage() {
            guard let page = subviews.first else { return }
            var width = bounds.width
            if holdsWidth, let window {
                width = max(width, window.contentLayoutRect.width - PageCard.inset * 2)
            }
            let frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
            guard page.frame != frame else { return }
            // Still drawing the last size: it gets the newest one as soon as that's done.
            guard catchUp == nil else { return }
            page.frame = frame
            guard let web = page as? WKWebView, frame.width > 0, web.window != nil else { return }
            // What shows past the page's edge until it catches up: its own background, not the window's.
            layer?.backgroundColor = web.underPageBackgroundColor.cgColor
            waitForPage(web)
        }

        /// Set while the page is laying out the size it was last given. While a divider or the window is
        /// dragged there are far more sizes than a heavy page can draw. Sent all of them, it works
        /// through old ones and falls further and further behind; this way it only ever gets the newest.
        private var catchUp: UUID?
        private static let world = WKContentWorld.world(name: "browsa.resize")

        private func waitForPage(_ web: WKWebView) {
            let turn = UUID()
            catchUp = turn
            let done: @MainActor () -> Void = { [weak self] in
                guard let self, catchUp == turn else { return }
                catchUp = nil
                layoutPage()
            }
            // Its next frame, so after it has laid out.
            web.callAsyncJavaScript("await new Promise(r => requestAnimationFrame(r))", in: nil, in: Self.world) { _ in
                MainActor.assumeIsolated { done() }
            }
            // A page that's stuck, or not drawing at all, still gets the size it should have.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { done() } }
        }

        // MARK: Hover while Browsa isn't in front

        /// WebKit only follows the pointer in the key window of the active app, so in Safari a link doesn't light up
        /// until you click into the window. Chrome and Arc show hover in any window, and so does Browsa: while this
        /// window isn't the key window of the active app, its own tracking area passes the pointer to the page.
        private var hoverArea: NSTrackingArea?
        /// The page last told the pointer was over it, to tell when it leaves.
        private weak var hoveredPage: WKWebView?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }

        /// WebKit is following the pointer itself.
        private var webKitTracks: Bool { NSApp.isActive && window?.isKeyWindow == true }

        override func mouseMoved(with event: NSEvent) { forwardHover(event) }
        override func mouseEntered(with event: NSEvent) { forwardHover(event) }
        override func mouseExited(with event: NSEvent) { leaveHover() }

        /// Set while handing an event to the page. A web view that doesn't take an event passes it back up the
        /// responder chain to this view, which mustn't hand it on again.
        private var isForwarding = false

        /// Only moves are passed on: WebKit works out entering and leaving links from those itself.
        private func forwardHover(_ event: NSEvent) {
            // Don't read event.trackingArea here: on macOS 27 it throws NSInternalInconsistencyException for
            // events whose tracking area is stale, such as a mouse move delivered while another window runs
            // modally, which is exactly what happens when Sparkle's update alert appears right after the
            // Check for Updates click; the uncaught exception took the whole app down (#184). This view has
            // a single tracking area. Moves reach it only from that area (or bubbled up from a page, which
            // isForwarding and webKitTracks cover), and AppKit documents trackingNumber only for entered and
            // exited events, so it's read only for those: a non-zero number means the event is ours.
            guard !isForwarding, event.type == .mouseMoved || event.trackingNumber != 0 else { return }
            guard !webKitTracks else { hoveredPage = nil; return }
            // Only the page that's actually under the pointer, not one covered by the find bar or a panel.
            let page = pageUnderPointer(event)
            if hoveredPage !== page { leaveHover() }
            guard let page, let moved = Self.moveEvent(like: event) else { return }
            hoveredPage = page
            isForwarding = true
            defer { isForwarding = false }
            page.mouseMoved(with: moved)
        }

        /// When the pointer leaves, the page hears it left, so a link stops highlighting as with WebKit's own exit.
        private func leaveHover() {
            guard !isForwarding, let page = hoveredPage else { return }
            hoveredPage = nil
            guard !webKitTracks, let window = page.window,
                  let exited = NSEvent.enterExitEvent(with: .mouseExited, location: window.mouseLocationOutsideOfEventStream,
                                                      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                      trackingNumber: 0, userData: nil) else { return }
            isForwarding = true
            defer { isForwarding = false }
            page.mouseExited(with: exited)
        }

        /// Entered and exited events become a plain move at the same spot.
        private static func moveEvent(like event: NSEvent) -> NSEvent? {
            if event.type == .mouseMoved { return event }
            return NSEvent.mouseEvent(with: .mouseMoved, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                      timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 0, pressure: 0)
        }

        private func pageUnderPointer(_ event: NSEvent) -> WKWebView? {
            guard let content = window?.contentView, let frame = content.superview ?? Optional(content) else { return nil }
            var view = frame.hitTest(frame.convert(event.locationInWindow, from: nil))
            while let v = view, v !== self {
                if let web = v as? WKWebView { return web }
                view = v.superview
            }
            return nil
        }

        /// Keys go to the page after a tab switch, so Space scrolls and arrows work straight away.
        private func focusPage(_ page: NSView) {
            Task { @MainActor [weak page] in
                guard let page, let window = page.window else { return }
                if !(window.firstResponder is NSTextView) { window.makeFirstResponder(page) }
            }
        }
    }
}

/// A thin progress line along the page or inside an address field. Real WebKit progress drives the
/// line while the page loads; completion gets one continuous sweep to 100%, a short hold, and
/// a soft fade so a fast page doesn't reduce the animation to an invisible flicker.
struct ProgressLine: View, @MainActor Animatable {
    let isLoading: Bool
    var progress: Double
    /// Page-local lines have a bounded 20 pt falloff. The window-level line places the page edge
    /// lower in a taller layer for its short reflection into the chrome above it.
    var beamHeight: CGFloat = 28
    /// Page and window-reflection core position; the full-height address-field shader ignores this.
    var coreY: CGFloat = 1
    /// The window-level reflection draws only upward light; the page-local line owns the core and
    /// downward tail because AppKit's native page covers lower SwiftUI overlays.
    var upwardOnly = false
    /// Address fields keep a translucent fill behind a soft front instead of using the page laser.
    var insideField = false
    /// An address field above the page passes the page's horizontal span (window coordinates, from
    /// `Browser.singlePageSpan`) so its front sits exactly over the page beam's, on the same timing.
    var pageSpan: ClosedRange<CGFloat>? = nil
    /// The window's width, which a mirrored window counts the field's place from.
    var pageWindowWidth: CGFloat = 0

    /// Page timing (ease-out sweeps) for the page beam and for any field that follows it.
    private var pageTiming: Bool { !insideField || pageSpan != nil }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var displayedProgress = 0.0
    @State private var shown = false
    @State private var startedAt = Date()
    @State private var finishTask: Task<Void, Never>?

    private static let completionDuration = 0.50
    private static let fieldCompletionDuration = 0.90
    private static let completedHoldDuration = 0.14
    private static let reducedHoldDuration = 0.12
    private static let fadeDuration = 0.28

    var animatableData: Double {
        get { displayedProgress }
        set { displayedProgress = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 60.0,
                                    paused: !shown || reduceMotion || activeState == .inactive)) { context in
                Rectangle()
                    .fill(.tint)
                    .colorEffect(ShaderLibrary.loadingBeam(
                        .float2(proxy.size),
                        .float(max(0.05, displayedProgress)),
                        .float(max(0, context.date.timeIntervalSince(startedAt))),
                        .float(reduceMotion ? 0 : 1),
                        .float(coreY),
                        .float(upwardOnly ? 1 : 0),
                        .float(insideField ? 1 : 0),
                        .float(frontOverride(fieldFrame: proxy.frame(in: .global)))))
            }
        }
        // The frame is only a drawing region; it never changes the page or toolbar layout.
        .frame(maxWidth: .infinity)
        .frame(height: beamHeight)
        .opacity(shown ? 1 : 0)
        .onAppear { reconcile() }
        .onChange(of: isLoading) { reconcile() }
        .onChange(of: progress) { reconcile() }
        .onDisappear { finishTask?.cancel(); finishTask = nil }
        .allowsHitTesting(false)
    }

    @MainActor private func reconcile() {
        guard isLoading else { finish() ; return }
        finishTask?.cancel()
        finishTask = nil
        let target = Self.normalized(progress)
        if !shown || target < displayedProgress - 0.001 {
            // A new navigation can begin without an intervening empty view. Reset to the real
            // fraction rather than animating backwards through the previous page's progress.
            startedAt = Date()
            displayedProgress = target
            withAnimation(.easeOut(duration: reduceMotion ? 0.1 : 0.18)) { shown = true }
        } else {
            shown = true
            animateProgress(to: target)
        }
    }

    @MainActor private func animateProgress(to target: Double) {
        let distance = abs(target - displayedProgress)
        guard distance > 0.001 else { return }
        // Reduce Motion keeps the real progress but removes travel; only opacity animates below.
        if reduceMotion {
            displayedProgress = target
            return
        }
        let duration = pageTiming ? min(0.8, max(0.35, distance * 0.9))
                                  : min(1.6, max(0.6, distance * 1.8))
        let animation = pageTiming ? Animation.easeOut(duration: duration)
                                   : Animation.linear(duration: duration)
        withAnimation(animation) { displayedProgress = target }
    }

    @MainActor private func finish() {
        guard shown else {
            displayedProgress = Self.normalized(progress)
            return
        }
        guard finishTask == nil else { return }
        finishTask = Task { @MainActor in
            // Keep the actual fraction as the starting point, then finish the sweep even when
            // WebKit jumped from a small fraction straight to loaded.
            let completion = reduceMotion ? 0.0
                : (pageTiming ? Self.completionDuration : Self.fieldCompletionDuration)
            if reduceMotion {
                displayedProgress = 1
            } else {
                let animation = pageTiming ? Animation.easeOut(duration: completion)
                                           : Animation.linear(duration: completion)
                withAnimation(animation) { displayedProgress = 1 }
            }
            // withAnimation starts immediately rather than awaiting its end. Sleep for the whole
            // sweep before holding and fading; otherwise the fade cuts off the visible ending.
            // Reduced mode holds the completed state briefly, then uses only an opacity fade.
            let hold = reduceMotion ? Self.reducedHoldDuration : Self.completedHoldDuration
            try? await Task.sleep(for: .seconds(completion + hold))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: reduceMotion ? 0.12 : Self.fadeDuration)) { shown = false }
        }
    }

    /// Where the page beam's front is, in this field's own pixels; the shader's sentinel when the
    /// field doesn't follow the page. Same geometry as the shader's page head (8 pt inset).
    private func frontOverride(fieldFrame: CGRect) -> Float {
        guard let span = pageSpan else { return -10_000 }
        let width = span.upperBound - span.lowerBound
        let inset = min(8, width * 0.25)
        let head = span.lowerBound + inset + max(0.05, displayedProgress) * max(width - 2 * inset, 0)
        return Float(head - (ReadingDirection.isRightToLeft ? pageWindowWidth - fieldFrame.maxX : fieldFrame.minX))
    }

    private static func normalized(_ value: Double) -> Double {
        min(1, max(0.05, value.isFinite ? value : 0.05))
    }
}

private struct ErrorPage: View {
    @Environment(Browser.self) private var browser
    let error: LoadError

    private var host: String? { error.url?.host() }
    private var isLocal: Bool { host.map { LocalNetwork.contains(host: $0) } ?? false }

    /// A server you run yourself, which hasn't been started. "Can't find this site" sends you looking for a typo.
    private var isOwnServer: Bool {
        error.kind == .notFound && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host ?? "")
    }

    var body: some View {
        PageMessage(symbol: isOwnServer ? "powerplug" : error.symbol, title: isOwnServer ? String(localized: "Nothing's running here") : error.title,
                    detail: detail, subject: error.url?.absoluteString, note: note, tint: tint, light: error.kind == .offline ? 0.35 : 1) {
            if error.canRetry {
                Button("Try Again") { browser.reload() }
                    .keyboardShortcut(.defaultAction)
            } else {
                if browser.hasPageBeforeError {
                    Button("Go Back") { browser.leaveErrorPage() }
                        .keyboardShortcut(.defaultAction)
                }
                if error.canVisitAnyway {
                    Button("Visit Anyway") { browser.visitAnyway() }
                }
            }
        }
    }

    private var tint: Color {
        switch error.kind {
        case .insecure: .red
        case .unencrypted: .orange
        default: .white
        }
    }

    private var note: String? {
        guard error.canVisitAnyway, error.kind == .insecure else { return nil }
        return isLocal
            ? "Browsa will remember this certificate for \(host ?? String(localized: "this site")). To allow every device on your network, turn on Settings > Privacy > Allow local network sites with certificate errors."
            : String(localized: "Browsa will remember this certificate for \(host ?? String(localized: "this site")). If the site shows a different one, you'll be asked again.")
    }

    /// Certificate failures say what's wrong in plain words; the rest use the system's message.
    private var detail: String {
        if isOwnServer {
            let place = [host, error.url?.port.map(String.init)].compactMap(\.self).joined(separator: ":")
            return String(localized: "There's no server at \(place) on this Mac. Start it, then try again.")
        }
        guard error.kind == .insecure, error.canVisitAnyway else { return error.detail }
        return isLocal
            ? String(localized: "Your Mac doesn't trust this site's certificate. That's normal for devices on your own network, like a router or Home Assistant.")
            : String(localized: "Your Mac doesn't trust this site's certificate. Someone could be pretending to be this site, so only continue if you know it.")
    }
}

/// Stands in for a page that's showing in another window (windows sharing tabs): a page can only be in one place.
private struct ShownElsewherePage: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let other: Browser

    var body: some View {
        PageMessage(symbol: "macwindow.on.rectangle", title: String(localized: "This tab is in another window"),
                    detail: String(localized: "A page can only be in one window at a time."),
                    subject: tab.title.isEmpty ? tab.url?.host() : tab.title,
                    tint: SpacePalette.color(for: browser.currentSpace)) {
            Button("Show Here") { browser.select(tab) }
            Button("Go to Window") { other.nsWindow?.makeKeyAndOrderFront(nil) }
        }
    }
}

// MARK: - Find

private struct FindBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var browser = browser
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find on page", text: Binding(
                get: { browser.find?.text ?? "" },
                // Closing tears the field down, which can write once more; without the guard that
                // write ran findNext, which reopened the bar it had just closed.
                set: { guard browser.find != nil else { return }
                       browser.find?.text = $0; browser.find?.found = nil; browser.find?.matches = nil
                       browser.findNext() }))
                .textFieldStyle(.plain)
                .frame(width: 180)
                .focused($focused)
                .onSubmit { browser.findNext() }
                .onKeyPress(.escape) { browser.closeFind(); return .handled }
            if browser.find?.found == false {
                Text("Not found").font(.caption).foregroundStyle(.secondary)
            } else if let m = browser.find?.matches, m.total > 0 {
                let total = m.capped ? "\(m.total)+" : "\(m.total)"
                Text(m.current > 0 ? String(localized: "\(m.current) of \(total)") : String(localized: "\(total) found"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize()
            }
            Button { browser.findNext(backwards: true) } label: { FindButtonLabel(symbol: "chevron.up") }
                .buttonStyle(.plain).help(Shortcuts.shared.help(String(localized: "Previous"), .findPrevious))
            Button { browser.findNext() } label: { FindButtonLabel(symbol: "chevron.down") }
                .buttonStyle(.plain).help(Shortcuts.shared.help(String(localized: "Next"), .findNext))
            Button { browser.closeFind() } label: { FindButtonLabel(symbol: "xmark") }
                .buttonStyle(.plain).help("Done (Esc)")
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(PanelFill(), in: .capsule)
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .onAppear { focused = true }
        .onChange(of: browser.findFocusRequest) { focused = true }
    }
}

/// A find bar button that answers clicks across its whole square, not just the glyph.
private struct FindButtonLabel: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .frame(width: 22, height: 22)
            .contentShape(.rect)
    }
}

/// On a Chrome Web Store or Firefox Add-ons page, which only offer to install into their own browser:
/// a glass bar naming the extension, whether it's been checked in Browsa, and Add to Browsa. After
/// adding, the same bar confirms it and offers to pin it to the address pill.
private struct StoreInstallBanner: View {
    let pageURL: URL
    let pageTitle: String
    @Environment(Browser.self) private var browser
    @State private var preview: Library.ExtensionPreview?
    @State private var working = false
    @State private var problem: String?
    /// Set once added, until the page changes.
    @State private var added: InstalledExtension?

    private var source: ExtensionSource? {
        guard let host = pageURL.host()?.lowercased(),
              host == "chromewebstore.google.com" || host == "chrome.google.com" || host == "addons.mozilla.org" else { return nil }
        return ExtensionSource(link: pageURL.absoluteString)
    }

    /// The extension's name from the store page's title, before anything is downloaded.
    private var name: String? {
        // "Name - Chrome Web Store", "Name – Get this Extension for 🦊 Firefox (en-US)". What follows the last dash is in
        // the store page's language, not Browsa's, so it's cut by its place and not by its words.
        let dash = pageURL.host()?.lowercased() == "addons.mozilla.org" ? " \u{2013} " : " - "
        var title = pageTitle
        if let r = title.range(of: dash, options: .backwards) { title = String(title[..<r.lowerBound]) }
        title = title.trimmingCharacters(in: .whitespaces)
        return title.isEmpty || title.lowercased().contains("chrome web store") ? nil : title
    }

    var body: some View {
        Group {
            if let added, added.source == source {
                addedBar(added)
            } else if let source, !browser.library.extensionCatalog.items.contains(where: { $0.source == source }) {
                offerBar(source)
            }
        }
        .sheet(item: $preview) { p in
            AddExtensionSheet(preview: p) { access in
                browser.library.install(p, siteAccess: access)
                preview = nil
                withAnimation(Motion.snappy) { added = p.item }
            } cancel: { preview = nil }
        }
        .onChange(of: pageURL) { added = nil; problem = nil }
    }

    private func offerBar(_ source: ExtensionSource) -> some View {
        bar {
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? String(localized: "Add this extension to Browsa"))
                    .font(.headline).lineLimit(1)
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    VerifiedLine(isVerified: VerifiedExtensions.contains(source))
                }
            }
            Spacer(minLength: 12)
            Button(action: fetch) {
                HStack(spacing: 6) {
                    if working { ProgressView().controlSize(.small) }
                    Text(working ? String(localized: "Getting…") : String(localized: "Add to Browsa"))
                }
            }
            .buttonStyle(.glassProminent)
            .disabled(working)
        }
    }

    private func addedBar(_ item: InstalledExtension) -> some View {
        let loaded = browser.library.extensions.first { $0.id == item.id }
        let pinned = loaded.map(browser.library.isPinned) ?? false
        return bar {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(item.name) is in Browsa").font(.headline).lineLimit(1)
                Text(loaded == nil ? String(localized: "Starting it up…")
                     : pinned ? String(localized: "Pinned to the address bar.")
                     : loaded?.hasAction == true ? String(localized: "Find it in the address bar's extensions menu.")
                     : String(localized: "It runs on the pages it works with."))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if let loaded, loaded.hasAction, !pinned {
                Button("Pin to Address Bar") { browser.library.setPinned(loaded, true) }
                    .buttonStyle(.glass)
            }
            Button("Done") { withAnimation(Motion.snappy) { added = nil } }
                .buttonStyle(.glassProminent)
        }
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) { content() }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
            .frame(maxWidth: 560)
            // Glass alone lets busy store headers show through the text; a material under it keeps it legible.
            .background(.regularMaterial, in: .capsule)
            .glassEffect(.regular, in: .capsule)
            .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
            .padding(.horizontal, 16)
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func fetch() {
        working = true
        problem = nil
        Task {
            do { preview = try await browser.library.previewExtension(link: pageURL.absoluteString) }
            catch { problem = String(localized: "Couldn't get it: \(error.localizedDescription)") }
            working = false
        }
    }
}

/// The checked-in-Browsa line under an extension's name.
private struct VerifiedLine: View {
    let isVerified: Bool

    var body: some View {
        Label {
            Text(isVerified ? String(localized: "Works in Browsa") : String(localized: "Not tested in Browsa yet")).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: isVerified ? "checkmark.seal.fill" : "questionmark.circle")
                .foregroundStyle(isVerified ? Color.green : Color.secondary)
        }
        .font(.caption)
    }
}


/// Makes room for the floating address bar at the top of the page, the way Safari does: the whole
/// page moves down by the bar's height, so nothing on it can sit under the bar, and the gap above is
/// filled with the colours of the page's own top edge, so it reads as part of the page. It's part
/// of the page, so it scrolls away with it. Bars the site pins to the window (`position: fixed`)
/// move down by the same amount, and back up as the gap scrolls away, so they keep their place
/// relative to everything else.
struct FloatingBarBand: View {
    @Environment(Browser.self) private var browser

    static let isEnabled = true
    /// Down to the bar's lower edge (10 above it, its 38), so nothing of the page starts under it.
    static let height: CGFloat = 48
    /// Kept for good: WebKit forgets a world, and everything its scripts remember, once nothing holds
    /// it. Made anew for each look, the gap was put in again every time, one copy over another.
    private static let world = WKContentWorld.world(name: "browsa.band")

    private var webView: WKWebView? {
        guard let tab = browser.currentTab else { return nil }
        return browser.controller(for: tab).page.view as? WKWebView
    }

    private var barShown: Bool { !(browser.floatingBarHidden && browser.addressBarAutoHide) }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onDisappear { remove(from: webView) }
            // The page's own pinned menu moves up as the address bar leaves, and down as it returns.
            .onChange(of: barShown) { _, shown in
                webView?.evaluateJavaScript("window.__browsaBand2?.bar(\(shown))", in: nil, in: Self.world, completionHandler: nil)
            }
            .onChange(of: browser.currentTab?.id) { old, _ in
                if let old, let tab = browser.library.allTabs.first(where: { $0.id == old }) {
                    remove(from: browser.controller(for: tab).page.view as? WKWebView)
                }
            }
            // Restarted when a load starts and when it finishes.
            .task(id: "\(browser.currentTab?.id.uuidString ?? "")-\(browser.currentTab?.isLoading == true)-\(browser.currentTab?.loadGeneration ?? 0)") {
                // Follows the page's top closely while it's still changing (loading, a loader giving
                // way to the page), so the gap changes along with it instead of catching up later.
                // Once nothing has changed for a while, only a look now and then.
                var lastChange = ContinuousClock.now
                var previous: [Double] = []
                while !Task.isCancelled {
                    let settling = ContinuousClock.now - lastChange < .seconds(8)
                    if await refresh(settling: settling, previous: &previous) { lastChange = .now }
                    try? await Task.sleep(for: .milliseconds(settling ? 30 : 500))
                }
            }
    }

    /// Brings the gap up to date with the page's top. True when it changed.
    private func refresh(settling: Bool, previous: inout [Double]) async -> Bool {
        // A window nobody can see has a paused page, which would never finish a change.
        guard let webView, let window = webView.window, window.occlusionState.contains(.visible),
              webView.bounds.width > 0 else { return false }
        func look() async -> [String: Any]? {
            try? await webView.callAsyncJavaScript(Self.probe, arguments: ["shown": barShown, "h": Double(Self.height)], in: nil, contentWorld: Self.world) as? [String: Any]
        }
        var found = await look()
        // A page it hasn't been on yet.
        if found?["missing"] as? Bool == true {
            _ = try? await webView.callAsyncJavaScript(Self.setup, in: nil, contentWorld: Self.world)
            found = await look()
        }
        guard let state = found,
              state["ready"] as? Bool == true, !Task.isCancelled else { return false }
        // Before the gap is in, the page's top is at the window's top; after, it's below the gap.
        let top: CGFloat = state["installed"] as? Bool == true ? Self.height : 0
        guard let whole = await topStrip(of: webView, at: top) else { return false }
        // Before comparing, not only before painting: a header that fades in after the page is then
        // a change of its own, and doesn't stay behind in the gap.
        let items = (try? await webView.callAsyncJavaScript(Self.items, in: nil, contentWorld: Self.world) as? [[NSNumber]]) ?? []
        let strip = Self.background(of: whole, startingAt: top, pageWidth: webView.bounds.width,
                                    without: items.map { $0.map(\.doubleValue) })
        guard let look = Look(strip) else { return false }
        let shown = (state["key"] as? [NSNumber])?.map(\.doubleValue) ?? []
        let change = Self.difference(look.key, shown), steady = Self.difference(look.key, previous) < 1.5
        previous = look.key
        // While settling, every visible change. After that, a big one at once, and a small one only
        // when it has stopped moving, so a page's own animations don't keep the gap changing.
        guard change >= (settling ? 2 : 24) || (change >= 4 && steady) else { return false }
        guard let picture = Self.picture(from: strip) else { return false }
        _ = try? await webView.callAsyncJavaScript(Self.script, arguments: [
            "h": Double(Self.height), "key": look.key, "pixels": picture, "width": strip.width, "height": strip.height,
            "fade": settling ? 80 : 250,
        ], in: nil, contentWorld: Self.world)
        // Scrolling into the top bounces, and the space that opens above the page is the web
        // view's own background: white, unless it's the page's edge colour too.
        webView.underPageBackgroundColor = look.average
        return true
    }

    /// How different two looks are, 0 to 255 on average. Everything, when there's nothing to compare.
    private static func difference(_ a: [Double], _ b: [Double]) -> Double {
        guard !a.isEmpty, a.count == b.count else { return 255 }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.count)
    }

    /// Not while it's pulled down past its top: everything is out of place then.
    /// Whether the page can take the gap now, and what the gap shows. Also keeps bars the page
    /// pinned since the last look in their place.
    private static let probe = """
    const band = window.__browsaBand2;
    if (!band) return { missing: true };
    band.wake(h); band.bar(shown); band.pins();
    return { ready: Math.abs(scrollY) < 1 && !!document.body,
             installed: !!(band && band.installed), key: band ? band.key() : [] };
    """

    /// How much of the page is mirrored: the gap, and the 40 points above it that only a bounce shows.
    private static let stripHeight = Int(height) + 40

    /// The very top of the page, one pixel a point, to compare and to mirror into the gap.
    private func topStrip(of webView: WKWebView, at top: CGFloat) async -> CGImage? {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: top, width: webView.bounds.width, height: CGFloat(Self.stripHeight))
        guard let full = try? await webView.takeSnapshot(configuration: configuration)
            .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = Int(webView.bounds.width)
        let context = CGContext(data: nil, width: width, height: Self.stripHeight, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.interpolationQuality = .high
        context?.draw(full, in: CGRect(x: 0, y: 0, width: width, height: Self.stripHeight))
        return context?.makeImage()
    }

    /// Where the page's text, logos, icons and small buttons are near its top: left, top, right and
    /// bottom, as parts of the page's width. Looked up a few times a second at most.
    private static let items = """
    const now = performance.now();
    if (window.__browsaItems && now - window.__browsaItems.at < 150) return window.__browsaItems.list;
    const list = [], wide = innerWidth;
    const add = (r) => {
      if (r.width < 1 || r.height < 1 || r.bottom < 0 || r.top > 200 || r.right < 0 || r.left > wide) return;
      list.push([r.left / wide, r.top / wide, r.right / wide, r.bottom / wide]);
    };
    const range = document.createRange();
    for (const e of document.body.querySelectorAll('*')) {
      const r = e.getBoundingClientRect();
      if (r.bottom < 0 || r.top > 200) continue;
      const small = r.width < wide * 0.3 && r.height < 90;
      const texts = [...e.childNodes].filter(n => n.nodeType === 3 && n.data.trim());
      const picture = small && /^(svg|img|canvas|input|button)$/i.test(e.tagName);
      if (!texts.length && !picture && !small) continue;
      if (e.checkVisibility && !e.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
      for (const t of texts) { range.selectNodeContents(t); for (const q of range.getClientRects()) add(q); }
      if (picture) { add(r); continue; }
      const look = small && getComputedStyle(e);
      if (look && (look.backgroundImage !== 'none' || !/^(transparent|rgba\\(.*, 0\\))$/.test(look.backgroundColor))) add(r);
    }
    window.__browsaItems = { at: now, list };
    return list;
    """

    /// A strip with those items taken out, each filled in from the page on either side of it. Left
    /// in, a logo or a menu icon blurs into a stain in the gap.
    private static func background(of strip: CGImage, startingAt top: CGFloat, pageWidth: CGFloat, without items: [[Double]]) -> CGImage {
        let width = strip.width, height = strip.height, scale = Double(width)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return strip }
        context.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return strip }
        let start = Double(top / pageWidth) * scale
        var covered = [Bool](repeating: false, count: width * height)
        // The outermost pixels too: a snapshot's last column is mixed with white, and the blur, which
        // carries the edge on outwards, made a pale corner of it.
        if width > 4 { for y in 0..<height { for x in [0, 1, width - 2, width - 1] { covered[y * width + x] = true } } }
        for item in items where item.count == 4 {
            // A little wider all round, for soft edges and shadows.
            let around = 4
            let x0 = max(0, Int(item[0] * scale) - around), x1 = min(width, Int((item[2] * scale).rounded(.up)) + around)
            let y0 = max(0, Int((item[1] * scale - start).rounded(.down)) - around)
            let y1 = min(height, Int((item[3] * scale - start).rounded(.up)) + around)
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 { for x in x0..<x1 { covered[y * width + x] = true } }
        }
        for y in 0..<height {
            var x = 0
            while x < width {
                guard covered[y * width + x] else { x += 1; continue }
                var end = x
                while end < width, covered[y * width + end] { end += 1 }
                // Nothing to fill from when the whole row is covered: it stays as it is.
                if x == 0 && end == width { break }
                for c in 0..<3 {
                    let right = end < width ? Double(pixels[(y * width + end) * 4 + c]) : nil
                    let left = x > 0 ? Double(pixels[(y * width + x - 1) * 4 + c]) : right!
                    for i in x..<end {
                        let t = Double(i - x + 1) / Double(end - x + 1)
                        pixels[(y * width + i) * 4 + c] = UInt8(left + ((right ?? left) - left) * t)
                    }
                }
                x = end
            }
        }
        return context.makeImage() ?? strip
    }

    /// The colours of a strip: a small grid to compare with, and the average where the gap's top is.
    private struct Look {
        let key: [Double]
        let average: NSColor

        init?(_ strip: CGImage) {
            let columns = 12, rows = 4
            var pixels = [UInt8](repeating: 255, count: columns * rows * 4)
            guard let context = CGContext(data: &pixels, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(strip, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var key: [Double] = []
            for i in 0..<(columns * rows) { for c in 0..<3 { key.append(Double(data[i * 4 + c])) } }
            // The row that ends up at the top of the gap, a little over halfway down the strip.
            let top = (0..<columns).map { x in (0..<3).map { key[(columns * 2 + x) * 3 + $0] } }
            self.key = key
            func mean(_ c: Int) -> Double { top.reduce(0) { $0 + $1[c] } / Double(columns) / 255 }
            average = NSColor(srgbRed: mean(0), green: mean(1), blue: mean(2), alpha: 1)
        }
    }

    private static let imaging = CIContext()

    /// The strip turned upside down, so its first row lies against the page's own first row and the
    /// two run on into each other. Not blurred at all there, and more and more towards the top, where
    /// a mirror image would be recognised. Blurred in the app, not with a CSS filter: WebKit
    /// sometimes repaints a big filtered layer white.
    private static func picture(from cg: CGImage) -> String? {
        let w = cg.width, h = cg.height
        // The mirror image over the page itself, so the blur near the join takes in both sides.
        guard let context = CGContext(data: nil, width: w, height: h * 2, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gray = CGContext(data: nil, width: w, height: h * 2, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let amounts = gray.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.translateBy(x: 0, y: CGFloat(h * 2))
        context.scaleBy(x: 1, y: -1)
        context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // How much blur each row gets, from the top: full at the top of the gap, none at the join.
        for y in 0..<(h * 2) {
            let up = min(1, max(0, Double(h - y) / Double(height)))
            memset(amounts + y * w, Int32(pow(up, 2.6) * 255), w)
        }
        guard let both = context.makeImage(), let mask = gray.makeImage() else { return nil }
        let source = CIImage(cgImage: both)
        let blurred = CIFilter(name: "CIMaskedVariableBlur", parameters: [
            kCIInputImageKey: source.clampedToExtent(), "inputMask": CIImage(cgImage: mask).clampedToExtent(), kCIInputRadiusKey: 32,
        ])?.outputImage ?? source
        let gap = CGRect(x: 0, y: h, width: w, height: h)
        // As plain pixels, which the page can draw at once: a picture file has to be loaded and
        // decoded first, and shows as nothing until it is.
        var pixels = Data(count: cg.width * cg.height * 4)
        pixels.withUnsafeMutableBytes {
            imaging.render(blurred, toBitmap: $0.baseAddress!, rowBytes: cg.width * 4, bounds: gap,
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        return pixels.base64EncodedString()
    }

    private func remove(from webView: WKWebView?) {
        webView?.underPageBackgroundColor = nil
        webView?.evaluateJavaScript("window.__browsaBand2?.off()", in: nil, in: Self.world, completionHandler: nil)
    }

    /// Puts the page's side of it in place. Does nothing to the page until it's asked to.
    private static let setup = """
    // What earlier versions left behind.
    window.__browsaBand?.off?.();
    window.__browsaBand2 || (window.__browsaBand2 = (() => {
      const state = { h: 54, key: [], pinned: new Map(), bar: true, room: 1, on: true, shown: false };
      const style = document.createElement('style');
      style.id = 'browsa-band';
      // What fills the gap. One canvas, always fully painted: a new picture is blended into the one
      // it shows, so there's never a moment with nothing there and the page's white behind it.
      const canvas = document.createElement('canvas');
      canvas.id = 'browsa-band-fill';
      canvas.setAttribute('aria-hidden', 'true');
      const from = document.createElement('canvas'), to = document.createElement('canvas');
      let blending = 0;
      // Written once per gap height. What changes goes in variables on <html>: rewriting a sheet
      // makes the page style itself all over again.
      function css() {
        const h = state.h;
        return `
          html { position: relative !important;
                 margin-top: calc(var(--browsa-band-shown, 0) * ${h}px) !important;
                 transition: margin-top var(--browsa-band-slide, 0s) cubic-bezier(0.2, 0.8, 0.2, 1) !important; }
          #browsa-band-fill {
            /* The gap, and 40px above it. Ends exactly where the page starts: the mirror image runs
               on into the page by itself, so nothing lies over the page. */
            all: initial; display: block !important; position: absolute !important; left: 0 !important;
            top: -${h + 40}px !important; width: 100% !important; height: ${h + 40}px !important;
            pointer-events: none; z-index: 2147483646;
            opacity: var(--browsa-band-shown, 0); transition: opacity var(--browsa-band-slide, 0s) ease;
          }`;
      }
      const root = document.documentElement.style;
      function paint(pixels, width, height, fade) {
        cancelAnimationFrame(blending);
        const text = atob(pixels), bytes = new Uint8ClampedArray(text.length);
        for (let i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i);
        const resized = canvas.width !== width || canvas.height !== height;
        for (const c of [from, to]) { c.width = width; c.height = height; }
        to.getContext('2d').putImageData(new ImageData(bytes, width, height), 0, 0);
        if (!resized) from.getContext('2d').drawImage(canvas, 0, 0);
        else { canvas.width = width; canvas.height = height; fade = 0; }
        const context = canvas.getContext('2d');
        const start = performance.now();
        const step = () => {
          const t = fade ? Math.min(1, (performance.now() - start) / fade) : 1;
          if (t < 1) context.drawImage(from, 0, 0);
          context.globalAlpha = t;
          context.drawImage(to, 0, 0);
          context.globalAlpha = 1;
          if (t < 1) blending = requestAnimationFrame(step);
        };
        step();
      }
      // Bars the page keeps at the window's top (its menu, usually), which the margin doesn't move.
      // They stay below the address bar while it's there, and go up when it leaves. Moved with a margin (or
      // `top`, for sticky ones), not a transform: menus inside them that fill the window would then
      // fill only the bar.
      function findPinned() {
        const edge = state.h;
        const ys = [2, 20, 40, edge + 2, edge + 20, edge + 40];
        for (let x = 4; x < innerWidth; x += 64) for (const y of ys) {
          for (let e of document.elementsFromPoint(x, y)) {
            for (; e && e !== document.body && e !== document.documentElement; e = e.parentElement) {
              if (state.pinned.has(e)) break;
              const cs = getComputedStyle(e);
              if (cs.position !== 'fixed' && cs.position !== 'sticky') continue;
              const r = e.getBoundingClientRect(), sticky = cs.position === 'sticky';
              if (r.height > innerHeight * 0.4 || r.height < 1) break;
              if (sticky ? !(parseFloat(cs.top) < edge && r.width > innerWidth * 0.5) : r.top >= edge) break;
              // Already carried along by one it's inside of.
              let carried = false;
              for (let up = e.parentElement; up && !carried; up = up.parentElement) {
                if (!state.pinned.has(up)) continue;
                const us = getComputedStyle(up);
                carried = sticky || us.transform !== 'none' || us.filter !== 'none' || (us.backdropFilter || 'none') !== 'none';
              }
              if (!carried) state.pinned.set(e, { sticky, base: parseFloat(sticky ? cs.top : cs.marginTop) || 0, shadow: cs.boxShadow, colour: null });
              break;
            }
          }
        }
      }
      // The colour of a bar that isn't see-through, itself or what fills it.
      function solid(e) {
        const wide = e.getBoundingClientRect().width * 0.9;
        for (const part of [e, ...e.children]) {
          if (part !== e && part.getBoundingClientRect().width < wide) continue;
          const c = getComputedStyle(part).backgroundColor, parts = c.match(/[0-9.]+/g) || [];
          if (c.startsWith('rgb') && (parts.length === 3 || parseFloat(parts[3]) > 0.9)) return c;
        }
        return null;
      }
      function place() {
        // On a page opened partway down, the gap isn't in yet, but its bars still need the room.
        const h = state.on && (state.shown || scrollY > 1) ? state.h : 0;
        for (const [e, was] of state.pinned) {
          if (!e.isConnected) { state.pinned.delete(e); continue; }
          const property = was.sticky ? 'top' : 'margin-top';
          if (!h) { e.style.removeProperty(property); if (was.colour) e.style.removeProperty('box-shadow'); state.pinned.delete(e); continue; }
          // At the very top the page starts below the gap, whether the address bar is there or not.
          const room = state.shown ? Math.max(h * state.room, Math.min(h, h - scrollY)) : h * state.room;
          let shift = room;
          if (!was.sticky) {
            // One that slides away upwards as you scroll takes the extra room with it, or its lower
            // end would stay in view.
            const r = e.getBoundingClientRect(), now = (parseFloat(getComputedStyle(e).marginTop) || 0) - was.base;
            let top = r.top - now, bottom = r.bottom - now;
            // Or only what's in it slides away, and the bar itself stays, empty.
            if (top >= 0) {
              let first = Infinity, last = -Infinity;
              for (const part of e.querySelectorAll('svg, img, a, button, input')) {
                const q = part.getBoundingClientRect();
                if (q.width < 1 || q.height < 1) continue;
                first = Math.min(first, q.top - now); last = Math.max(last, q.bottom - now);
                if (q.top - now >= 0) { first = 0; break; }
              }
              if (first < 0) { top = first; bottom = last; }
            }
            if (top < 0 && bottom > top) shift = room * Math.max(0, Math.min(1, bottom / (bottom - top)));
          }
          const value = `${Math.round((was.base + shift) * 10) / 10}px`;
          if (e.style.getPropertyValue(property) !== value) {
            e.style.setProperty(property, value, 'important');
            // Still on the move: keep following until it has settled, however long the page takes.
            until = performance.now() + 500;
            if (!frame) frame = requestAnimationFrame(follow);
          }
          // A bar with a colour of its own carries it on up behind the address bar.
          const colour = solid(e);
          if (colour !== was.colour) {
            was.colour = colour;
            if (colour) e.style.setProperty('box-shadow', `0 -${h}px 0 0 ${colour}${was.shadow === 'none' ? '' : `, ${was.shadow}`}`, 'important');
            else e.style.removeProperty('box-shadow');
          }
        }
      }
      const wait = (ms) => new Promise(r => setTimeout(r, ms));
      // Two frames, or a moment if the page is paused.
      const frames = () => Promise.race([new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))), wait(100)]);
      let frame = 0, pinned = 0, until = 0;
      // Along with the scroll and for a moment after it, while a bar may still be sliding in or out.
      const follow = () => { if (performance.now() - pinned > 150) { pinned = performance.now(); findPinned(); } place(); frame = performance.now() < until ? requestAnimationFrame(follow) : 0; };
      addEventListener('scroll', () => { until = performance.now() + 500; if (!frame) frame = requestAnimationFrame(follow); }, { passive: true });
      addEventListener('resize', () => { findPinned(); place(); });
      return {
        // Nothing to compare with when a page has thrown the canvas out: it goes back in then.
        key: () => canvas.isConnected ? state.key : [],
        wake(h) { state.on = true; if (!state.shown) state.h = h; },
        // In step with the address bar's own move (`Browser.floatingBarMotion`).
        bar(shown) {
          if (state.bar === shown) return;
          state.bar = shown;
          const from = state.room, to = shown ? 1 : 0, start = performance.now();
          const step = () => {
            if (state.bar !== shown) return;
            const t = Math.min(1, (performance.now() - start) / 340);
            state.room = from + (to - from) * t * t * (3 - 2 * t);
            place();
            if (t < 1) requestAnimationFrame(step);
          };
          step();
        },
        pins() {
          if (!state.on || performance.now() - pinned < 400) return;
          pinned = performance.now();
          findPinned(); place();
        },
        async set(h, key, pixels, width, height, fade) {
          state.on = true; state.key = key;
          paint(pixels, width, height, fade);
          if (!style.isConnected || state.h !== h) {
            state.h = h;
            style.textContent = css();
            if (!style.isConnected) (document.head || document.documentElement).appendChild(style);
          }
          if (!canvas.isConnected) document.documentElement.appendChild(canvas);
          if (state.shown) return;
          // On a page that's only just loading, straight in: there's nothing on it yet to see move.
          // Later (the setting turned on), the page slides down to make room.
          const slide = performance.now() > 3000 ? 350 : 0;
          root.setProperty('--browsa-band-slide', `${slide}ms`);
          root.setProperty('--browsa-band-shown', '0');
          if (slide) await frames();
          findPinned();
          for (const e of state.pinned.keys()) e.style.setProperty('transition', slide ? `margin-top ${slide}ms cubic-bezier(0.2, 0.8, 0.2, 1)` : 'none');
          state.shown = true;
          // Looked up before the page moved down.
          delete window.__browsaItems;
          window.__browsaBand2.installed = true;
          root.setProperty('--browsa-band-shown', '1');
          place();
          await wait(slide + 20);
          for (const e of state.pinned.keys()) e.style.removeProperty('transition');
        },
        off() {
          state.on = false; state.shown = false; state.key = [];
          window.__browsaBand2.installed = false; style.remove(); canvas.remove();
          for (const v of ['shown', 'slide']) root.removeProperty(`--browsa-band-${v}`);
          place();
        }
      };
    })());
    return true;
    """

    private static let script = """
    await window.__browsaBand2.set(h, key, pixels, width, height, fade);
    return true;
    """
}
