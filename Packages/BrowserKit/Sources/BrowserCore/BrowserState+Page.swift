#if os(iOS)
import Foundation
import BrowserEngine
import UIKit
import WebKit
import Suggest

extension BrowserState {
    // MARK: Links

    /// Long-press > Open in New Tab. If the link turns out to be a download, the tab closes again.
    func openLinkInNewTab(_ url: URL) {
        let origin = currentTab
        let tab = newTab(url: nil)
        tab.openerID = origin?.id
        let loading = session(for: tab)
        tab.isOpenedByLink = true
        loading.load(url, source: .link)
    }

    /// Long-press > Open in Background: a new today tab right after the opener, loading quietly.
    public func openInBackground(_ url: URL, from opener: BrowserTab?) {
        let space = opener.flatMap { o in spaces.first { $0.allTabs.contains { $0.id == o.id } } } ?? currentSpace
        let tab = BrowserTab(url: url, isPrivate: opener?.isPrivate ?? false)
        // Just after the opener, or after the last link opened from it, as on the Mac.
        selection.placement.place(tab, in: space, at: opener.map { selection.placement.indexForChild(of: $0, in: space) } ?? 0,
                                  opener: opener)
        let loading = session(for: tab)
        tab.isOpenedByLink = true
        loading.load(url, source: .link)
        // Loading made it most-recently-used in the pool; the visible tab must stay ahead of it.
        if let current = currentTab { _ = session(for: current) }
        showToast(String(localized: "Opened in background"))
        scheduleSave()
    }

    public func showToast(_ text: String) {
        toastTask?.cancel()
        toast = text
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: Desktop / mobile sites

    /// Desktop on the inner display, mobile on the outer, unless the site has an override.
    func prefersDesktop(for url: URL?) -> Bool {
        SiteMode.prefersDesktop(host: url.map(URLNormalizer.displayHost), choices: settings.siteDesktopOverrides,
                                isUnfolded: isUnfolded, desktopWhenUnfolded: settings.desktopSitesWhenUnfolded)
    }

    /// Only a phone's open page follows the fold. An iPad window changes size as it's dragged, and
    /// loading the page again each time would be worse than leaving it.
    var pagesFollowTheFold: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// "Request Desktop Site" / "Request Mobile Site": remembered for the site, page reloads.
    public func toggleDesktopSite() {
        guard let tab = currentTab, let url = tab.url else { return }
        let host = URLNormalizer.displayHost(url)
        let wantDesktop = !tab.isDesktopSite
        // Store an override only when it differs from what the posture would pick anyway.
        let natural = isUnfolded && settings.desktopSitesWhenUnfolded
        settings.siteDesktopOverrides[host] = wantDesktop == natural ? nil : wantDesktop
        // reloadFromOrigin re-runs the navigation policy, so the new content mode applies.
        session(for: tab).webView.reloadFromOrigin()
    }

    /// The page menu's Download File, when the page is a file.
    public func downloadFile(in tab: BrowserTab) {
        guard let url = tab.url else { return }
        session(for: tab).download(url)
    }

    // MARK: Video

    public func togglePictureInPicture(_ tab: BrowserTab) { session(for: tab).togglePictureInPicture() }

    // MARK: Certificates the system doesn't trust

    func trusts(_ certificate: ServerCertificate, in tab: BrowserTab) -> Bool {
        settings.trusts(certificate, privateExceptions: tab.isPrivate ? privateCertificateExceptions : [:])
    }

    /// "Visit Anyway" on a certificate error: trusts the certificate the site showed, then loads it again.
    /// A private tab's answer lasts until the last private tab closes, and isn't saved.
    public func visitAnyway(_ tab: BrowserTab) {
        guard let error = tab.loadError, let fingerprint = error.certificateFingerprint,
              let url = error.url, let host = url.host() else { return }
        let site = ServerCertificate.site(host: host, port: url.port)
        if tab.isPrivate {
            privateCertificateExceptions[site] = fingerprint
        } else {
            settings.certificateExceptions[site] = fingerprint
        }
        session(for: tab).load(url)
    }

    // MARK: Zoom

    /// Bigger, smaller or actual size, remembered for the site. A private tab zooms for now only, as
    /// the saved size would record where it had been.
    public func zoomPage(_ step: PageZoom.Step) {
        guard let tab = currentTab, let url = tab.url else { return }
        let zoom = PageZoom.step(from: tab.pageZoom, step)
        if let host = url.host(), !host.isEmpty, !tab.isPrivate {
            setZoom(zoom, for: URLNormalizer.displayHost(url))
        } else {
            session(for: tab).setZoom(zoom)
        }
        showToast(step == .actualSize ? "Actual Size" : "Zoom \(PageZoom.percent(zoom))")
    }

    /// Saves a site's size and shows its open tabs at it.
    public func setZoom(_ zoom: Double, for host: String) {
        PageZoom.remember(zoom, for: host, in: &settings.siteZoom)
        for session in pool.allSessions where !session.tab.isPrivate {
            if session.tab.url.map(URLNormalizer.displayHost) == host { session.setZoom(zoom) }
        }
    }

    // MARK: Layout for one site (iPhone Duo)

    /// The current site's own layout, or nil when it goes with the usual one. True is full width.
    public var siteFullWidth: Bool? {
        guard let tab = currentTab, let url = tab.url else { return nil }
        let host = URLNormalizer.displayHost(url)
        let here = tab.isPrivate ? SiteLayout.fullWidth(for: host, in: privateSiteFullWidth) : nil
        return here ?? SiteLayout.fullWidth(for: host, in: settings.siteFullWidth)
    }

    /// Picks a layout for the current site, remembered until it's changed. In a private tab it lasts until
    /// the private tabs close, as saving it would record where you'd been.
    public func setSiteFullWidth(_ fullWidth: Bool, usually: Bool) {
        guard let tab = currentTab, let url = tab.url, url.host()?.isEmpty == false else { return }
        let host = URLNormalizer.displayHost(url)
        if tab.isPrivate {
            privateSiteFullWidth[host] = fullWidth
        } else {
            SiteLayout.remember(fullWidth, for: host, usually: usually, in: &settings.siteFullWidth)
        }
        showToast(fullWidth ? "Full width for \(host)" : "Side controls for \(host)")
    }

    // MARK: Current page actions

    /// You're back in Browsa: loads the page on screen again if iOS ended it meanwhile.
    public func recoverPageOnScreen() {
        currentTab.flatMap { pool.existingSession(for: $0.id) }?.recoverIfNeeded()
    }

    /// The tab a link opened this one from, while it's still there.
    func opener(of tab: BrowserTab) -> BrowserTab? {
        BackRules.opener(of: tab, in: spaces.flatMap(\.allTabs))
    }

    /// Where Back goes when the tab on screen has nothing further back itself: the tab whose link opened it.
    public var tabToGoBackTo: BrowserTab? {
        currentTab.flatMap { $0.canGoBack ? nil : opener(of: $0) }
    }

    /// Back a page, or from the first page of a tab a link opened, back to the tab it came from. As in Safari,
    /// that closes this one (Reopen Closed Tab brings it back).
    public func goBack() {
        guard let tab = currentTab else { return }
        let page = session(for: tab).webView
        if !page.canGoBack, let opener = tabToGoBackTo {
            select(opener)
            close(tab)
        } else {
            page.goBack()
        }
    }
    public func goForward() { currentTab.map { session(for: $0).webView.goForward() } }
    public func reload() { currentTab.map { session(for: $0).reloadOrLoad() } }
    public func stopLoading() { currentTab.map { session(for: $0).webView.stopLoading() } }

    /// Cmd-F: the system find bar (same one Safari uses), which sits above the keyboard.
    public func findInPage() {
        guard let tab = currentTab, tab.url != nil else { return }
        session(for: tab).webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    /// Cmd-D: toggles the current page in favourites.
    public func toggleFavoriteForCurrentTab() {
        guard let tab = currentTab, let url = tab.url else { return }
        let key = URLNormalizer.key(for: url)
        if let f = favorites.first(where: { URLNormalizer.key(for: $0.url) == key }) { removeFavorite(f) }
        else { addFavorite(url: url, title: tab.displayTitle) }
    }

    public func togglePinned(_ tab: BrowserTab) {
        // Pinned tabs outlive closing; private ones shouldn't.
        guard let space = TabRules.space(containing: tab, in: spaces), TabRules.togglePinned(tab, in: space) else { return }
        scheduleSave()
    }

    /// Call on launch and when returning to the foreground.
    public func archiveStaleTabs(now: Date = .now) {
        let moved = ArchiveRules.archiveStale(in: spaces, archive: &archive, now: now,
                                              afterHours: settings.archiveAfterHours)
        moved.forEach { pool.existingSession(for: $0.id)?.freeze(); pool.remove($0.id) }
        scheduleSave()
    }
}
#endif
