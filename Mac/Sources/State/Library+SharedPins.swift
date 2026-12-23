import Foundation
import BrowserCore

/// "Share pinned tabs across Spaces": keeps every ordinary Space's pinned tabs and folders the same.
/// The rules are `SharedPins` in BrowserCore; this reads the Spaces, applies what comes back, and does
/// what only the Mac has (windows that must move off a pin that went away, and its page).
extension Library {
    /// Brings every Space's pins in step with the one that changed. Returns true if it changed any Space.
    @discardableResult
    func sharePinnedTabs() -> Bool {
        guard sharesPinnedTabs, !isSharingPins else { return false }
        isSharingPins = true
        defer { isSharingPins = false }
        let spaces = regularSpaces
        // A tab that was unpinned isn't a pin any more; pinned again, it's a new one.
        for space in spaces { for tab in space.today where tab.pinKey != nil { tab.pinKey = nil } }
        let inputs = spaces.map { space in
            SharedPins.SpaceInput(id: space.id, pins: space.pinned.map {
                SharedPins.Pin(id: $0.id, key: $0.pinKey, url: $0.url, title: $0.title, customTitle: $0.customTitle)
            }, tree: space.pinnedTree)
        }
        let front = activeWindow?.currentSpace
        let result = SharedPins.reconcile(inputs, shared: sharedPins,
                                          active: front.flatMap { $0.isPrivate ? nil : $0.id })
        sharedPins = result.shared
        var changed = false
        for out in result.spaces {
            guard let space = spaces.first(where: { $0.id == out.id }) else { continue }
            if apply(out, to: space) { changed = true }
        }
        return changed
    }

    private func apply(_ out: SharedPins.SpaceOutput, to space: Space) -> Bool {
        // Windows showing a pin that's going move on first, while it's still in the list to measure from.
        let gone = space.pinned.filter { out.removed.contains($0.id) }
        for tab in gone {
            for w in windows where w.currentTab?.id == tab.id { w.moveOff(tab, in: space) }
        }
        var changed = !gone.isEmpty
        let existing = Dictionary(space.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let tabs = out.pins.map { pin -> BrowserTab in
            let tab = existing[pin.id] ?? BrowserTab(id: pin.id, url: pin.url, title: pin.title, isPinned: true)
            if tab.pinKey != pin.key { tab.pinKey = pin.key }
            if tab.customTitle != pin.customTitle { tab.customTitle = pin.customTitle; changed = true }
            return tab
        }
        if tabs.map(\.id) != space.pinned.map(\.id) { space.pinned = tabs; changed = true }
        if out.tree != space.pinnedTree { space.setPinnedLayout(out.tree); changed = true }
        for tab in gone {
            if space.selectedTabID == tab.id { space.selectedTabID = nil }
            for w in windows { w.tabLeft(tab, space: space) }
            unload(tab.id)
            syncCoordinator?.tabClosed(tabID: tab.id)
        }
        return changed
    }

    /// Sharing switched off: every Space keeps the pins it has, as pins of its own.
    func forgetPinKeys() {
        for space in regularSpaces { for tab in space.pinned { tab.pinKey = nil } }
    }
}
