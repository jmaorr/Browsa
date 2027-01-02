import Foundation

/// Links that open another app (zoommtg:, itms-apps:, mailto:) rather than a page, and when a site has to ask first.
/// The Mac's rules (`TabController.openInApp`), for iPhone and iPad.
public enum AppLinks {
    /// A saved "Always Open" lives with the site's other permissions as "open:zoommtg", as on the Mac.
    static let keyPrefix = "open:"

    static func key(_ scheme: String) -> String { keyPrefix + scheme }

    /// The kind of link a saved answer is about ("zoommtg"), or nil when it's about something else, like the camera.
    public static func scheme(ofKey key: String) -> String? {
        key.hasPrefix(keyPrefix) ? String(key.dropFirst(keyPrefix.count)) : nil
    }

    /// An email link, a link typed into the address bar, or a call or message link you tapped: you asked for it.
    /// A page starting a call by itself has to ask, as in Safari.
    static func opensWithoutAsking(scheme: String, isTap: Bool, isTyped: Bool) -> Bool {
        if scheme == "mailto" || isTyped { return true }
        return isTap && ["tel", "facetime", "facetime-audio", "sms"].contains(scheme)
    }

    static func isAppStore(_ scheme: String) -> Bool { ["itms-apps", "itms-appss", "itms", "itmss"].contains(scheme) }

    /// The site showing at an address, or nil for anything that isn't a web page.
    static func site(_ url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url.host()
    }
}

#if os(iOS)
import UIKit
import WebKit

extension TabSession {
    /// Opens another app for a link, asking first unless you've said this site always may.
    func openInApp(_ url: URL, scheme: String, action: WKNavigationAction) {
        let isTap = action.navigationType == .linkActivated
        let isTyped = !isTap && url == typedAddress
        typedAddress = nil
        // A frame inside the page (an ad, an embed) only gets to ask when its link was tapped.
        guard isTap || action.targetFrame?.isMainFrame ?? true else { return }
        Task { [weak self] in
            await self?.askAndOpen(url, scheme: scheme, isTap: isTap, isTyped: isTyped)
            self?.closeIfNothingToShow()
        }
    }

    private func askAndOpen(_ url: URL, scheme: String, isTap: Bool, isTyped: Bool) async {
        // A page you aren't looking at doesn't take you to another app.
        guard let browser, browser.currentTab?.id == tab.id else { return }
        if AppLinks.opensWithoutAsking(scheme: scheme, isTap: isTap, isTyped: isTyped) { return await open(url, scheme) }
        // A link that opened a new tab has no page of its own there: the tab it came from is asking.
        let site = AppLinks.site(webView.url) ?? AppLinks.site(tab.url) ?? AppLinks.site(browser.opener(of: tab)?.url)
        let key = AppLinks.key(scheme)
        switch site.flatMap({ browser.sitePermissions(for: $0, in: tab)[key] }) {
        case true?: return await open(url, scheme)
        case false?: return
        case nil: break
        }
        // After "Not Now", a page that fires its link by itself doesn't ask again in this tab. Tapping the link does.
        let question = "\(site ?? "") \(scheme)"
        guard isTap || !declinedApps.contains(question), !askingApps.contains(question) else { return }
        askingApps.insert(question)
        defer { askingApps.remove(question) }
        let host = site ?? String(localized: "this page")
        let message = AppLinks.isAppStore(scheme) ? String(localized: "Allow \(host) to open the App Store?")
            : String(localized: "Allow \(host) to open another app?")
        switch await browser.ask(.openApp(scheme: scheme, canRemember: site != nil), host: host, message: message, from: tab) {
        case .ok:
            await open(url, scheme)
        case .always:
            if let site { browser.rememberPermission(key, true, for: site, in: tab) }
            await open(url, scheme)
        case .unanswered:
            break
        default:
            declinedApps.insert(question)
        }
    }

    private func open(_ url: URL, _ scheme: String) async {
        if await !UIApplication.shared.open(url) {
            browser?.showToast(String(localized: "No app here opens \(scheme) links"))
        }
    }
}
#endif
