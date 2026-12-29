import Foundation

/// How every page is made easier to read and get around, from Settings › Accessibility.
public struct PageAccessibility: Equatable, Sendable {
    /// No text smaller than this, in points. 0 leaves sites their own sizes.
    public var smallestText: Int
    public var underlinesLinks: Bool
    /// A thick outline around what the keyboard is on.
    public var outlinesFocus: Bool
    /// Tab stops at links as well as fields.
    public var tabReachesLinks: Bool
    /// No animations or moving images.
    public var reducesMotion: Bool

    public init(smallestText: Int = 0, underlinesLinks: Bool = false, outlinesFocus: Bool = false,
                tabReachesLinks: Bool = false, reducesMotion: Bool = false) {
        self.smallestText = smallestText
        self.underlinesLinks = underlinesLinks
        self.outlinesFocus = outlinesFocus
        self.tabReachesLinks = tabReachesLinks
        self.reducesMotion = reducesMotion
    }

    /// The style that goes on every page. Empty when nothing needs one.
    public var css: String {
        var rules: [String] = []
        if underlinesLinks { rules.append("a[href] { text-decoration-line: underline !important; }") }
        if outlinesFocus {
            // Two rings, so one of them stands out on any background.
            rules.append(":focus-visible { outline: 3px solid #0a6cff !important; outline-offset: 2px !important; box-shadow: 0 0 0 2px #fff, 0 0 0 7px #fff !important; }")
        }
        if reducesMotion {
            // Not `none`: scripts that wait for an animation to end would wait for ever.
            rules.append("*, ::before, ::after { animation-duration: .01ms !important; animation-delay: 0s !important; animation-iteration-count: 1 !important; transition-duration: .01ms !important; transition-delay: 0s !important; scroll-behavior: auto !important; }")
        }
        return rules.joined(separator: "\n")
    }
}

/// An engine that can apply `PageAccessibility` to every page, open ones included.
@MainActor
public protocol PageAccessibilityConfigurable: AnyObject {
    var pageAccessibility: PageAccessibility { get set }
}
