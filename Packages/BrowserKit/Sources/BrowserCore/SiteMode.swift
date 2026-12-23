import Foundation

// Desktop or mobile site. WebKit only takes the choice when a page loads, so a page that's open while
// the phone is folded or unfolded has to be loaded again to match the new screen. These are the rules
// for when; `BrowserState+Page.swift` does it.

public enum SiteMode {
    /// Desktop on the inner display, mobile on the outer, unless the site has a choice of its own.
    public static func prefersDesktop(host: String?, choices: [String: Bool], isUnfolded: Bool,
                                      desktopWhenUnfolded: Bool) -> Bool {
        if let host, let choice = choices[host] { return choice }
        return isUnfolded && desktopWhenUnfolded
    }

    /// Whether the page can be loaded again without the user asking. Not when that would lose something.
    public static func mayReload(_ use: PageUse) -> Bool { use == PageUse() }
}

/// What someone is doing with a page that loading it again would interrupt.
public struct PageUse: Equatable, Sendable {
    /// Something typed or ticked that hasn't been sent. Searches don't count.
    public var hasTypedText = false
    /// Sound or video playing. Silent video that plays by itself, as adverts do, doesn't count.
    public var isPlaying = false
    /// The camera or microphone is on.
    public var isInCall = false
    /// The page is the answer to a form, so loading it again would send the form twice.
    public var cameFromAForm = false

    public init(hasTypedText: Bool = false, isPlaying: Bool = false, isInCall: Bool = false, cameFromAForm: Bool = false) {
        self.hasTypedText = hasTypedText
        self.isPlaying = isPlaying
        self.isInCall = isInCall
        self.cameFromAForm = cameFromAForm
    }

    /// Asks the page about typed text and playing media: `{ typed, audible, silent }`. Run it in a content
    /// world of the app's own. It can't see inside frames from other sites, so a focused frame (a card
    /// form, say) counts as typed in.
    static let script = """
        const search = e => e.type === 'search' || e.inputMode === 'search' || e.enterKeyHint === 'search'
          || /^(q|query|search|search_query)$/i.test(e.name || '') || !!e.closest('[role=search], search');
        const shown = e => e.getClientRects().length > 0;
        const changed = e => {
          if (e.tagName === 'SELECT') {
            const options = [...e.options], preset = options.some(o => o.defaultSelected);
            return options.some((o, i) => o.selected !== (preset ? o.defaultSelected : i === 0 && !e.multiple));
          }
          if (e.type === 'checkbox' || e.type === 'radio') return e.checked !== e.defaultChecked;
          if (['hidden', 'button', 'submit', 'reset', 'image', 'range', 'color'].includes(e.type)) return false;
          return e.value !== '' && e.value !== e.defaultValue;
        };
        const focused = document.activeElement;
        const typed = !!focused && (focused.isContentEditable || focused.tagName === 'IFRAME')
          || [...document.querySelectorAll('input, textarea, select')].some(e => shown(e) && !search(e) && changed(e));
        const playing = [...document.querySelectorAll('video, audio')].filter(m => !m.paused && !m.ended);
        const audible = playing.some(m => !m.muted && m.volume > 0);
        return { typed, audible, silent: playing.length > 0 && !audible };
        """
}
