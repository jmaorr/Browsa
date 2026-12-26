// The program inside every app made with File › Install Page as App… One window on one website, with
// its own Dock icon, sign-ins and place in ⌘-Tab.
//
// It's built once, ships inside Browsa (Contents/Helpers/BrowsaWebApp), and is copied into each app
// that's installed. What makes them different is their Info.plist, written by Mac/Sources/WebApps:
//   BrowsaWebAppURL      where it opens
//   BrowsaWebAppSite     links to other sites than this one open in the browser
//   BrowsaWebAppBrowser  the browser's bundle ID
// To try it without making an app: BrowsaWebApp --url https://example.com
import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let host = WebAppHost()
app.delegate = host
app.run()

@MainActor
final class WebAppHost: NSObject, NSApplicationDelegate {
    let name: String
    let start: URL
    let site: String
    let browserID: String?
    private var main: WebWindow?
    private var others: [WebWindow] = []

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let arguments = CommandLine.arguments
        let argument = arguments.firstIndex(of: "--url").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        start = URL(string: argument ?? info["BrowsaWebAppURL"] as? String ?? "") ?? URL(string: "about:blank")!
        site = info["BrowsaWebAppSite"] as? String ?? start.host()?.lowercased() ?? ""
        name = info["CFBundleName"] as? String ?? start.host() ?? "Web App"
        browserID = info["BrowsaWebAppBrowser"] as? String
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        openMain()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if main?.isVisible != true { openMain() }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func openMain() {
        if let main { main.makeKeyAndOrderFront(nil); return }
        let window = WebWindow(host: self, configuration: WebWindow.configuration(), size: NSSize(width: 1100, height: 760))
        // Where you left it last time.
        if !window.setFrameUsingName("main") { window.center() }
        window.setFrameAutosaveName("main")
        window.web.load(URLRequest(url: start))
        window.makeKeyAndOrderFront(nil)
        main = window
    }

    func opened(_ window: WebWindow) { others.append(window) }

    func closed(_ window: WebWindow) {
        if window === main { main = nil }
        others.removeAll { $0 === window }
    }

    /// Part of this app: the site itself and anything under it.
    func isOwn(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return true }
        guard let host = url.host()?.lowercased() else { return true }
        return host == site || host.hasSuffix("." + site)
    }

    /// Another site's link: in the browser the app came from, or the default one if that's gone.
    func openInBrowser(_ url: URL) {
        if let browserID, let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browserID) {
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func goHome(_ sender: Any?) {
        openMain()
        main?.web.load(URLRequest(url: start))
    }

    @objc func openPageInBrowser(_ sender: Any?) {
        if let url = (NSApp.keyWindow as? WebWindow)?.web.url { openInBrowser(url) }
    }

    @objc func copyLink(_ sender: Any?) {
        guard let url = (NSApp.keyWindow as? WebWindow)?.web.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    private func makeMenu() -> NSMenu {
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = target
            return item
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            return holder
        }
        let windows = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.windowsMenu = windows.submenu
        let bar = NSMenu()
        for entry in [
            menu(name, [
                item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
                .separator(),
                item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            menu("File", [
                item("Copy Link", #selector(copyLink(_:)), "c", [.command, .shift], target: self),
                item("Open in Browser", #selector(openPageInBrowser(_:)), "o", [.command, .shift], target: self),
                .separator(),
                item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
                item("Print…", #selector(WebWindow.printPage(_:)), "p"),
            ]),
            menu("Edit", [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", [.command, .shift]),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift]),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ]),
            menu("View", [
                item("Reload", #selector(WebWindow.reloadPage(_:)), "r"),
                .separator(),
                item("Actual Size", #selector(WebWindow.actualSize(_:)), "0"),
                item("Zoom In", #selector(WebWindow.zoomIn(_:)), "+"),
                item("Zoom Out", #selector(WebWindow.zoomOut(_:)), "-"),
                .separator(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            menu("History", [
                item("Back", #selector(WebWindow.back(_:)), "["),
                item("Forward", #selector(WebWindow.forward(_:)), "]"),
                item("Home", #selector(goHome(_:)), "h", [.command, .shift], target: self),
            ]),
            windows,
        ] { bar.addItem(entry) }
        return bar
    }
}

/// A window with one page. The title bar takes the page's own colour.
final class WebWindow: NSWindow, NSWindowDelegate {
    let web: WKWebView
    private unowned let host: WebAppHost
    private var watches: [NSKeyValueObservation] = []
    private let backButton = NSButton()

    static func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // Sites that look for a known browser find Safari, whose engine this is.
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        configuration.preferences.isElementFullscreenEnabled = true
        return configuration
    }

    init(host: WebAppHost, configuration: WKWebViewConfiguration, size: NSSize) {
        self.host = host
        web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titlebarAppearsTransparent = true
        tabbingMode = .disallowed
        minSize = NSSize(width: 360, height: 280)
        title = host.name
        delegate = self
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        contentView = web
        addBackButton()
        watches = [
            web.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateTitle() } },
            web.observe(\.themeColor, options: [.initial, .new]) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateColor() } },
            web.observe(\.underPageBackgroundColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.updateColor() } },
            web.observe(\.canGoBack, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.backButton.isHidden = self?.web.canGoBack != true }
            },
        ]
        makeFirstResponder(web)
    }

    private func addBackButton() {
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
        backButton.isBordered = false
        backButton.target = self
        backButton.action = #selector(back(_:))
        backButton.toolTip = "Back (⌘[)"
        backButton.frame = NSRect(x: 0, y: 0, width: 30, height: 28)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = backButton
        accessory.layoutAttribute = .leading
        addTitlebarAccessoryViewController(accessory)
    }

    private func updateTitle() {
        let page = web.title ?? ""
        title = page.isEmpty ? host.name : page
    }

    private func updateColor() {
        guard let color = (web.themeColor ?? web.underPageBackgroundColor)?.usingColorSpace(.sRGB) else { return }
        backgroundColor = color
        let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        // The title and buttons have to read on it.
        appearance = NSAppearance(named: light < 0.5 ? .darkAqua : .aqua)
        // The page itself keeps following the Mac's own light or dark look.
        web.appearance = NSApp.effectiveAppearance
    }

    func windowWillClose(_ notification: Notification) {
        watches = []
        web.stopLoading()
        contentView = nil
        host.closed(self)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(back(_:)): web.canGoBack
        case #selector(forward(_:)): web.canGoForward
        default: super.validateMenuItem(item)
        }
    }

    @objc func back(_ sender: Any?) { web.goBack() }
    @objc func forward(_ sender: Any?) { web.goForward() }
    @objc func reloadPage(_ sender: Any?) { if web.url == nil { web.load(URLRequest(url: host.start)) } else { web.reload() } }
    @objc func actualSize(_ sender: Any?) { web.pageZoom = 1 }
    @objc func zoomIn(_ sender: Any?) { web.pageZoom = min(3, web.pageZoom * 1.1) }
    @objc func zoomOut(_ sender: Any?) { web.pageZoom = max(0.5, web.pageZoom / 1.1) }
    @objc func printPage(_ sender: Any?) {
        let operation = web.printOperation(with: .shared)
        operation.view?.frame = web.bounds
        operation.runModal(for: self, delegate: nil, didRun: nil, contextInfo: nil)
    }
}

extension WebWindow: WKNavigationDelegate, WKDownloadDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .allow }
        if action.shouldPerformDownload { return .download }
        let scheme = url.scheme?.lowercased() ?? ""
        guard ["http", "https", "about", "blob", "data", "file", "javascript"].contains(scheme) else {
            // mailto: and the like, and only when you clicked one: a page can't open other apps by itself.
            if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
            return .cancel
        }
        // Only a link you clicked leaves for the browser. A sign-in that passes through another site on
        // its way back (a redirect, a form) has to stay, or you could never sign in.
        if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false,
           !host.isOwn(url) || action.modifierFlags.contains(.command) {
            host.openInBrowser(url)
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        // Never outside Downloads, whatever name the site gives.
        let file = (suggestedFilename as NSString).lastPathComponent
        let base = (file as NSString).deletingPathExtension, ext = (file as NSString).pathExtension
        var url = folder.appending(path: file)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return url
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let problem = error as NSError
        // Cancelled, or handed to the browser or a download: nothing went wrong.
        guard problem.code != NSURLErrorCancelled, !(problem.domain == "WebKitErrorDomain" && problem.code == 102) else { return }
        let alert = NSAlert()
        alert.messageText = "\(host.name) couldn’t open the page."
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Cancel")
        let failed = (problem.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? host.start
        alert.beginSheetModal(for: self) { [weak self] answer in
            if answer == .alertFirstButtonReturn { self?.web.load(URLRequest(url: failed)) }
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
}

extension WebWindow: WKUIDelegate {
    /// A new window: a link to another site goes to the browser; a pop-up (a sign-in, usually) or the
    /// site's own page gets a window here, which the page that opened it can still talk to.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let isPopup = windowFeatures.width != nil || windowFeatures.height != nil
        if !isPopup, let url = action.request.url, !host.isOwn(url), url.scheme?.hasPrefix("http") == true {
            host.openInBrowser(url)
            return nil
        }
        let size = NSSize(width: windowFeatures.width?.doubleValue ?? 900, height: windowFeatures.height?.doubleValue ?? 680)
        let window = WebWindow(host: host, configuration: configuration, size: size)
        window.center()
        window.makeKeyAndOrderFront(nil)
        host.opened(window)
        return window.web
    }

    func webViewDidClose(_ webView: WKWebView) { close() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, from: frame, cancels: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, from: frame) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        return await ask(prompt, from: frame, field: field) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    private func ask(_ message: String, from frame: WKFrameInfo, field: NSView? = nil, cancels: Bool = true) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        if cancels { alert.addButton(withTitle: "Cancel") }
        return await alert.beginSheetModal(for: self)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: self) == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
                 type: WKMediaCaptureType) async -> WKPermissionDecision { .prompt }
}
