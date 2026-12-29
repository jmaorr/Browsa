import AppKit
import OSLog

/// Shows the icon someone picked for Browsa in the Dock while Browsa is closed. The Dock loads this at login, or
/// when Browsa's icon is added, into a helper process of its own that it shares with other apps' plug-ins. So it
/// does as little as it can: it puts up a finished picture, or gives the icon back to macOS.
@objc(BrowsaDockTile) @MainActor
final class BrowsaDockTile: NSObject, @preconcurrency NSDockTilePlugIn {
    private static let log = Logger(subsystem: "com.orriginal.browsa.dock-icon", category: "plug-in")
    private var tile: NSDockTile?
    private var store: DockIconStore?
    private var observer: SystemIconStyleObserver?

    func setDockTile(_ dockTile: NSDockTile?) {
        DistributedNotificationCenter.default().removeObserver(self)
        observer = nil
        tile = dockTile
        // Contents/PlugIns/BrowsaDockTile.docktileplugin, inside the app.
        let app = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard dockTile != nil, let id = Bundle(url: app)?.bundleIdentifier else {
            Self.log.notice("no tile")
            return
        }
        store = DockIconStore(appID: id)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refresh), name: DockIconStore.changed,
                                                            object: id, suspensionBehavior: .deliverImmediately)
        observer = SystemIconStyleObserver { [weak self] in self?.refresh() }
        refresh()
    }

    @objc private func refresh() {
        guard let tile, let store else { return }
        let style = SystemIconStyle.current
        if style != .drawnBySystem, store.name != nil, let picture = store.picture(dark: style == .dark) {
            let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
            view.image = picture
            view.imageScaling = .scaleProportionallyUpOrDown
            tile.contentView = view
            Self.log.notice("showing \(store.name ?? "", privacy: .public), \(String(describing: style), privacy: .public)")
        } else {
            guard tile.contentView != nil else {
                Self.log.notice("left alone, \(String(describing: style), privacy: .public)")
                return
            }
            tile.contentView = nil
            Self.log.notice("given back to macOS, \(String(describing: style), privacy: .public)")
        }
        tile.display()
    }
}
