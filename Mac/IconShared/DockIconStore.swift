import AppKit

/// The app icon someone picked, as finished pictures, where both Browsa and its Dock plug-in can get at them.
/// Browsa writes them; the plug-in (which the Dock runs, so Browsa's icon holds while it's closed) only shows them.
/// They're in a settings domain of their own rather than a file, which the Dock's helper may not be allowed to read.
struct DockIconStore {
    /// Browsa's bundle ID, so Browsa Dev and Browsa each keep their own.
    let appID: String

    private var suite: String { appID + ".dock-icon" }
    private var defaults: UserDefaults? { UserDefaults(suiteName: suite) }

    /// Sent to every process when the pictures change. Its object is `appID`.
    static let changed = Notification.Name("com.orriginal.browsa.dock-icon-changed")

    /// The picked icon's design, as text. Nil for the standard icon.
    var name: String? { defaults?.string(forKey: "name") }

    func picture(dark: Bool) -> NSImage? {
        defaults?.data(forKey: dark ? "dark" : "light").flatMap(NSImage.init(data:))
    }

    /// What drew the pictures (see `AppIconSwitcher`), so they can be drawn again when that's changed.
    var drawnBy: String? { defaults?.string(forKey: "drawnBy") }

    func save(name: String, light: Data, dark: Data, drawnBy: String) {
        defaults?.set(light, forKey: "light")
        defaults?.set(dark, forKey: "dark")
        defaults?.set(drawnBy, forKey: "drawnBy")
        defaults?.set(name, forKey: "name")
        announce()
    }

    func clear() {
        defaults?.removePersistentDomain(forName: suite)
        announce()
    }

    private func announce() {
        defaults?.synchronize()
        DistributedNotificationCenter.default().postNotificationName(Self.changed, object: appID, userInfo: nil, deliverImmediately: true)
    }
}

/// How macOS is showing app icons (System Settings › Appearance).
enum SystemIconStyle: Equatable {
    case light, dark
    /// Clear or Tinted: only macOS can draw those, and only for the standard icon.
    case drawnBySystem

    static var current: SystemIconStyle {
        let defaults = UserDefaults.standard
        let isDark = defaults.string(forKey: "AppleInterfaceStyle") == "Dark"
        // Not documented by Apple. Missing on a Mac that never changed it, which is the light icon always.
        guard let theme = defaults.string(forKey: "AppleIconAppearanceTheme") else { return .light }
        if theme.hasPrefix("Clear") || theme.hasPrefix("Tinted") { return .drawnBySystem }
        if theme.hasSuffix("Dark") { return .dark }
        return theme.hasSuffix("Automatic") && isDark ? .dark : .light
    }
}

/// Calls back on the main thread when macOS changes how it shows icons, or goes between light and dark.
final class SystemIconStyleObserver: NSObject {
    private static let keys = ["AppleIconAppearanceTheme", "AppleInterfaceStyle"]
    private let action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        super.init()
        for key in Self.keys { UserDefaults.standard.addObserver(self, forKeyPath: key, context: nil) }
    }

    deinit {
        for key in Self.keys { UserDefaults.standard.removeObserver(self, forKeyPath: key) }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        let action = action
        DispatchQueue.main.async { action() }
    }
}
