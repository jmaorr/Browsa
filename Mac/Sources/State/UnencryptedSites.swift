import AppKit
import BrowserCore
import BrowserEngine

// Every address is tried encrypted first. When a site has no HTTPS, a tab shows a page asking whether to open it
// anyway (PageArea's ErrorPage), and a window without one (Peek, little windows, sign-in popups) asks in a sheet.

extension Library {
    func httpsPolicy(for url: URL, isPrivate: Bool) -> HTTPSPolicy {
        // Routers and printers rarely have HTTPS, and what you send them stays on your network.
        guard asksBeforeHTTP, let host = url.host(), !LocalNetwork.contains(host: host) else { return .prefer }
        return (isPrivate ? privateUnencryptedSites : unencryptedSites).contains(Self.unencryptedKey(host)) ? .asWritten : .require
    }

    func allowUnencrypted(_ url: URL, isPrivate: Bool) {
        guard let host = url.host() else { return }
        if isPrivate { privateUnencryptedSites.insert(Self.unencryptedKey(host)) } else { unencryptedSites.insert(Self.unencryptedKey(host)) }
    }

    /// "example.com" and "www.example.com" are one site to whoever answered.
    private static func unencryptedKey(_ host: String) -> String {
        let host = host.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Asks in a sheet over the page's window, for a page that has no room for an error page.
    func askAboutUnencrypted(_ error: NSError, in page: any EnginePage, isPrivate: Bool) {
        let problem = LoadError(url: error.userInfo[NSURLErrorFailingURLErrorKey] as? URL, error: error)
        guard problem.kind == .unencrypted, let url = problem.url, let window = page.view.window else { return }
        let alert = NSAlert()
        alert.messageText = problem.title
        alert.informativeText = problem.detail
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Continue"))
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard let self, answer == .alertSecondButtonReturn else { return }
            allowUnencrypted(url, isPrivate: isPrivate)
            page.load(url)
        }
    }
}
