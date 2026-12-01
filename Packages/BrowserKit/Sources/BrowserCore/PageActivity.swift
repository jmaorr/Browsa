import Foundation

/// Told about what pages do, for Browsa Sync's navigation sends (`SyncWiring.SyncCoordinator` conforms).
///
/// The state owners (`BrowserState` on iOS, the Mac's `Library`) hold one weakly. It is nil unless this device is
/// signed in to Sync, so with Sync off each hook costs one nil check and nothing else.
@MainActor
public protocol PageActivityObserver: AnyObject {
    /// The user started a navigation in this tab on this device: clicked a link, sent a form, went back or
    /// forward, reloaded, or typed or picked an address. A tab showing a page that came from another device
    /// sends its address again only after this.
    func userStartedNavigation(tabID: UUID)

    /// The tab's main-frame address changed: a navigation committed, or the page changed its own address (the
    /// history API). Called often; the observer waits for the address to settle.
    func pageAddressChanged(tab: BrowserTab)

    /// The app started loading an address that came from another device into the tab's live page (it had been
    /// waiting while the old page was on screen).
    func remoteLoadStarted(tabID: UUID)

    /// The tab's page finished loading.
    func pageFinishedLoading(tabID: UUID)

    /// The user touched the tab's page (a click, a tap or a key press in it).
    func userInteracted(tabID: UUID)

    /// The tab closed; forget anything waiting for it.
    func tabClosed(tabID: UUID)
}
