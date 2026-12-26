import SwiftUI
import BrowserCore
import BrowserEngine
import Suggest

/// A tab being dragged around the sidebar. The sidebar owns the whole drag rather than handing it
/// to the system: the row lifts and follows the pointer, the rows around it slide apart to show
/// where it will land, and on release it settles into that gap. Everything stays inside the sidebar.
@Observable @MainActor
final class SidebarDragging {
    /// The window whose sidebar this is, for its own Today tabs. Set as a drag starts.
    @ObservationIgnored private weak var browser: Browser?

    /// Where a dragged tab would land: a slot among the other tabs of a section, or among the
    /// favourites, where it becomes the favourite's own tab.
    enum Target: Equatable {
        /// A slot among the pinned section's lines as shown (`Browser.pinnedRows`), at a depth:
        /// how many folders in. Moving the row left and right picks the depth, as in Arc.
        case pinned(Int, depth: Int)
        /// Into a pinned folder, at its end, by dropping on the middle of its line.
        case folder(UUID)
        /// A slot among Today's lines as shown, and the folder there it's in, if any.
        case today(Int, folder: UUID?)
        case favourite(Int)
        /// Another space, by dropping on its dot in the switcher.
        case space(UUID)
        /// Onto another tab, by dropping on the middle of its row: both go into a new folder.
        case tab(UUID)
        /// Onto the page, beside what's on screen, in that place from the left.
        case page(Int)
        /// Back in the thread it was picked up from (see `SplitTabRow`).
        case thread

        var isPinned: Bool { if case .pinned = self { true } else { false } }
        var isFolder: Bool { if case .folder = self { true } else { false } }
        var isToday: Bool { if case .today = self { true } else { false } }
        var isFavourite: Bool { if case .favourite = self { true } else { false } }
        var index: Int { switch self { case .pinned(let i, _), .today(let i, _), .favourite(let i): i; case .space, .folder, .tab, .page, .thread: 0 } }
        var depth: Int { switch self { case .pinned(_, let d): d; case .today(_, let f): f == nil ? 0 : 1; default: 0 } }
    }

    /// How far each folder level sets its lines in.
    nonisolated static let indent: CGFloat = 14

    struct Lift {
        /// A tab's id, a favourite's when `isFavourite`, or a pinned folder's when `isFolder`.
        let tabID: UUID
        var isFavourite = false
        var isFolder = false
        /// One tab pulled out of a split's row, which stays where it is.
        var fromThread = false
        /// Where it came from, for a drag that ends nowhere useful.
        let origin: Target
        /// From the row's top-left corner to the pointer, so the row doesn't jump to the pointer.
        let grab: CGSize
        let size: CGSize
    }

    nonisolated static let coordinateSpace = "sidebar"

    private(set) var lift: Lift? {
        didSet {
            browser?.isDraggingTab = lift != nil
            if oldValue == nil, lift != nil { watchForLostRelease() }
        }
    }
    /// When what's lifted was last held or moved.
    @ObservationIgnored private var lastMove = Date.now
    /// SpikeBrowsa's own drags, which hold a tab with no button down.
    @ObservationIgnored private var holdsWithoutButton = false
    /// The pointer, in the sidebar's coordinate space.
    private(set) var location: CGPoint = .zero { didSet { lastMove = .now } }
    private(set) var target: Target? {
        didSet {
            // Over another tab the gap stays where it was: closing it would slide that tab away
            // from under the pointer.
            if case .tab? = target {} else { gap = target }
            if case .page(let place)? = target { browser?.splitDrop = place } else if browser?.splitDrop != nil { browser?.splitDrop = nil }
        }
    }
    /// The slot the list shows a gap at: the target, or the last slot before the pointer moved onto a tab.
    private(set) var gap: Target?
    /// Released and gliding into its gap; the list is about to commit the move.
    private(set) var settling = false
    /// Dropped on another space: shrinking into its dot.
    private(set) var leaving = false
    /// The size of a favourite tile, which the lifted tab shrinks to over the favourites.
    var tileSize = CGSize(width: 56, height: 50)
    /// The favourites in order, and whether the dragged tab may join them; set as the drag starts.
    private var favouriteOrder: [UUID] = []
    private var favouritesAllowed = false

    // Layout, reported by the views in the sidebar's coordinate space.
    var rowFrames: [UUID: CGRect] = [:]
    /// Each tab's own line inside a split's row.
    var threadFrames: [UUID: CGRect] = [:]
    var newTabFrame: CGRect = .zero
    var gapFrame: CGRect = .zero
    /// The favourites grid, or the zone standing in for an empty one. Zero while neither shows.
    var favouritesFrame: CGRect = .zero
    var tileFrames: [UUID: CGRect] = [:]
    /// The switcher's dots, by space.
    var spaceFrames: [UUID: CGRect] = [:]
    /// The "Drop here to pin" zone, while it shows.
    var pinZoneFrame: CGRect = .zero
    /// The sidebar's top-left corner in the window, for tools that think in window points.
    var originInWindow: CGPoint = .zero
    /// The sidebar's size in its own coordinate space, so a lifted row can be kept whole inside it.
    var containerSize: CGSize = .zero
    /// The compact rail's scroll view top edge, in the sidebar's coordinate space. A tile whose
    /// hover badge would overhang past it tucks the badge flush with the tile's top edge instead,
    /// so the scroll view's clip never slices the box. -.infinity until the rail reports it.
    var railListTop: CGFloat = -.infinity
    #if SPIKE
    /// The most recently shown sidebar, for SpikeBrowsa's drag hook.
    static weak var latest: SidebarDragging?

    /// A drag whose release never arrives.
    func spikeLoseRelease(of tab: BrowserTab, browser: Browser) {
        guard let row = rowFrames[tab.id] else { return }
        for y in [0, 10, 30] { changed(tab, from: CGPoint(x: row.midX, y: row.midY), to: CGPoint(x: row.midX + 8, y: row.midY + Double(y)), in: browser.currentSpace, browser: browser) }
    }

    /// Drags the tab under `from` to `to` — both in the sidebar's coordinate space — as a person
    /// would, over `duration`, holding `hold` seconds before dropping (so a screenshot can catch
    /// the lift mid-drag).
    func spikeDrag(from: CGPoint, to: CGPoint, duration: Double, hold: Double = 0, browser: Browser) async -> Bool {
        let a = from
        let b = to
        holdsWithoutButton = true
        defer { holdsWithoutButton = false }
        let space = browser.currentSpace
        let steps = max(2, Int(duration * 60))
        if let fav = browser.favorites.first(where: { tileFrames[$0.id]?.contains(a) == true }) {
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
                changed(fav, from: a, to: CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e), in: space, browser: browser)
                try? await Task.sleep(for: .milliseconds(16))
            }
            try? await Task.sleep(for: .milliseconds(150))
            ended(fav, in: space, browser: browser)
            return true
        }
        let rows = browser.todayRows(in: space).map(\.id) + browser.pinnedRows(in: space).map(\.id)
        let threaded = space.allTabs.first { threadFrames[$0.id]?.contains(a) == true && browser.rowTabs($0).count > 1 }
        guard let tab = threaded ?? space.allTabs.first(where: { rows.contains($0.id) && rowFrames[$0.id]?.contains(a) == true }) else { return false }
        for i in 0...steps {
            // Ease in and out, like a hand.
            let t = Double(i) / Double(steps)
            let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            changed(tab, from: a, to: CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e), in: space, browser: browser,
                    fromThread: threaded != nil)
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .seconds(hold))
        try? await Task.sleep(for: .milliseconds(150))
        ended(tab, in: space, browser: browser)
        return true
    }
    #endif

    func isLifted(_ id: UUID) -> Bool { lift.map { !$0.isFavourite && !$0.fromThread && $0.tabID == id } ?? false }
    /// A tab being pulled out of its split's row.
    func isPulled(_ id: UUID) -> Bool { lift.map { $0.fromThread && $0.tabID == id } ?? false }
    /// As tall as what would land in it: a split's row is taller than a tab's.
    func gapHeight(_ row: CGFloat) -> CGFloat { lift.map { $0.isFavourite || $0.fromThread ? row : max(row, $0.size.height) } ?? row }
    /// The tab or folder being dragged, when it's one of those.
    var liftedID: UUID? { lift.flatMap { $0.isFavourite || $0.fromThread ? nil : $0.tabID } }
    func isLiftedFavourite(_ id: UUID) -> Bool { lift.map { $0.isFavourite && $0.tabID == id } ?? false }

    /// The top-left corner the lifted row is drawn at.
    var liftedOrigin: CGPoint {
        guard let lift else { return .zero }
        return CGPoint(x: location.x - lift.grab.width, y: location.y - lift.grab.height)
    }

    /// Keeps a lifted card whole inside the sidebar: never cut off at the top (where the compact
    /// bar would slice it) or at the bottom.
    func clampedY(_ y: CGFloat, cardHeight: CGFloat) -> CGFloat {
        guard containerSize.height > 0 else { return y }
        return min(max(y, 0), max(0, containerSize.height - cardHeight))
    }

    /// Same horizontally, for the rail's square lift card, which is wider than the rail.
    func clampedX(_ x: CGFloat, cardWidth: CGFloat) -> CGFloat {
        guard containerSize.width > 0 else { return x }
        return min(max(x, 0), max(0, containerSize.width - cardWidth))
    }

    // MARK: Gesture

    /// A drag can end without the gesture ever saying so (its row was replaced under the pointer, or the release went
    /// somewhere else), which left the tab floating over the list for good. With the button up and nothing moving
    /// for a second, longer than putting it down takes, it goes back where it was.
    private func watchForLostRelease() {
        lastMove = .now
        Task { @MainActor [weak self] in
            while let self, lift != nil {
                if NSEvent.pressedMouseButtons & 1 != 0 || holdsWithoutButton {
                    lastMove = .now
                } else if Date.now.timeIntervalSince(lastMove) > 1 {
                    withAnimation(Motion.snappy) { lift = nil; target = nil; settling = false; leaving = false }
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func changed(_ tab: BrowserTab, _ value: DragGesture.Value, in space: Space, browser: Browser, fromThread: Bool = false) {
        changed(tab, from: value.startLocation, to: value.location, in: space, browser: browser, fromThread: fromThread)
    }

    func changed(_ tab: BrowserTab, from start: CGPoint, to point: CGPoint, in space: Space, browser: Browser, fromThread: Bool = false) {
        guard !settling else { return }
        let start = ReadingDirection.point(start, in: containerSize.width), point = ReadingDirection.point(point, in: containerSize.width)
        self.browser = browser
        if lift == nil {
            guard let frame = fromThread ? threadFrames[tab.id] : rowFrames[tab.id] else { return }
            favouriteOrder = browser.sortedFavorites.map(\.id)
            favouritesAllowed = canFavourite(tab, browser: browser)
            let origin = fromThread ? .thread : slot(of: tab, in: space)
            location = point
            withAnimation(Motion.snappy) {
                lift = Lift(tabID: tab.id, fromThread: fromThread, origin: origin,
                            grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY),
                            size: frame.size)
                target = origin
            }
            return
        }
        location = point
        retarget = { [weak self] in self?.update(tab, in: space) }
        update(tab, in: space)
    }

    private func update(_ tab: BrowserTab, in space: Space) {
        guard lift != nil, !settling else { return }
        let next = resolveTarget(for: tab, in: space)
        if next != target { withAnimation(Motion.snappy) { target = next } }
    }

    /// Picks the slot again with the pointer where it is, after the list scrolled under it.
    private(set) var retarget: (() -> Void)?

    /// How fast the tab list should scroll, in points per frame, with the pointer near its top or
    /// bottom edge during a drag: faster the closer it gets. Zero elsewhere.
    func autoscrollSpeed(in list: CGRect) -> CGFloat {
        guard lift != nil, !settling, list.height > 0, list.minX - 20 ... list.maxX + 20 ~= location.x else { return 0 }
        let band: CGFloat = 36
        if location.y > list.minY, location.y < list.minY + band { return -8 * (1 - (location.y - list.minY) / band) - 1 }
        if location.y < list.maxY, location.y > list.maxY - band { return 8 * (1 - (list.maxY - location.y) / band) + 1 }
        return 0
    }

    // MARK: Favourites

    /// A favourite picked up: it can move among the favourites, or come down into the list as a
    /// tab, pinned or not, and stop being a favourite.
    func changed(_ fav: Favorite, from start: CGPoint, to point: CGPoint, in space: Space, browser: Browser) {
        guard !settling else { return }
        let start = ReadingDirection.point(start, in: containerSize.width), point = ReadingDirection.point(point, in: containerSize.width)
        self.browser = browser
        if lift == nil {
            guard let frame = tileFrames[fav.id] else { return }
            let order = browser.sortedFavorites.map(\.id)
            favouriteOrder = order.filter { $0 != fav.id }
            favouritesAllowed = true
            tileSize = frame.size
            let origin = Target.favourite(order.firstIndex(of: fav.id) ?? 0)
            location = point
            // As a row it lines up with the list, held where the pointer is across it.
            let rowWidth = newTabFrame.width > 0 ? newTabFrame.width : 240
            withAnimation(Motion.snappy) {
                lift = Lift(tabID: fav.id, isFavourite: true, origin: origin,
                            grab: CGSize(width: min(max(start.x - newTabFrame.minX, 20), rowWidth - 20), height: 17),
                            size: CGSize(width: rowWidth, height: 34))
                target = origin
            }
            return
        }
        location = point
        retarget = { [weak self] in
            guard let self, lift != nil, !settling else { return }
            let next = resolveFavouriteTarget(in: space)
            if next != target { withAnimation(Motion.snappy) { target = next } }
        }
        retarget?()
    }

    func ended(_ fav: Favorite, in space: Space, browser: Browser) {
        guard let lift, lift.isFavourite, !settling else { return }
        if target == nil { withAnimation(Motion.snappy) { target = lift.origin } }
        settling = true
        DispatchQueue.main.async { [self] in
            let firstPin = target?.isPinned == true && browser.pinnedRows(in: space).isEmpty
            let landing = firstPin ? pinZoneFrame : gapFrame
            if case .folder(let id)? = target, let row = rowFrames[id] {
                withAnimation(Motion.snappy) {
                    location = CGPoint(x: row.minX + lift.grab.width, y: row.minY + lift.grab.height)
                    leaving = true
                } completion: { [self] in
                    commit(fav, in: space, browser: browser)
                    leaving = false
                }
                return
            }
            withAnimation(Motion.snappy) {
                if target?.isFavourite == true {
                    location = CGPoint(x: landing.midX, y: landing.midY)
                } else {
                    location = CGPoint(x: landing.minX + lift.grab.width, y: landing.minY + lift.grab.height)
                }
            } completion: { [self] in
                commit(fav, in: space, browser: browser)
            }
        }
    }

    private func commit(_ fav: Favorite, in space: Space, browser: Browser) {
        defer {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { lift = nil; target = nil; settling = false }
        }
        guard let lift, let target, target != lift.origin else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if case .favourite(let i) = target {
                browser.moveFavorite(fav, before: i < favouriteOrder.count ? browser.favorites.first { $0.id == favouriteOrder[i] } : nil)
                return
            }
            // Down into the list: its own tab if it has one here, otherwise a new one, and it's no
            // longer a favourite.
            let place = pinnedPlace(for: target, hiding: nil, in: space, browser: browser)
            let lines = todayLines(in: space, hiding: nil)
            let tab = space.today.first { $0.favoriteID == fav.id && browser.lists($0) }
                ?? browser.newTab(url: fav.url, in: space, source: .bookmark, select: false)
            browser.removeFavorite(fav)
            if let place {
                browser.pin(tab, in: space, at: place)
            } else if case .folder(let id) = target {
                browser.put(tab, inTodayFolder: id, of: space)
            } else {
                drop(tab, at: target, lines: lines, in: space, browser: browser)
            }
        }
    }

    /// Like a tab's, but every tab in the list is another tab, and there's no moving to a space.
    private func resolveFavouriteTarget(in space: Space) -> Target? {
        if favouritesFrame != .zero, location.y < favouritesFrame.maxY + 6 {
            guard favouritesFrame.insetBy(dx: -12, dy: -12).contains(location) else { return nil }
            let before = favouriteOrder.filter { id in
                guard let r = tileFrames[id] else { return false }
                return r.maxY < location.y || (r.minY <= location.y && r.midX < location.x)
            }
            return .favourite(before.count)
        }
        guard !space.isPrivate else { return nil }
        if location.y < newTabFrame.midY { return pinnedTarget(in: space) }
        return todayTarget(in: space)
    }

    // MARK: Today, with its folders

    /// Today's lines as the sidebar shows them. The compact rail has no folder lines: only the tabs, each knowing its folder.
    private func todayLines(in space: Space, hiding id: UUID?) -> [TodayLine] {
        guard let browser else { return space.listedToday.map { .tab($0, folder: nil) } }
        if browser.displayedTabDensity == .compact {
            return browser.todayRows(in: space).filter { $0.id != id }
                .map { t in .tab(t, folder: t.todayFolderID.flatMap { space.isTodayFolder($0) ? $0 : nil }) }
        }
        return browser.todayLines(in: space, hiding: id)
    }

    /// On the middle of a folder's line, into it; otherwise the slot between lines. After a folder's last tab the
    /// row's left edge says whether it's still in the folder, as among the pinned.
    private func todayTarget(in space: Space, movingFolder: Bool = false) -> Target {
        let lines = todayLines(in: space, hiding: liftedID)
        if !movingFolder, let folder = lines.first(where: { l in
            l.isFolder && (rowFrames[l.id].map { $0.insetBy(dx: 0, dy: $0.height * 0.25).contains(location) } ?? false)
        }) {
            return .folder(folder.id)
        }
        var index = lines.filter { (rowFrames[$0.id]?.midY ?? .infinity) < location.y }.count
        if movingFolder {
            // Folders in Today don't hold folders: past the one it's over.
            while index < lines.count, lines[index].folderID != nil { index += 1 }
            return .today(index, folder: nil)
        }
        if index < lines.count, let inside = lines[index].folderID { return .today(index, folder: inside) }
        guard index > 0 else { return .today(index, folder: nil) }
        let last: UUID? = switch lines[index - 1] {
        case .tab(_, let f): f
        case .folder(let f): f.isOpen ? f.id : nil
        }
        let edge = (lift.map { $0.isFavourite ? location.x - $0.grab.width : liftedOrigin.x } ?? location.x) - newTabFrame.minX
        return .today(index, folder: edge >= Self.indent / 2 ? last : nil)
    }

    /// The tab a slot in Today comes before; nil at the end. A folder's line stands for its first tab.
    private func tab(after index: Int, in lines: [TodayLine], of space: Space) -> BrowserTab? {
        for line in lines.dropFirst(index) {
            switch line {
            case .tab(let t, _): return t
            case .folder(let f):
                if let first = f.children.first?.id, let t = space.today.first(where: { $0.id == first }) { return t }
            }
        }
        return nil
    }

    private func drop(_ tab: BrowserTab, at target: Target, lines: [TodayLine], in space: Space, browser: Browser) {
        var folder: UUID?
        if case .today(_, let f) = target { folder = f }
        let row = browser.rowTabs(tab)
        // Last in a folder: after what's in it, whatever comes next in the list.
        if let folder, !(target.index < lines.count && lines[target.index].folderID == folder) {
            browser.put(tab, inTodayFolder: folder, of: space)
            return
        }
        browser.move(tab, before: self.tab(after: target.index, in: lines, of: space), pinned: false)
        for t in row { t.todayFolderID = folder }
        browser.scheduleSave()
    }

    // MARK: Pinned folders

    /// Where among the pinned the pointer is: on the middle of a folder's line (into it), or a slot
    /// between lines, at the depth the dragged row's left edge has moved to.
    private func pinnedTarget(in space: Space) -> Target {
        let rows = browser?.pinnedRows(in: space, hiding: liftedID) ?? []
        if let folder = rows.first(where: { r in
            r.isFolder && (rowFrames[r.id].map { $0.insetBy(dx: 0, dy: $0.height * 0.25).contains(location) } ?? false)
        }) {
            return .folder(folder.id)
        }
        let index = rows.filter { (rowFrames[$0.id]?.midY ?? .infinity) < location.y }.count
        let edge = (lift.map { $0.isFavourite ? location.x - $0.grab.width : liftedOrigin.x } ?? location.x) - newTabFrame.minX
        let range = PinnedOutline.depths(at: index, in: rows)
        let depth = min(max(Int((edge / Self.indent).rounded()), range.lowerBound), range.upperBound)
        return .pinned(index, depth: depth)
    }

    /// Where a pinned target puts things, counted without the dragged entry. Nil for other targets.
    private func pinnedPlace(for target: Target, hiding id: UUID?, in space: Space, browser: Browser) -> PinnedPlace? {
        switch target {
        case .folder(let folder) where !space.isTodayFolder(folder):
            return PinnedPlace(parent: folder, index: .max)
        case .pinned(let index, let depth):
            let rows = browser.pinnedRows(in: space, hiding: id)
            let layout = id.map { PinnedOutline.removing($0, from: space.pinnedTree).0 } ?? space.pinnedTree
            return PinnedOutline.place(at: index, depth: depth, rows: rows, layout: layout)
        default:
            return nil
        }
    }

    /// A folder picked up, carrying what it holds: it moves among the pinned, into other folders or out of them,
    /// and between Pinned and Today. A Live Folder stays pinned.
    func changed(folder id: UUID, from start: CGPoint, to point: CGPoint, in space: Space, browser: Browser) {
        guard !settling else { return }
        let start = ReadingDirection.point(start, in: containerSize.width), point = ReadingDirection.point(point, in: containerSize.width)
        self.browser = browser
        if lift == nil {
            guard let frame = rowFrames[id] else { return }
            let rows = browser.pinnedRows(in: space)
            let i = rows.firstIndex { $0.id == id } ?? 0
            let origin = space.isTodayFolder(id)
                ? Target.today(todayLines(in: space, hiding: nil).firstIndex { $0.id == id } ?? 0, folder: nil)
                : Target.pinned(i, depth: rows.indices.contains(i) ? rows[i].depth : 0)
            location = point
            withAnimation(Motion.snappy) {
                lift = Lift(tabID: id, isFolder: true, origin: origin,
                            grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY),
                            size: frame.size)
                target = origin
            }
            return
        }
        location = point
        retarget = { [weak self] in
            guard let self, lift != nil, !settling else { return }
            let live = PinnedOutline.folder(id, in: space.pinnedTree)?.live != nil
            let next = live || location.y < newTabFrame.midY ? pinnedTarget(in: space) : todayTarget(in: space, movingFolder: true)
            if next != target { withAnimation(Motion.snappy) { target = next } }
        }
        retarget?()
    }

    func ended(folder id: UUID, in space: Space, browser: Browser) {
        guard let lift, lift.isFolder, !settling else { return }
        settling = true
        DispatchQueue.main.async { [self] in
            if case .folder(let into)? = target, let row = rowFrames[into] {
                withAnimation(Motion.snappy) {
                    location = CGPoint(x: row.minX + lift.grab.width, y: row.minY + lift.grab.height)
                    leaving = true
                } completion: { [self] in
                    commit(folder: id, in: space, browser: browser)
                    leaving = false
                }
                return
            }
            withAnimation(Motion.snappy) {
                location = CGPoint(x: gapFrame.minX + lift.grab.width, y: gapFrame.minY + lift.grab.height)
            } completion: { [self] in
                commit(folder: id, in: space, browser: browser)
            }
        }
    }

    private func commit(folder id: UUID, in space: Space, browser: Browser) {
        defer {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { lift = nil; target = nil; settling = false }
        }
        guard let lift, let target, target != lift.origin else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) {
            if let place = pinnedPlace(for: target, hiding: id, in: space, browser: browser) {
                if space.isTodayFolder(id) { browser.library.pinFolder(id, in: space, at: place) }
                else { browser.library.movePinned(id, to: place, in: space) }
                return
            }
            let before = tab(after: target.index, in: todayLines(in: space, hiding: id), of: space)
            if space.isTodayFolder(id) {
                for tab in space.tabs(inTodayFolder: id) {
                    browser.library.move(tab, before: before, pinned: false, fallback: space)
                }
            } else {
                browser.library.unpinFolder(id, in: space, before: .some(before))
            }
        }
    }

    // MARK: Ending a tab's drag

    func ended(_ tab: BrowserTab, in space: Space, browser: Browser) {
        guard let lift, !lift.isFavourite, !settling else { return }
        // Nowhere useful: it goes home.
        if target == nil { withAnimation(Motion.snappy) { target = lift.origin } }
        settling = true
        // Let the gap find its final place before gliding into it. Pinning the first tab lands at
        // the top of the pin zone, where its row will be.
        if case .space(let id)? = target, let dot = spaceFrames[id] {
            withAnimation(Motion.snappy) {
                location = CGPoint(x: dot.midX, y: dot.midY)
                leaving = true
            } completion: { [self] in
                commit(tab, in: space, browser: browser)
                leaving = false
            }
            return
        }
        // Onto the page: it shrinks away where it was let go as the page makes room.
        if case .page? = target {
            withAnimation(Motion.quick) { leaving = true } completion: { [self] in
                commit(tab, in: space, browser: browser)
                leaving = false
            }
            return
        }
        DispatchQueue.main.async { [self] in
            if target == .thread, let home = threadFrames[lift.tabID] {
                withAnimation(Motion.snappy) {
                    location = CGPoint(x: home.minX + lift.grab.width, y: home.minY + lift.grab.height)
                } completion: { [self] in
                    commit(tab, in: space, browser: browser)
                }
                return
            }
            let firstPin = target?.isPinned == true && browser.pinnedRows(in: space, hiding: lift.tabID).isEmpty
            let landing = firstPin ? pinZoneFrame : gapFrame
            let onto: UUID? = switch target { case .folder(let id)?, .tab(let id)?: id; default: nil }
            if let onto, let row = rowFrames[onto] {
                withAnimation(Motion.snappy) {
                    location = CGPoint(x: row.minX + lift.grab.width, y: row.minY + lift.grab.height)
                    leaving = true
                } completion: { [self] in
                    commit(tab, in: space, browser: browser)
                    leaving = false
                }
                return
            }
            withAnimation(Motion.snappy) {
                if target?.isFavourite == true {
                    tileSize = landing.size
                    location = CGPoint(x: landing.midX, y: landing.midY)
                } else {
                    location = CGPoint(x: landing.minX + lift.grab.width, y: landing.minY + lift.grab.height)
                }
            } completion: { [self] in
                commit(tab, in: space, browser: browser)
            }
        }
    }

    private func commit(_ tab: BrowserTab, in space: Space, browser: Browser) {
        defer {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { lift = nil; target = nil; settling = false }
        }
        guard let lift, let target, target != lift.origin else { return }
        var quiet = Transaction()
        quiet.disablesAnimations = true
        if case .page(let place) = target {
            withAnimation(Motion.snappy) { browser.openInSplit(tab, at: place) }
            return
        }
        // Pulled out of its split's row: it's a tab of its own from here on.
        if lift.fromThread { withAnimation(Motion.snappy) { browser.removeFromSplit(tab) } }
        if case .tab(let id) = target {
            if let other = space.allTabs.first(where: { $0.id == id }) {
                withAnimation(Motion.snappy) { browser.newFolder(of: other, and: tab, in: space) }
            }
            return
        }
        if case .space(let id) = target {
            if let to = browser.spaces.first(where: { $0.id == id }) { withAnimation(Motion.spring) { browser.move(tab, to: to) } }
            return
        }
        if case .favourite(let i) = target {
            withTransaction(quiet) { makeFavourite(tab, at: i, browser: browser) }
            return
        }
        if let place = pinnedPlace(for: target, hiding: tab.id, in: space, browser: browser) {
            withTransaction(quiet) { browser.pin(tab, in: space, at: place) }
            return
        }
        withTransaction(quiet) {
            if case .folder(let id) = target { browser.put(tab, inTodayFolder: id, of: space) }
            else { drop(tab, at: target, lines: todayLines(in: space, hiding: tab.id), in: space, browser: browser) }
        }
    }

    /// The tab becomes a favourite at `index`, and the favourite's own tab, so it leaves the list
    /// and lives in its tile, as in Arc.
    /// The rule is `FavoriteRules.makeFavorite`, shared with iOS; unpinning goes through the window so
    /// the tab joins its Today list and a split comes along.
    private func makeFavourite(_ tab: BrowserTab, at index: Int, browser: Browser) {
        let library = browser.library
        guard let url = tab.url,
              let made = FavoriteRules.makeFavorite(tab, at: index, favorites: library.favorites, in: browser.currentSpace.id,
                                                    onlyThere: Preferences.keepsFavouritesToSpace,
                                                    setFavorites: { library.favorites = $0 },
                                                    unpin: { browser.move($0, before: nil, pinned: false) })
        else { return }
        if made.isNew { Task { await library.history.setBookmarked(url, true) } }
        browser.scheduleSave()
    }

    // MARK: Targeting

    /// A tab can join the favourites if it has an address that isn't one already.
    func canFavourite(_ tab: BrowserTab, browser: Browser) -> Bool {
        guard !Welcome.isWelcome(tab.url) else { return false }
        return FavoriteRules.canMakeFavorite(tab, in: browser.favorites)
    }

    private func slot(of tab: BrowserTab, in space: Space) -> Target {
        if tab.isPinned, let rows = browser?.pinnedRows(in: space), let i = rows.firstIndex(where: { $0.id == tab.id }) {
            return .pinned(i, depth: rows[i].depth)
        }
        let lines = todayLines(in: space, hiding: nil)
        let i = lines.firstIndex { $0.id == tab.id } ?? 0
        return .today(i, folder: lines.indices.contains(i) ? lines[i].folderID : nil)
    }

    /// Above the middle of New Tab is Pinned, below it is Today. Within a section, the slot is the
    /// number of other rows whose middle is above the pointer. Measured on the rows as laid out,
    /// gap included, which keeps it steady: a row that moves out of the way stays on its new side.
    private func resolveTarget(for tab: BrowserTab, in space: Space) -> Target? {
        if !tab.isPrivate, let (id, _) = spaceFrames.first(where: { $0.key != space.id && $0.value.insetBy(dx: -3, dy: -6).contains(location) }) {
            return .space(id)
        }
        // Past the sidebar, over the page: beside what's on screen: the page is
        // cut in as many equal parts as there will be panes, and it goes in the part it's over.
        if let browser, location.x > containerSize.width + 12, browser.canSplit(with: tab), let window = browser.nsWindow {
            let left = browser.isSidebarDocked ? containerSize.width : 0
            // The sidebar's own distance from the window's leading edge.
            let origin = ReadingDirection.isRightToLeft ? window.frame.width - originInWindow.x - containerSize.width : originInWindow.x
            let right = window.frame.width - origin - (browser.panel == nil ? 0 : browser.panelWidth)
            let panes = browser.shownTabs.count + 1
            let part = (location.x - left) / max(1, (right - left) / CGFloat(panes))
            return .page(min(max(Int(part), 0), panes - 1))
        }
        // Still over the thread it's part of.
        if lift?.fromThread == true, let row = browser?.rowTabs(tab).first, let frame = rowFrames[row.id],
           location.x > containerSize.width || frame.insetBy(dx: -20, dy: 0).contains(location) {
            return .thread
        }
        // Up among the favourites: the slot is the number of tiles before the pointer, reading
        // left to right, top to bottom.
        if favouritesFrame != .zero, location.y < favouritesFrame.maxY + 6 {
            guard favouritesFrame.insetBy(dx: -12, dy: -12).contains(location), favouritesAllowed else { return nil }
            let before = favouriteOrder.filter { id in
                guard let r = tileFrames[id] else { return false }
                return r.maxY < location.y || (r.minY <= location.y && r.midX < location.x)
            }
            return .favourite(before.count)
        }
        if let onto = tabUnderPointer(besides: tab, in: space) { return .tab(onto) }
        if location.y < newTabFrame.midY && !space.isPrivate && !tab.isPrivate { return pinnedTarget(in: space) }
        return todayTarget(in: space)
    }

    /// The tab whose row's middle half the pointer is on, if the two can share a folder. The outer
    /// quarters are for sliding past it.
    private func tabUnderPointer(besides tab: BrowserTab, in space: Space) -> UUID? {
        guard let browser, !space.isPrivate, !tab.isPrivate else { return nil }
        let pinned = browser.pinnedRows(in: space, hiding: liftedID).filter { !$0.isFolder }.map(\.id)
        // Folders in Today don't hold folders, so a tab in one isn't somewhere to start another.
        let rows = pinned + todayLines(in: space, hiding: liftedID).filter { !$0.isFolder && $0.folderID == nil }.map(\.id)
        let own = browser.rowTabs(tab).map(\.id)
        guard let id = rows.first(where: { id in
            !own.contains(id) && (rowFrames[id].map { $0.insetBy(dx: 0, dy: $0.height * 0.25).contains(location) } ?? false)
        }) else { return nil }
        // A Live Folder fills itself; it takes no folders of ours.
        let around = PinnedOutline.path(of: id, in: space.pinnedTree) ?? []
        return around.contains { PinnedOutline.folder($0, in: space.pinnedTree)?.live != nil } ? nil : id
    }
}

/// The row under the pointer while a tab is dragged, raised a little above the sidebar. Over the
/// favourites it shrinks to a tile.
struct LiftedTabRow: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging

    var body: some View {
        if let lift = dragging.lift, lift.isFavourite, let fav = browser.favorites.first(where: { $0.id == lift.tabID }) {
            liftedFavourite(fav, lift: lift)
        } else if let lift = dragging.lift, lift.isFolder,
                  let folder = browser.currentSpace.folder(lift.tabID) {
            FolderRowLabel(folder: folder, selected: !dragging.settling)
                .frame(width: lift.size.width, height: lift.size.height)
                .background(PanelFill(), in: .rect(cornerRadius: 9, style: .continuous))
                .clipShape(.rect(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(dragging.settling ? 0.06 : 0.16), radius: dragging.settling ? 2 : 10,
                        y: dragging.settling ? 1 : 5)
                .scaleEffect(dragging.leaving ? 0.15 : dragging.settling ? 1 : 1.03, anchor: .init(
                    x: lift.grab.width / max(lift.size.width, 1), y: lift.grab.height / max(lift.size.height, 1)))
                .opacity(dragging.leaving ? 0 : 1)
                .offset(x: dragging.liftedOrigin.x,
                        y: dragging.clampedY(dragging.liftedOrigin.y, cardHeight: lift.size.height))
                .allowsHitTesting(false)
                .transition(.identity)
        } else if let lift = dragging.lift, !lift.isFavourite,
           let tab = browser.currentSpace.allTabs.first(where: { $0.id == lift.tabID }) {
            // Over the favourites it's a tile; over a space's dot, a small chip that leaves the dot in view.
            let overSpace = if case .space? = dragging.target { true } else { false }
            let asTile = dragging.target?.isFavourite == true || overSpace
            // A rail tab lifts as a square card with the same padding on every side, not
            // stretched to the row's frame (which padded the sides but not the top and bottom).
            let compactCard = browser.displayedTabDensity == .compact && !asTile && !overSpace
            // Tile + 8: a 4 pt margin a side, and still narrow enough to stay whole inside the rail.
            let cardSide = TabDensity.compact.rowHeight + 8
            let size = overSpace ? CGSize(width: 34, height: 30) : asTile ? dragging.tileSize
                : compactCard ? CGSize(width: cardSide, height: cardSide) : lift.size
            let origin = asTile
                ? CGPoint(x: dragging.location.x - size.width / 2,
                          y: dragging.location.y - size.height / 2 - (overSpace ? 30 : 0))
                : compactCard
                    ? CGPoint(x: dragging.liftedOrigin.x - (cardSide - lift.size.width) / 2,
                              y: dragging.liftedOrigin.y - (cardSide - lift.size.height) / 2)
                    : dragging.liftedOrigin
            // Raised on a card while it moves; settles back to how the row really looks as it lands.
            let selected = tab.id == browser.selectedTabID(in: browser.currentSpace)
            let onto = switch dragging.target { case .tab?, .page?: true; default: false }
            ZStack {
                // A drag that started in the compact rail lifts the rail's icon row, not the
                // full sidebar row.
                if browser.displayedTabDensity == .compact {
                    CompactTabRow(tab: tab, selected: selected || !dragging.settling, isLifted: true)
                        .frame(width: compactCard ? TabDensity.compact.rowHeight : lift.size.width,
                               height: compactCard ? TabDensity.compact.rowHeight : lift.size.height)
                        .opacity(asTile ? 0 : 1)
                } else {
                    Group {
                        if lift.fromThread {
                            TabRow(tab: tab, selected: selected || !dragging.settling, isLifted: true)
                        } else {
                            SidebarRow(tab: tab, selected: selected || !dragging.settling, isLifted: true)
                        }
                    }
                        .frame(width: lift.size.width, height: lift.size.height)
                        .opacity(asTile ? 0 : 1)
                }
                if let url = tab.url {
                    FaviconView(url: url, size: overSpace ? 18 : 26, chip: true, letter: tab.displayTitle, isPrivate: tab.isPrivate)
                        .frame(width: size.width, height: size.height)
                        .background(SelectedFill(), in: .rect(cornerRadius: 12, style: .continuous))
                        .opacity(asTile ? 1 : 0)
                }
            }
            .frame(width: size.width, height: size.height)
            // Solid underneath, so the rows it passes over don't show through.
            .background(PanelFill(), in: .rect(cornerRadius: (asTile || compactCard) ? 12 : 9, style: .continuous))
            .clipShape(.rect(cornerRadius: (asTile || compactCard) ? 12 : 9, style: .continuous))
            .shadow(color: .black.opacity(dragging.settling ? 0.06 : 0.16), radius: dragging.settling ? 2 : 10,
                    y: dragging.settling ? 1 : 5)
            // Onto another tab or the page it draws in, so what it would land on shows around it.
            .scaleEffect(dragging.leaving ? 0.15 : dragging.settling ? 1 : onto ? 0.8 : 1.03, anchor: .init(
                x: lift.grab.width / max(lift.size.width, 1), y: lift.grab.height / max(lift.size.height, 1)))
            .opacity(dragging.leaving ? 0 : onto ? 0.85 : 1)
            // The rail's card stays whole inside the rail, until it's taken out over the page.
            .offset(x: compactCard && dragging.location.x < dragging.containerSize.width
                    ? dragging.clampedX(origin.x, cardWidth: size.width) : origin.x,
                    y: dragging.clampedY(origin.y, cardHeight: size.height))
            .allowsHitTesting(false)
            .transition(.identity)
        }
    }

    /// A favourite under the pointer: its tile among the favourites, a tab row over the list.
    private func liftedFavourite(_ fav: Favorite, lift: SidebarDragging.Lift) -> some View {
        let asRow = dragging.target?.isPinned == true || dragging.target?.isToday == true || dragging.target?.isFolder == true
        let size = asRow ? lift.size : dragging.tileSize
        let origin = asRow ? dragging.liftedOrigin
            : CGPoint(x: dragging.location.x - size.width / 2, y: dragging.location.y - size.height / 2)
        let name = fav.customName ?? fav.title
        return ZStack {
            HStack(spacing: 10) {
                FaviconView(url: fav.url, size: 16, letter: name)
                Text(name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(width: lift.size.width, height: lift.size.height)
            .opacity(asRow ? 1 : 0)
            FaviconView(url: fav.url, size: 26, chip: true, letter: name)
                .frame(width: size.width, height: size.height)
                .opacity(asRow ? 0 : 1)
        }
        .frame(width: size.width, height: size.height)
        .background(SelectedFill(), in: .rect(cornerRadius: asRow ? 9 : 12, style: .continuous))
        .background(PanelFill(), in: .rect(cornerRadius: asRow ? 9 : 12, style: .continuous))
        .clipShape(.rect(cornerRadius: asRow ? 9 : 12, style: .continuous))
        .shadow(color: .black.opacity(dragging.settling ? 0.06 : 0.16), radius: dragging.settling ? 2 : 10,
                y: dragging.settling ? 1 : 5)
        .scaleEffect(dragging.settling ? 1 : 1.04)
        .offset(x: origin.x, y: origin.y)
        .allowsHitTesting(false)
        .transition(.identity)
    }
}
