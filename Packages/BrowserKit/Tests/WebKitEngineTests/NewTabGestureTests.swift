#if os(macOS)
import AppKit
import Testing
import BrowserEngine
@testable import WebKitEngine

/// When a link navigation goes to a new tab instead of the page it was asked of.
@Suite struct NewTabGestureTests {
    // WebKit's button mask: left 1, right 2, middle 4.
    @Test func commandClickAndMiddleClickOpenANewTab() {
        #expect(WebKitPage.opensNewTab(kind: .link, flags: .command, buttonNumber: 1, isPopupFirstLoad: false))
        #expect(WebKitPage.opensNewTab(kind: .link, flags: [], buttonNumber: 4, isPopupFirstLoad: false))
    }

    @Test func shiftOrOptionClickPeeks() {
        #expect(WebKitPage.wantsPeek(isLink: true, flags: .shift, buttonNumber: 1))
        #expect(WebKitPage.wantsPeek(isLink: true, flags: .option, buttonNumber: 1))
        #expect(!WebKitPage.wantsPeek(isLink: true, flags: [], buttonNumber: 1))
        #expect(!WebKitPage.wantsPeek(isLink: false, flags: .shift, buttonNumber: 1))
        // These are new tabs.
        #expect(!WebKitPage.wantsPeek(isLink: true, flags: [.shift, .command], buttonNumber: 1))
        #expect(!WebKitPage.wantsPeek(isLink: true, flags: .shift, buttonNumber: 4))
    }

    @Test func aPlainClickStaysInThePage() {
        #expect(!WebKitPage.opensNewTab(kind: .link, flags: [], buttonNumber: 1, isPopupFirstLoad: false))
        #expect(!WebKitPage.opensNewTab(kind: .link, flags: [], buttonNumber: 0, isPopupFirstLoad: false))
        #expect(!WebKitPage.opensNewTab(kind: .other, flags: .command, buttonNumber: 0, isPopupFirstLoad: false))
    }

    /// Right-click › Open Link in New Tab: WebKit makes the popup's web view, then loads the link in
    /// it as a link click with the right button (2). That load is the new tab; sending it to yet
    /// another tab left the popup's tab blank.
    @Test func theRightButtonIsntAMiddleClick() {
        #expect(!WebKitPage.opensNewTab(kind: .link, flags: [], buttonNumber: 2, isPopupFirstLoad: false))
    }

    @Test func aPopupsFirstLoadStaysInThePopup() {
        #expect(!WebKitPage.opensNewTab(kind: .link, flags: [], buttonNumber: 4, isPopupFirstLoad: true))
        #expect(!WebKitPage.opensNewTab(kind: .link, flags: .command, buttonNumber: 0, isPopupFirstLoad: true))
    }
}
#endif
