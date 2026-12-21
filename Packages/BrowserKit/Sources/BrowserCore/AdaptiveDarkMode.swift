#if os(iOS)
import Foundation
import WebKit

/// Apple's Adaptive Dark Mode, the one Safari added in iOS 27.3: when the phone is in Dark Mode, light
/// pages that have no dark mode of their own are repainted dark. It keeps hues, fixes text contrast and
/// leaves photos alone. Pages that already have a dark mode, or that opt out with `color-scheme: light only`,
/// are left as they are.
///
/// WebKit calls it "AX Custom Color Mode". The switch is private (`-[WKPreferences _setAXCustomColorModeEnabled:]`,
/// iOS 27.3) and the colour work lives in Apple's closed part of WebKit, so it only works on Apple's own WebKit.
/// On older systems the selector isn't there and nothing happens.
///
/// WebKit's switch doesn't look at Light and Dark Mode itself: while it's on, pages are repainted dark
/// either way. So it's on only while the setting is on *and* the system is in Dark Mode (`BrowserState
/// .adaptiveDarkModeIsActive`), set again on every live page when either changes, and each page load is
/// told the same (`_forceDisableAXCustomColorMode`), so a reload or a new page always matches.
enum AdaptiveDarkMode {
    private static var setter: Selector { NSSelectorFromString("_setAXCustomColorModeEnabled:") }
    private static var forceDisableSetter: Selector { NSSelectorFromString("_setForceDisableAXCustomColorMode:") }

    /// True when this system's WebKit has the switch.
    static var isAvailable: Bool { WKPreferences.instancesRespond(to: setter) }

    @MainActor
    static func set(_ on: Bool, in preferences: WKPreferences) {
        guard let method = class_getInstanceMethod(WKPreferences.self, setter) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let set = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        set(preferences, setter, on)
    }

    /// For one page load: keeps it out of Adaptive Dark Mode when `off`, whatever the preferences say.
    @MainActor
    static func setForceDisabled(_ off: Bool, in preferences: WKWebpagePreferences) {
        guard let method = class_getInstanceMethod(WKWebpagePreferences.self, forceDisableSetter) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let set = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        set(preferences, forceDisableSetter, off)
    }
}

extension WebViewPool {
    /// Turns Adaptive Dark Mode on or off for new tabs and for every live page.
    func setAdaptiveDarkMode(_ on: Bool) {
        guard AdaptiveDarkMode.isAvailable else { return }
        // A web view keeps its own copy of the configuration, so live pages are set one by one too.
        let preferences = [configuration.preferences, privateConfiguration.preferences]
            + allSessions.map(\.webView.configuration.preferences)
        for p in preferences { AdaptiveDarkMode.set(on, in: p) }
    }
}

extension BrowserState {
    /// Settings shows the switch only where the system's WebKit can do it (iOS 27.3 and later).
    public var adaptiveDarkModeAvailable: Bool { AdaptiveDarkMode.isAvailable }

    /// The setting is on and the system is in Dark Mode: pages are repainted now.
    public var adaptiveDarkModeIsActive: Bool { settings.adaptiveDarkMode && systemIsDark }

    /// Sets Adaptive Dark Mode on new tabs and every live page from the setting and the system's appearance.
    func applyAdaptiveDarkMode() {
        pool.setAdaptiveDarkMode(adaptiveDarkModeIsActive)
    }
}
#endif
