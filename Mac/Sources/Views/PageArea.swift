import SwiftUI
import AppKit
import WebKit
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
                    .ownCursorOverPage()
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast)
            }
        }
        .overlay(alignment: .bottomTrailing) { CallCapsule().ownCursorOverPage().padding(12) }
        // A tab held over the page: where it would open.
        .overlay {
            if let place = browser.splitDrop { SplitDropPreview(place: place, panes: shown.count + 1).transition(.opacity) }
        }
        .animation(Motion.snappy, value: browser.splitDrop)
        // One page: its address sits behind the same small handle a split's panes have. In a split each pane has its own.
        .overlay(alignment: .top) {
            if browser.displayedUsesFloatingAddressBar, shown.count < 2 { FloatingAddressBar() }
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
        let isWeb = tab.map { !Welcome.isWelcome($0.url) && !BuiltInPage.isOne($0.url) } == true && !heldElsewhere
        // Every guard is part of the identity: when Reader closes, a tab returns to this window,
        // or a same-URL reload starts, the capture task must run again rather than stay retired.
        let captureID: String = "\(tab?.id.uuidString ?? "none"):\(tab?.url?.absoluteString ?? ""):\(tab?.loadGeneration ?? 0):\(tab?.isLoading ?? false):\(reading):\(heldElsewhere):\(failed)"
        ZStack {
            if tab.map({ Welcome.isWelcome($0.url) }) == true {
                WelcomePage()
            } else if tab.map({ LibraryPage.isLibrary($0.url) }) == true {
                LibraryView()
            } else if tab.map({ WhatsNew.isWhatsNew($0.url) }) == true {
                WhatsNewPage()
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
                    RadarStoppedPage(server: server).ownCursorOverPage().clipShape(PageCardShape(radii: radii))
                } else if let error = tab.loadError, !reading {
                    ErrorPage(error: error).ownCursorOverPage().clipShape(PageCardShape(radii: radii))
                }
            } else {
                EmptyPage()
            }
        }
        // A web page's layer rounds itself (`PageHost`). Uneven corners here would be a mask over it, and the
        // page drawn off screen on every frame, so it only gets a plain rectangle.
        .clipShape(PageCardShape(radii: isWeb ? .flat(0) : radii))
        .overlay(alignment: .top) {
            // Clipped to the card, so the line follows its rounded top corners.
            if let tab {
                ProgressLine(isLoading: tab.isLoading, progress: tab.estimatedProgress)
                    // Each tab's own: going from a loading tab to a loaded one isn't a page finishing.
                    .id(tab.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .clipShape(PageCardShape(radii: radii))
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if let tab, !reading, !heldElsewhere { AgentPresenceView(tab: tab).clipShape(PageCardShape(radii: radii)) }
        }
        .overlay(alignment: .top) { if isFront { AgentPageOverlay().ownCursorOverPage() } }
        .overlay {
            // Over everything else on the card, so the whole page can be dragged across.
            if isFront, browser.isSelectingCaptureArea, tab != nil {
                CaptureAreaOverlay()
                    .clipShape(PageCardShape(radii: radii))
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if let url = tab?.url, !reading { StoreInstallBanner(pageURL: url, pageTitle: tab?.title ?? "").ownCursorOverPage().padding(.top, 10) }
        }
        .overlay(alignment: .topTrailing) {
            if isFront, browser.find != nil {
                FindBar()
                    .ownCursorOverPage()
                    .padding(10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            } else if reading {
                ReaderControls()
                    .ownCursorOverPage()
                    .padding(10)
                    .transition(.opacity)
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

    /// None in a little window, which belongs to no Space.
    @Environment(Browser.self) private var browser: Browser?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var displayedProgress = 0.0
    @State private var shown = false
    @State private var startedAt = Date()
    @State private var finishTask: Task<Void, Never>?

    /// A Space with a theme colours its line; any other keeps the Mac's accent.
    private var colour: AnyShapeStyle {
        guard let space = browser?.currentSpace, !space.isPrivate, SpaceColors.isThemed(space) else { return AnyShapeStyle(.tint) }
        return AnyShapeStyle(SpacePalette.color(for: space))
    }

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
                    .fill(colour)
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
                    detail: detail, subject: error.url?.absoluteString, note: note, tint: tint) {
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

    /// A warning has a colour of its own, and with no internet there's none. The rest are in the Space's.
    private var tint: Color? {
        switch error.kind {
        case .insecure: .red
        case .unencrypted: .orange
        case .offline: Color(white: 0.55)
        default: nil
        }
    }

    private var note: String? {
        guard error.canVisitAnyway, error.kind == .insecure else { return nil }
        return isLocal
            ? String(localized: "Browsa will remember this certificate for \(host ?? String(localized: "this site")). To allow every device on your network, turn on Settings › Privacy › Allow local certificate errors.")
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
                    subject: tab.title.isEmpty ? tab.url?.host() : tab.title) {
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
    @Environment(\.colorScheme) private var scheme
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
                .preferredColorScheme(scheme)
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
