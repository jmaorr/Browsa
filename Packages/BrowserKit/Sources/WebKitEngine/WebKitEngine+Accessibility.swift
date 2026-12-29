#if os(macOS)
import BrowserEngine
import WebKit

/// Settings › Accessibility on every page. Sizes and the Tab key are WebKit's own switches; the rest is a user
/// style sheet, as in Safari's settings. Unlike a style put on the page by a script, it reaches frames and the
/// components sites are built from (shadow roots), beats the site's own `!important`, and changes open pages at once.
enum AccessibleStyle {
    /// A style sheet for `css`. Nil for no style. Private API, so also nil where WebKit doesn't have it.
    @MainActor static func sheet(_ css: String) -> NSObject? {
        let make = NSSelectorFromString("initWithSource:forMainFrameOnly:"), alloc = NSSelectorFromString("alloc")
        guard !css.isEmpty, let type = NSClassFromString("_WKUserStyleSheet") as? NSObject.Type,
              type.instancesRespond(to: make), let method = class_getMethodImplementation(type, make),
              let blank = (type as AnyObject).perform(alloc)?.takeUnretainedValue() else { return nil }
        typealias Make = @convention(c) (AnyObject, Selector, NSString, Bool) -> Unmanaged<AnyObject>?
        return unsafeBitCast(method, to: Make.self)(blank, make, css as NSString, false)?.takeRetainedValue() as? NSObject
    }

    /// Swaps Browsa's sheet on a content controller. Extensions keep theirs there too, so only `old` comes off.
    @MainActor static func swap(_ old: NSObject?, for new: NSObject?, on controller: WKUserContentController) {
        let add = NSSelectorFromString("_addUserStyleSheet:"), remove = NSSelectorFromString("_removeUserStyleSheet:")
        let list = NSSelectorFromString("_userStyleSheets")
        guard controller.responds(to: add), controller.responds(to: remove), controller.responds(to: list) else { return }
        let there = controller.perform(list)?.takeUnretainedValue() as? [NSObject] ?? []
        if let old, old !== new, there.contains(where: { $0 === old }) { controller.perform(remove, with: old) }
        if let new, !there.contains(where: { $0 === new }) { controller.perform(add, with: new) }
    }

    @MainActor static func apply(_ look: PageAccessibility, to preferences: WKPreferences) {
        preferences.minimumFontSize = CGFloat(look.smallestText)
        preferences.tabFocusesLinks = look.tabReachesLinks
    }

    /// GIFs and other moving images, on this page and the ones it goes to. Private API, so only where it answers.
    /// Browsa's own WebKit stops them; Apple's in macOS 26 takes the call and plays on.
    @MainActor static func moveImages(_ on: Bool, in view: WKWebView) {
        let selector = NSSelectorFromString(on ? "_playAllAnimationsWithCompletionHandler:" : "_pauseAllAnimationsWithCompletionHandler:")
        guard view.responds(to: selector) else { return }
        typealias Call = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
        unsafeBitCast(view.method(for: selector), to: Call.self)(view, selector, {})
    }
}
#endif
