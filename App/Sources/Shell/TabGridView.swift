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
///   Safari. A favourite's or pinned tab has a tile or a row instead, which the picture fades into and
///   out of, as an app does its icon. The flying picture is a UIKit view over the grid (`ZoomFlight`),
///   placed in window coordinates, so safe areas and the bars can't nudge it, and the page underneath only changes
///   once it has landed. The bars are above it, so their buttons don't move or blink.
/// - Top to bottom: the Space's name, favourites, pinned tabs and folders, a divider, then Today's
///   tabs as cards: in two columns. Only Today tabs get cards.
/// - It opens already scrolled to where it should be (`GalleryRules`): the current tab's card
///   centred, so the shrinking page lands on a card that is already in place; or the top, with the
///   tile or row lit, when the current tab is a favourite's or pinned. Switching Space inside it
///   does the same for that Space.
/// - The tabs button that opened it becomes a tick that closes it, in the same place, with plus beside
///   it as ever: in the Duo's vertical bar, or in `PhoneLayout`'s bar, where the Space switcher takes the
///   address's place. Beside the vertical bar the switcher floats at the bottom of the grid.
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
            FlightDeck(flight: flight)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
        let space = browser.currentSpace
        let target = GalleryRules.target(for: space)
        guard let tab = browser.currentTab, let wv = liveWebView, let picture = ZoomFlight.snapshot(of: wv) else {
            // No page to shrink (the start page, say): just fade the gallery in.
            if let tab = browser.currentTab { browser.captureThumbnail(of: tab) }
            instantly {
                shown = true
                browser.tabGridIsOnScreen = true
            }
            show(target, of: space)
            withAnimation(Motion.snappy) { cardsVisible = true; browser.tabGridCoversPage = true }
            return
        }
        browser.captureThumbnail(of: tab)
        let page = wv.convert(wv.bounds, to: nil)
        // The picture covers the page straight away, so the gallery can come up behind it.
        flight.start(picture, at: page, cornerRadius: flight.pageCornerRadius(for: page))
        withAnimation(Motion.zoom) { browser.tabGridHidesAddressBar = true }
        instantly {
            // Before the grid exists, so its first layout is already scrolled to the card.
            scroll(to: target)
            pageRect = page
            heroID = tab.id
            shown = true
            browser.tabGridIsOnScreen = true
            cardsVisible = false
        }
        Task { @MainActor in
            // The grid lays out under the picture, unseen.
            let frame = await place(target, frame: { target == .top ? spot(of: tab)?.frame : cardFrames.current(tab.id) }) {
                heroID == tab.id && shown
            }
            guard heroID == tab.id, shown else { return }
            guard let frame, let spot = spot(of: tab) else {
                // Nothing to land on, as when the tab's row is in a closed folder: the gallery fades in.
                flight.land()
                instantly { heroID = nil }
                withAnimation(Motion.snappy) { cardsVisible = true; browser.tabGridCoversPage = true }
                return
            }
            flight.fly(to: frame, cornerRadius: spot.cornerRadius, fade: spot.isCard ? .none : .away) {
                withAnimation(Motion.zoom) { cardsVisible = true; browser.tabGridCoversPage = true }
            } landed: {
                // The card's own picture is there at once, under this one; its outline fades in.
                withAnimation(Motion.snappy) { heroID = nil }
                flight.fadeOut(generation: flight.generation)
            }
        }
    }

    /// Where a tab is in the gallery: its card, or the favourite's tile or pinned row it has instead.
    private struct Spot {
        var frame: CGRect
        var cornerRadius: CGFloat
        var isCard: Bool
    }

    private func spot(of tab: BrowserTab) -> Spot? {
        if let favorite = tab.favoriteID, !tab.isPinned {
            return cardFrames.tiles[favorite].map {
                Spot(frame: $0, cornerRadius: FavoriteTiles.tileCornerRadius, isCard: false)
            }
        }
        return cardFrames.byTab[tab.id].map {
            Spot(frame: $0, cornerRadius: tab.isPinned ? TabRowLabel.cornerRadius : TabGridCard.cornerRadius, isCard: !tab.isPinned)
        }
    }

    /// Scrolls the grid so the target's card is in the middle, or as near as it can be, and says where that is.
    /// A tile or a row (the target is the top) is only scrolled to if it's out of sight.
    ///
    /// SwiftUI is asked first, but its answer can be late, a row out or scrolled sideways, so once the card
    /// has a frame the gallery scrolls to it itself (`GalleryLanding`), checked once per display frame. Nil
    /// if the card never settled. `slidingIn` is for cards still arriving from the side.
    private func place(_ target: GalleryTarget, slidingIn: Bool = false, frame look: () -> CGRect?,
                       while wanted: () -> Bool) async -> CGRect? {
        var last = ContinuousClock.now
        var elapsed: TimeInterval = 0
        var previous: CGRect?
        var asked: TimeInterval = 0
        var placed = false
        while true {
            await DisplayFrame.next()
            guard wanted() else { return nil }
            var frame = look()
            if slidingIn { frame?.origin.x = 0 }
            let now = ContinuousClock.now
            elapsed += GalleryLanding.counted((now - last) / .seconds(1))
            last = now
            // In sight, and clear of the bar at the bottom.
            var inSight = target == .top ? cardFrames.scroll?.viewport : nil
            inSight?.size.height -= Self.barRoom
            switch GalleryLanding.next(frame: frame, previous: previous, scroll: cardFrames.scroll, elapsed: elapsed,
                                       asked: asked, placed: placed, leftAloneIn: inSight) {
            case .fly(let settled): return settled
            case .wait: break
            case .rescroll:
                // Everything above the cards is laid out at once, so a tile or row that isn't there won't come.
                if target == .top { return nil }
                asked = elapsed
                instantly { scroll(to: target) }
            case .scroll(let offset):
                placed = true
                // The scroll position counts from the grid's resting top, the content offset from above
                // the top inset.
                let inset = cardFrames.scrollNumbers?.insetTop ?? 0
                instantly { position.scrollTo(point: CGPoint(x: 0, y: offset + inset)) }
            case .giveUp:
                holdScroll()
                return nil
            }
            previous = frame
        }
    }

    /// Another Space picked inside the gallery: its own current tab is centred, or its top shown, as its
    /// cards arrive.
    private func showSpace() {
        let space = browser.currentSpace
        show(GalleryRules.target(for: space), of: space)
    }

    /// Scrolls to `target` with no picture flying to it.
    private func show(_ target: GalleryTarget, of space: Space) {
        instantly { scroll(to: target) }
        guard shown, closingInto == nil, case .card(let id) = target else { return }
        Task { @MainActor in
            _ = await place(target, slidingIn: true, frame: { cardFrames.current(id) }) {
                shown && !isScrolling && closingInto == nil && browser.selectedSpaceID == space.id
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
        guard let tab, let spot = spot(of: tab), pageRect != .zero,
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
        let fade: ZoomFlight.Fade = spot.isCard ? .none : .intoView
        flight.start(picture, at: spot.frame, cornerRadius: spot.cornerRadius, fade: fade)
        let picked = flight.generation
        instantly { heroID = tab.id }
        flight.fly(to: pageRect, cornerRadius: flight.pageCornerRadius(for: pageRect), fade: fade) {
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
            cardFrames.forget()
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

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 2)

    /// Kept clear at the end of the grid for the bar over it.
    private static let barRoom: CGFloat = 100

    private var grid: some View {
        let space = browser.currentSpace
        let listed = space.listedToday
        let _ = cardFrames.show(space.id)
        let hasPinned = !browser.pinnedRows(in: space).isEmpty
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(space)
                // Three rows at most until asked, so many favourites don't push the cards off screen.
                FavoriteTiles(maxRows: 3, onOpened: { close(into: browser.currentTab) }, onSelect: openFavorite,
                              onTileFrame: { cardFrames.tiles[$0.id] = $1 })
                // Changes with the space, and leaves with the cards when it does.
                VStack(alignment: .leading, spacing: 14) {
                    PinnedList(space: space, mode: .stack(reorderable: true),
                               onSelect: { if isAtRest { close(into: $0) } },
                               onRowFrame: { cardFrames.report($1, of: $0.id, in: space.id) })
                    if hasPinned && !listed.isEmpty { Divider() }
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(Array(listed.enumerated()), id: \.element.id) { i, tab in
                            card(tab, in: space)
                                .spaceCascade(index: i, distance: 360, spaceSwitch: browser.lastSpaceSwitch)
                                .id(tab.id)
                        }
                    }
                    // Not a scroll target layout: the grid would follow a card from then on, and jump up and
                    // sideways when cards close. Scrolling to a card needs only its id.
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
            .padding(.bottom, Self.barRoom)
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
        // However it was picked: the bar, a menu, a keyboard shortcut.
        .onChange(of: browser.selectedSpaceID) { showSpace() }
        .overlay(alignment: .bottom) { if verticalBarEdge != nil { floatingSpaces } }
        .opacity(cardsVisible ? 1 : 0)   // stays laid out so the picture has a card to fly to
        .animation(Motion.snappy, value: listed.map(\.id))
        .onKeyPress(.escape) { close(into: browser.currentTab); return .handled }
    }

    /// Leaves the grid where it is. The grid otherwise still follows the card it last scrolled to, and
    /// scrolls after that card (sideways too) when the cards change order.
    private func holdScroll() {
        guard let numbers = cardFrames.scrollNumbers else { return }
        instantly { position.scrollTo(point: CGPoint(x: 0, y: numbers.offset + numbers.insetTop)) }
    }

    private func scroll(to target: GalleryTarget) {
        switch target {
        case .card(let id): position.scrollTo(id: id, anchor: .center)
        // Not the top edge: that's the top of the cards, past the favourites and the grid's side margin.
        case .top: position.scrollTo(point: .zero)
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
                    withAnimation(Motion.spring) { _ = browser.addSpace() }
                }
                Divider()
                Button("Settings", systemImage: "gearshape") {
                    browser.isSettingsPresented = true
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .background(.primary.opacity(0.06), in: .circle)
                    .contentShape(.circle)
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("tabGridMore")
            .accessibilityHint("Clear Tabs, New Space, and Settings.")
        }
    }

    private func card(_ tab: BrowserTab, in space: Space) -> some View {
        TabGridCard(tab: tab, space: space.id, selected: tab.id == space.selectedTabID, aspect: aspect,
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

    /// The Space switcher beside the Duo's vertical bar, which has the tick and the plus. The glass isn't
    /// interactive, so a long press on a Space reaches its menu rather than the glass's own press effect.
    private var floatingSpaces: some View {
        SpaceSwitcher { space in withAnimation(Motion.snappy) { browser.selectSpace(space) } }
            .padding(.horizontal, 6)
            .frame(minHeight: 56)
            .glassEffect(.regular, in: .capsule)
    }
}
