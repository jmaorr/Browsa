import SwiftUI
import WebKit
import UniformTypeIdentifiers
import BrowserCore
import Suggest

/// Safari-style tab overview, for when there's no room for the sidebar (the outer display).
/// Unfolded, the sidebar is the tab list and the same vertical-bar slot toggles it instead.
///
/// - It lives in the page's area. The Duo's vertical bar stays put and keeps working around it.
/// - Opening it shrinks the current page into its card; picking a card grows that page back, like
///   Safari. The flying picture is a UIKit view on top of the window (`ZoomFlight`), in window
///   coordinates, so safe areas and the bars can't nudge it, and the page underneath only changes
///   once it has landed.
/// - Top to bottom: the Space's name, favourites, pinned tabs and folders, a divider, then Today's
///   tabs as cards: two columns folded, as many as fit unfolded. Only Today tabs get cards.
/// - It opens already scrolled to where it should be (`GalleryRules`): the current tab's card
///   centred, so the shrinking page lands on a card that is already in place; or the top, with the
///   tile or row lit, when the current tab is a favourite's or pinned. Switching Space inside it
///   does the same for that Space.
/// - The bar at the bottom: Done, the Space switcher, new tab. Beside the Duo's vertical bar, whose
///   tabs button becomes a tick and which has its own plus, it's just the Space switcher.
/// - Swipe a card left or tap its ✕ to close it. Long-press for the tab menu, or drag it to
///   reorder. A scroll always wins: a swipe has to start clearly sideways, and taps are ignored
///   until the grid has come to rest.
struct TabGridOverlay: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge

    /// Overlay is in the hierarchy.
    @State private var shown = false
    /// The cards are showing (they fade in as the page shrinks, out as a page grows back).
    @State private var cardsVisible = false
    /// The tab whose picture is flying. Its card hides its own until it lands.
    @State private var heroID: UUID?
    /// The tab a page is growing back into. The gallery has been closed as far as the tabs button
    /// is concerned, and this is what's left of it.
    @State private var closingInto: BrowserTab?
    /// The page's area in window coordinates, which the flying picture fills at full size.
    @State private var pageRect: CGRect = .zero
    /// The overlay's own size, for the cards' shape until the page has been measured.
    @State private var overlaySize = CGSize(width: 390, height: 844)
    @State private var flight = ZoomFlight()
    @State private var cardFrames = CardFrames()
    @State private var isScrolling = false
    /// A tap this soon after a scroll stops was meant for the scroll.
    @State private var scrollStoppedAt: Date = .distantPast
    /// Where the grid is scrolled. Set before the grid is shown, so it's laid out there from the start.
    @State private var position = ScrollPosition(idType: UUID.self)

    private var isAtRest: Bool { !isScrolling && Date().timeIntervalSince(scrollStoppedAt) > 0.2 }

    var body: some View {
        ZStack {
            if shown {
                // Opaque from the start: the flying picture covers the page when the gallery
                // opens, and the page only changes under it once it has landed, so nothing of
                // the live page ever shows through mid-zoom.
                grid
                    .background(Color(.systemGroupedBackground), ignoresSafeAreaEdges: .vertical)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { overlaySize = $0 }
        // Unfolding with the grid up: the sidebar takes over, so just get out of the way.
        .onDisappear {
            flight.land()
            if shown { finish() }
            // Whatever state it left in (a fade cut short by a fold or a sheet never calls back), the
            // gallery is gone, so the phone's own bar must come back.
            browser.tabGridIsOnScreen = false
        }
        // Any plus button: the new-tab sheet is the next thing to animate, so leave without the zoom.
        .onChange(of: browser.isNewTabSheetPresented) { _, presented in if presented && shown { flight.land(); finish() } }
        .onChange(of: browser.isTabSwitcherPresented) { _, wanted in
            if wanted { open() } else if shown, closingInto == nil { close(into: browser.currentTab) }
        }
    }

    // MARK: Open and close

    /// The live web view of the tab on screen, if it's in a window.
    private var liveWebView: WKWebView? {
        guard let tab = browser.currentTab else { return nil }
        let wv = browser.session(for: tab).webView
        return wv.window == nil ? nil : wv
    }

    private func open() {
        // Asked for again while a page was still growing back: let that land at once, then open.
        if let tab = closingInto {
            flight.land()
            instantly {
                browser.select(tab)
                finish(resettingButton: false)
            }
        }
        guard !shown else { return }
        let target = GalleryRules.target(for: browser.currentSpace)
        guard case .card(let cardID) = target, let tab = browser.currentTab, tab.id == cardID,
              let wv = liveWebView, let window = wv.window, let picture = ZoomFlight.snapshot(of: wv) else {
            // No card to shrink into (no tab yet, or a pinned or favourite tab, lit at the top):
            // just fade the gallery in.
            if let tab = browser.currentTab { browser.captureThumbnail(of: tab) }
            instantly {
                scroll(to: target)
                shown = true
                browser.tabGridIsOnScreen = true
            }
            withAnimation(Motion.snappy) { cardsVisible = true; browser.tabGridCoversPage = true }
            return
        }
        browser.captureThumbnail(of: tab)
        let page = wv.convert(wv.bounds, to: nil)
        // The picture covers the page straight away, so the gallery can come up behind it.
        flight.start(picture, in: window, at: page, cornerRadius: 0)
        instantly {
            // Before the grid exists, so its first layout is already scrolled to the card.
            scroll(to: target)
            browser.tabGridHidesAddressBar = true
            pageRect = page
            heroID = tab.id
            shown = true
            browser.tabGridIsOnScreen = true
            cardsVisible = false
        }
        Task { @MainActor in
            // The grid lays out under the picture, unseen. Once the card has a frame the gallery scrolls
            // it into place itself, and flies when it has settled there (`GalleryLanding`), checked
            // once per display frame.
            let start = ContinuousClock.now
            var previous: CGRect?
            var rescrolled = false
            var placed = false
            var card: CGRect?
            while card == nil {
                await DisplayFrame.next()
                guard heroID == tab.id, shown else { return }
                let frame = cardFrames.byTab[tab.id]
                let elapsed = (ContinuousClock.now - start) / .seconds(1)
                switch GalleryLanding.next(frame: frame, previous: previous, scroll: cardFrames.scroll,
                                           elapsed: elapsed, rescrolled: rescrolled, placed: placed) {
                case .fly(let r): card = r
                case .wait: break
                case .rescroll:
                    rescrolled = true
                    instantly { position.scrollTo(id: tab.id, anchor: .center) }
                case .scroll(let offset):
                    placed = true
                    // `scrollTo(y:)` counts from the grid's resting top, the content offset from above
                    // the top inset.
                    let inset = cardFrames.scrollNumbers?.insetTop ?? 0
                    instantly { position.scrollTo(y: offset + inset) }
                case .giveUp:
                    // Last resort: no zoom, the gallery fades in.
                    flight.land()
                    instantly { heroID = nil }
                    withAnimation(Motion.snappy) { cardsVisible = true; browser.tabGridCoversPage = true }
                    return
                }
                previous = frame
            }
            guard let card else { return }
            flight.fly(to: card, cornerRadius: TabGridCard.cornerRadius) {
                withAnimation(Motion.zoom) { cardsVisible = true; browser.tabGridCoversPage = true }
            } landed: {
                instantly { heroID = nil }
                flight.land()
            }
        }
    }

    /// Grows `tab`'s card back to fill the page and leaves the grid. The page switches to `tab`
    /// only once the picture covers it, and the picture stays until the page has drawn.
    private func close(into tab: BrowserTab?) {
        // The tabs button turns back from the tick as you pick, not when the page lands, so it's
        // ready to open the gallery again straight away.
        if let tab { closingInto = tab }
        if browser.isTabSwitcherPresented { browser.isTabSwitcherPresented = false }
        guard let tab, let card = cardFrames.byTab[tab.id], pageRect != .zero,
              let window = liveWebView?.window ?? flight.window,
              let picture = tab.id == browser.currentTab?.id
                ? (liveWebView.flatMap(ZoomFlight.snapshot(of:)) ?? browser.thumbnails[tab.id])
                : browser.thumbnails[tab.id] else {
            if let tab { browser.select(tab) }
            withAnimation(Motion.snappy) {
                cardsVisible = false
                shown = false
                browser.tabGridCoversPage = false
            } completion: { finish() }
            return
        }
        // A tab that hasn't been open since launch doesn't know its page colour yet. Its picture
        // does, so the colour beside the page can blend to it during the zoom.
        if tab.pageBackground == nil { tab.pageBackground = ZoomFlight.edgeColor(of: picture) }
        flight.start(picture, in: window, at: card, cornerRadius: TabGridCard.cornerRadius)
        let picked = flight.generation
        instantly { heroID = tab.id }
        flight.fly(to: pageRect, cornerRadius: 0) {
            withAnimation(Motion.zoom) {
                cardsVisible = false
                browser.tabGridLandingTab = tab
                browser.tabGridCoversPage = false
            }
        } landed: {
            let switching = tab.id != browser.currentTab?.id
            instantly {
                browser.select(tab)
                finish(keepingAddressBarHidden: true)
            }
            Task { @MainActor in
                // A tab that wasn't on screen needs a moment to draw. Keep its picture over it
                // until it has, so there's never a blank page.
                if switching {
                    var waited = 0
                    while waited < 40, tab.isAwaitingFirstPaint || browser.session(for: tab).webView.window == nil {
                        try? await Task.sleep(for: .milliseconds(25))
                        waited += 1
                    }
                }
                // A frame or so for the page to be on screen under the picture.
                try? await Task.sleep(for: .milliseconds(switching ? 50 : 16))
                guard flight.generation == picked else { return }
                flight.fadeOut(generation: picked)
                // The address bar comes in as the picture gives way to the page, rather than
                // appearing the moment the picture goes.
                withAnimation(Motion.zoom) { browser.tabGridHidesAddressBar = false }
            }
        }
    }

    private func instantly(_ change: () -> Void) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t, change)
    }

    private func finish(resettingButton: Bool = true, keepingAddressBarHidden: Bool = false) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            closingInto = nil
            shown = false
            browser.tabGridIsOnScreen = false
            cardsVisible = false
            heroID = nil
            // Cards report their frames again when the grid next appears. Old ones could send a
            // picture to where a tab that has since been pinned used to be.
            cardFrames.byTab = [:]
            cardFrames.scrollNumbers = nil
            cardFrames.scrollFrame = .zero
            browser.tabGridCoversPage = false
            browser.tabGridLandingTab = nil
            if !keepingAddressBarHidden { browser.tabGridHidesAddressBar = false }
        }
        if resettingButton, browser.isTabSwitcherPresented { browser.isTabSwitcherPresented = false }
    }

    private func tab(_ id: UUID) -> BrowserTab? { browser.currentSpace.allTabs.first { $0.id == id } }

    // MARK: Grid

    /// Cards have the page's shape, so its picture fits a card exactly.
    private var aspect: CGFloat {
        let size = pageRect == .zero ? overlaySize : pageRect.size
        return max(0.4, min(2, size.width / max(size.height, 1)))
    }

    private var columns: [GridItem] {
        browser.isUnfolded
            ? [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 16)]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    }

    private var grid: some View {
        let space = browser.currentSpace
        let listed = space.listedToday
        let hasPinned = !browser.pinnedRows(in: space).isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(space)
                // Three rows at most until asked, so many favourites don't push the cards off screen.
                FavoriteTiles(maxRows: 3, onOpened: { close(into: browser.currentTab) }, onSelect: openFavorite)
                // Changes with the space, and leaves with the cards when it does.
                VStack(alignment: .leading, spacing: 14) {
                    PinnedList(space: space, mode: .stack(reorderable: true)) { tab in
                        if isAtRest { close(into: tab) }
                    }
                    if hasPinned && !listed.isEmpty { Divider() }
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(Array(listed.enumerated()), id: \.element.id) { i, tab in
                            card(tab)
                                .spaceCascade(index: i, distance: 360, spaceSwitch: browser.lastSpaceSwitch)
                                .id(tab.id)
                        }
                    }
                    .scrollTargetLayout()
                    if listed.isEmpty && !hasPinned {
                        ContentUnavailableView(space.isPrivate ? "No private tabs" : "No tabs",
                                               systemImage: space.isPrivate ? "eye.slash" : "square.on.square",
                                               description: Text("Tap plus to open one."))
                    }
                }
                .id(space.id)
                .transition(SpaceListChange(browser: browser))
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 100)
        }
        .scrollPosition($position)
        // Read on take-off only, so kept off the view's state: scrolling doesn't redraw the gallery.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrames.scrollFrame = $0 }
        .onScrollGeometryChange(for: CardFrames.ScrollNumbers.self) { CardFrames.ScrollNumbers($0) } action: { _, numbers in
            cardFrames.scrollNumbers = numbers
        }
        .onScrollPhaseChange { _, phase in
            if isScrolling && !phase.isScrolling { scrollStoppedAt = .now }
            isScrolling = phase.isScrolling
        }
        // A Space picked some other way (a keyboard shortcut, a menu) lands where it should too.
        .onChange(of: browser.selectedSpaceID) { instantly { scroll(to: GalleryRules.target(for: browser.currentSpace)) } }
        .overlay(alignment: .bottom) { bottomBar }
        .opacity(cardsVisible ? 1 : 0)   // stays laid out so the picture has a card to fly to
        .animation(Motion.snappy, value: listed.map(\.id))
        .onKeyPress(.escape) { close(into: browser.currentTab); return .handled }
    }

    /// Leaves the grid where it is. The grid otherwise still follows the card it last scrolled to, and
    /// scrolls after that card (sideways too) when the cards change order.
    private func holdScroll() {
        guard let numbers = cardFrames.scrollNumbers else { return }
        instantly { position.scrollTo(y: numbers.offset + numbers.insetTop) }
    }

    private func scroll(to target: GalleryTarget) {
        switch target {
        case .card(let id): position.scrollTo(id: id, anchor: .center)
        case .top: position.scrollTo(edge: .top)
        }
    }

    /// A tile works like a card: a tab it goes to grows back to the page before it becomes current,
    /// so the zoom never ends on a page that hasn't drawn. A tile with no tab to go to opens one and
    /// the gallery fades.
    private func openFavorite(_ fav: Favorite) {
        guard isAtRest else { return }
        switch FavoriteRules.opening(fav, in: browser.currentSpace) {
        case .select(let tab):
            close(into: tab)
        case .openNew:
            browser.open(fav)
            close(into: browser.currentTab)
        }
    }

    private func header(_ space: Space) -> some View {
        // The tabs shown here: pinned ones outside Live Folders (which iOS doesn't show), and Today's.
        let count = space.pinned.filter { !space.isLivePinned($0.id) }.count + space.listedToday.count
        return HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(space.name).font(.title2.weight(.bold)).lineLimit(1)
                Text(count == 1 ? "1 tab" : "\(count) tabs").font(.footnote).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Menu {
                Button("Clear Tabs", systemImage: "xmark.circle") {
                    withAnimation(Motion.snappy) { browser.clearToday() }
                }
                .disabled(space.listedToday.allSatisfy { $0.id == space.selectedTabID })
                Button("New Space", systemImage: "plus.rectangle.on.rectangle") {
                    let made = withAnimation(Motion.spring) { browser.addSpace() }
                    instantly { scroll(to: GalleryRules.target(for: made)) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .background(.primary.opacity(0.06), in: .circle)
                    .contentShape(.circle)
            }
            .accessibilityLabel("More")
            .accessibilityHint("Clear Tabs and New Space.")
        }
    }

    private func card(_ tab: BrowserTab) -> some View {
        TabGridCard(tab: tab, selected: tab.id == browser.currentSpace.selectedTabID, aspect: aspect,
                    hidden: heroID == tab.id, frames: cardFrames,
                    onOpen: { if isAtRest { close(into: tab) } },
                    onCloseTapped: { if isAtRest { withAnimation(Motion.snappy) { browser.close(tab) } } },
                    onSwipedAway: { withAnimation(Motion.snappy) { browser.close(tab) } })
            .draggable(tab.id.uuidString) {
                TabThumbnail(tab: tab, image: browser.thumbnails[tab.id], cornerRadius: 14)
                    .frame(width: 140, height: 140 / aspect)
            }
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let id = UUID(uuidString: raw), let moved = self.tab(id) else { return false }
                holdScroll()
                withAnimation(Motion.snappy) { browser.moveTab(moved, before: tab) }
                return true
            }
    }

    /// Done, the Space switcher, new tab. Beside the Duo's vertical bar, which has its own tick and
    /// plus, only the Space switcher. The glass isn't interactive, so a long press on a Space reaches
    /// its menu rather than the glass's own press effect.
    private var bottomBar: some View {
        let ownButtons = verticalBarEdge == nil
        return HStack(spacing: 4) {
            if ownButtons {
                Button("Done") { browser.isTabSwitcherPresented = false }
                    .fontWeight(.semibold)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
                Spacer(minLength: 0)
            }
            SpaceSwitcher { s in switchSpace(to: s) }
            if ownButtons {
                Spacer(minLength: 0)
                Button { browser.presentNewTab() } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                        // Fixed colours, not `Color.primary`: inside the bar's glass a hierarchical style is
                        // drawn as vibrancy, which turned the circle mid-grey and made the button look disabled.
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 44, height: 44)
                        .background(Color(uiColor: .label), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Tab")
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 56)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, ownButtons ? 16 : 0)
        .frame(maxWidth: ownButtons ? BarMetrics.floatingBarMaxWidth : nil)
    }

    /// The new Space's own selected tab is centred (or the top shown) as its cards arrive.
    private func switchSpace(to space: Space) {
        withAnimation(Motion.snappy) { browser.selectSpace(space) }
        instantly { scroll(to: GalleryRules.target(for: space)) }
    }
}
