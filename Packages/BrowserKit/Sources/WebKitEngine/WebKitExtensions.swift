#if os(macOS)
import AppKit
import WebKit
import BrowserEngine
import BrowserCore

/// Web extensions run by WebKit's WKWebExtensionController: Safari extensions inside the user's
/// apps, and unpacked folders (store installs and ones the user picked).
///
/// Extensions get the permissions they ask for: the user saw them on the add sheet, or, for
/// Safari extensions, when they installed the app. Per-site prompts come later.
@available(macOS 15.4, *)
@MainActor
final class WebKitExtensions: NSObject, WKWebExtensionControllerDelegate {
    let controller: WKWebExtensionController = {
        // An extension's background has no window, so WebKit treats its process as inactive and can
        // pause it mid-task. Extension web views are never paused (see also startKeepAlive).
        let configuration = WKWebExtensionController.Configuration.default()
        configuration.webViewConfiguration?.preferences.inactiveSchedulingPolicy = .none
        // The same user agent as tabs: a background whose user agent differs from the pages' can be
        // stopped for good by WebKit (found by Search).
        configuration.webViewConfiguration?.applicationNameForUserAgent = SafariUserAgent.applicationName
        return WKWebExtensionController(configuration: configuration)
    }()
    weak var host: (any EngineExtensionHost)?
    private(set) var loaded: [EngineExtension] = []
    private(set) var contexts: [String: WKWebExtensionContext] = [:]
    private var windows: [UUID: ExtensionWindow] = [:]
    /// Where the popup of the button being clicked should appear.
    private weak var popupAnchor: NSView?

    nonisolated static let extensionPoint = "com.apple.Safari.web-extension"

    /// Catalog ids ("chrome:<id>") by WebKit's uniqueIdentifier, which is the bare Chrome id for
    /// extensions on chrome-extension:// addresses (see ExtensionAddress).
    private var catalogIDs: [String: String] = [:]
    /// What each extension's own manifest asks for, by catalog id; not Browsa's prepared copy, which adds
    /// nativeMessaging for its bridges. `holds` answers from it, and what may start an app on the Mac, route
    /// traffic or hear what's playing goes by that.
    var declared: [String: DeclaredPermissions] = [:]
    /// The question about each extension that's open or waiting, and when one was last answered No (`ask`).
    var asking: [String: Task<Bool, Never>] = [:]
    var refused: [String: Date] = [:]
    /// The extension being shown its list of tabs, only while WebKit writes that list.
    var listing: WKWebExtensionContext?
    private(set) var pressed: [String: Date] = [:]

    override init() {
        // Chrome's address for extension pages, so WebKit accepts chrome-extension:// in match patterns
        // and serves extensions there (ExtensionAddress).
        WKWebExtension.MatchPattern.registerCustomURLScheme(ExtensionAddress.chromeScheme)
        super.init()
        controller.delegate = self
        ExtensionNativeHosts.onVerdict = { [weak self] id, name, trusted in
            self?.host?.extensionAppAnswered(extensionID: id, app: name, trusted: trusted)
        }
    }

    /// The catalog id for a context: what the rest of Browsa knows the extension by.
    /// Each loaded extension's `externally_connectable` patterns, by its runtime id (ExtensionExternal).
    var externalListings: [String: [String]] {
        var found: [String: [String]] = [:]
        for context in contexts.values {
            let listed = context.webExtension.manifest["externally_connectable"] as? [String: Any]
            if let patterns = listed?["matches"] as? [String], !patterns.isEmpty { found[context.uniqueIdentifier] = patterns }
        }
        return found
    }

    func catalogID(for context: WKWebExtensionContext) -> String {
        catalogIDs[context.uniqueIdentifier] ?? context.uniqueIdentifier
    }

    // MARK: Finding and loading

    /// Safari web extension bundles inside the apps in /Applications and ~/Applications.
    nonisolated static func installedBundles() -> (found: [URL], problems: [String]) {
        let fm = FileManager.default
        var found: [URL] = [], problems: [String] = []
        let roots = [URL(fileURLWithPath: "/Applications"),
                     fm.homeDirectoryForCurrentUser.appending(path: "Applications")]
        for root in roots {
            let apps: [URL]
            do {
                apps = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            } catch {
                if root.path() != roots[1].path() { problems.append("can't list \(root.path()): \(error.localizedDescription)") }
                continue
            }
            for app in apps {
                let plugins = app.appending(path: "Contents/PlugIns")
                for appex in (try? fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? []
                where appex.pathExtension == "appex" {
                    let info = Bundle(url: appex)?.infoDictionary?["NSExtension"] as? [String: Any]
                    if info?["NSExtensionPointIdentifier"] as? String == extensionPoint { found.append(appex) }
                }
            }
        }
        return (found, problems)
    }

    /// Where each extension loaded from a folder came from, by catalog id: an update has another folder.
    private var sources: [String: URL] = [:]

    /// The load that's going on, for the next to wait for.
    private var loading: Task<Void, Never>?

    func loadInstalled(folders: [ExtensionFolder] = [], includeApps: Bool = true) async -> [String] {
        // One at a time: a reload while the last one is still copying would copy into the same folders.
        let before = loading
        let task = Task { [weak self] in
            await before?.value
            return await self?.load(folders: folders, includeApps: includeApps) ?? []
        }
        loading = Task { _ = await task.value }
        return await task.value
    }

    /// Finding extensions and copying their files happens away from the main thread, as it took a tenth of a second
    /// of every launch there.
    private func load(folders: [ExtensionFolder], includeApps: Bool) async -> [String] {
        async let installed = Task.detached { includeApps ? Self.installedBundles() : ([], []) }.value
        // What was removed or updated meanwhile, a load still going on included. The rest keep running:
        // WebKit tells an extension loaded again that it was just installed, so each one opened its
        // welcome page whenever another was added.
        for (id, source) in sources where !folders.contains(where: { $0.id == id && $0.url == source }) { unload(id) }
        // Decided before the copies below are made: an extension an earlier build prepared keeps its old address
        // (ExtensionAddress).
        let missing = folders.filter { contexts[$0.id] == nil }
        let identities = Dictionary(missing.map { ($0.id, ExtensionAddress.identity(for: $0.id)) }, uniquingKeysWith: { a, _ in a })
        let root = AppFolders.support.appending(path: "Extensions (WebKit)")
        let copies = await withTaskGroup(of: (String, Result<URL, any Error>).self) { group in
            // Each folder once, whatever the list says: two copies at once into one folder would break it.
            var seen: Set<String> = []
            for folder in missing where seen.insert(folder.id).inserted {
                group.addTask { (folder.id, Result { try ExtensionCompat.prepare(folder.url, id: folder.id, in: root) }) }
            }
            var made: [String: Result<URL, any Error>] = [:]
            for await (id, copy) in group { made[id] = copy }
            return made
        }
        var (bundles, problems) = await installed
        // Unpacked extensions: Browsa's store installs and folders the user picked.
        for folder in folders {
            let id = folder.id
            guard contexts[id] == nil, let copy = copies[id], let identity = identities[id] else { continue }
            do {
                declared[id] = DeclaredPermissions(folder: folder.url)
                // Chrome extensions run from a copy with Browsa's compat script in front of the background.
                let url = try copy.get()
                let ext = try await WKWebExtension(resourceBaseURL: url)
                let context = WKWebExtensionContext(for: ext)
                context.uniqueIdentifier = identity.uniqueIdentifier
                catalogIDs[identity.uniqueIdentifier] = id
                // The same address every launch, so restored tabs showing the extension's pages still work.
                context.baseURL = identity.baseURL
                context.isInspectable = true
                context.hasAccessToPrivateData = WebKitExtensionsPrivacy.isAllowed(id)
                grant(context, id: id)
                try controller.load(context)
                contexts[id] = context
                sources[id] = folder.url
                startKeepAlive(context, folder: url)
                loaded.append(describe(ext, context: context, id: id))
                problems += (ext.errors + context.errors).map { "\(id): \($0.localizedDescription)" }
            } catch {
                problems.append("\(id): \(error)")
            }
        }
        // A Safari-app extension is skipped when the same extension came from a store or folder: the
        // Safari copy expects to reach its desktop app, which Browsa can't connect it to.
        let unpackedNames = Set(loaded.filter { sources[$0.id] != nil }.map { Self.comparableName($0.name) })
        for ext in loaded where sources[ext.id] == nil && unpackedNames.contains(Self.comparableName(ext.name)) { unload(ext.id) }
        for url in bundles {
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, contexts[id] == nil else { continue }
            do {
                let ext = try await WKWebExtension(appExtensionBundle: bundle)
                if unpackedNames.contains(Self.comparableName(ext.displayName ?? "")) {
                    engineLog.info("extension: skipped the Safari copy of \(ext.displayName ?? id, privacy: .public); the store version is in use")
                    continue
                }
                let context = WKWebExtensionContext(for: ext)
                context.uniqueIdentifier = id
                declared[id] = DeclaredPermissions(manifest: ext.manifest)
                // Without a fixed address WebKit picks a new one each launch, sees the change and
                // deletes the extension's local storage and IndexedDB, so its settings and sign-ins go.
                context.baseURL = ExtensionAddress.legacyBaseURL(for: id)
                context.isInspectable = true
                context.hasAccessToPrivateData = WebKitExtensionsPrivacy.isAllowed(id)
                grant(context, id: id)
                try controller.load(context)
                contexts[id] = context
                loaded.append(describe(ext, context: context, id: id))
                problems += (ext.errors + context.errors).map { "\(id): \($0.localizedDescription)" }
                engineLog.info("extension loaded: \(id, privacy: .public)")
            } catch {
                problems.append("\(id): \(error.localizedDescription)")
            }
        }
        // In the list's order, whichever was loaded last.
        let order = Dictionary(folders.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        loaded = loaded.enumerated().sorted { (order[$0.element.id] ?? .max, $0.offset) < (order[$1.element.id] ?? .max, $1.offset) }.map(\.element)
        for p in problems { engineLog.error("extension: \(p, privacy: .public)") }
        // Tabs that were open before the extensions arrived.
        if let any = contexts.values.first {
            for window in currentWindows() {
                controller.didOpenWindow(window)
                window.tabs(for: any).forEach(controller.didOpenTab)
            }
        }
        if let focused = currentWindows().first { controller.didFocusWindow(focused) }
        return problems
    }

    /// The toolbar and Settings entry for a loaded extension, with its side panel page if it has one.
    /// "1Password – Password Manager" and "1Password" compare equal: the name up to any dash or colon.
    static func comparableName(_ name: String) -> String {
        let head = name.split(whereSeparator: { "–—-:|".contains($0) }).first.map(String.init) ?? name
        return head.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// An extension page named in its manifest, under its base URL. The name may carry a query or a
    /// fragment (Raindrop's popup is "index.html?action"), which appending it as a path would escape
    /// into a file that doesn't exist.
    nonisolated static func page(_ name: String, in base: URL) -> URL? {
        let relative = name.hasPrefix("/") ? String(name.dropFirst()) : name
        return URL(string: relative, relativeTo: base)?.absoluteURL
    }

    private func describe(_ ext: WKWebExtension, context: WKWebExtensionContext, id: String) -> EngineExtension {
        let icon = ext.icon(for: CGSize(width: 32, height: 32))?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let manifest = ext.manifest
        let panelPath = (((manifest["side_panel"] as? [String: Any])?["default_path"] as? String)
            ?? ((manifest["sidebar_action"] as? [String: Any])?["default_panel"] as? String))
            // A placeholder for a panel the extension has switched off (Bitwarden's sidepanel-disabled.html).
            .flatMap { $0.lowercased().contains("disabled") ? nil : $0 }
        let panelURL = panelPath.flatMap { Self.page($0, in: context.baseURL) }
        return EngineExtension(id: id, name: ext.displayName ?? id, version: ext.version ?? "",
                               icon: icon, hasAction: context.action(for: nil) != nil, panelURL: panelURL,
                               optionsURL: context.optionsPageURL)
    }

    #if DEBUG
    /// Debug checks: each loaded extension's popup page, and its manifest.
    func debugPopups() -> [(id: String, name: String, popup: URL?, manifest: [String: Any], errors: [String])] {
        contexts.map { id, context in
            let m = context.webExtension.manifest
            let action = (m["action"] as? [String: Any]) ?? (m["browser_action"] as? [String: Any])
            let popup = (action?["default_popup"] as? String).flatMap { Self.page($0, in: context.baseURL) }
            let errors = (context.webExtension.errors + context.errors).map { "\($0.localizedDescription) \((($0 as NSError).userInfo[NSDebugDescriptionErrorKey] as? String) ?? "")" }
            return (id, context.webExtension.displayName ?? id, popup, m, errors)
        }
    }
    #endif

    /// Hidden pages keeping backgrounds awake, by extension id.
    private var keepAlives: [String: WKWebView] = [:]
    private var keepAliveTimers: [String: Timer] = [:]
    private var keepAliveLastPing: [String: Date] = [:]

    /// WebKit runs all of an extension's web content in one process and pauses that process once none of
    /// its pages are in use. A service worker isn't a web view, so `inactiveSchedulingPolicy` doesn't
    /// cover it: 1Password's background froze for minutes after sign-in with the popup closed. A hidden
    /// extension page that's never paused keeps the process running. It also pings the background every
    /// 20 s, since WebKit unloads a background that gets no events (dropping its sync socket). A worker
    /// stopped that way never runs again on its own, so the page itself pings every 5 s for its first
    /// minute (ExtensionCompat): Proton Pass's background logged "started" and was then gone before
    /// its 10 s heartbeat.
    private func startKeepAlive(_ context: WKWebExtensionContext, folder: URL) {
        let id = context.uniqueIdentifier
        guard FileManager.default.fileExists(atPath: folder.appending(path: ExtensionCompat.keepAlivePage).path(percentEncoded: false)),
              let configuration = context.webViewConfiguration else { return }
        configuration.preferences.inactiveSchedulingPolicy = .none
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: context.baseURL.appending(path: ExtensionCompat.keepAlivePage)))
        keepAlives[id] = web
        keepAliveLastPing[id] = Date()
        keepAliveTimers[id]?.invalidate()
        keepAliveTimers[id] = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self, weak web] _ in
            MainActor.assumeIsolated {
                guard let self, let web else { return }
                // A slow answer means the extension's process was paused.
                let sent = Date()
                let gap = sent.timeIntervalSince(self.keepAliveLastPing[id] ?? sent)
                self.keepAliveLastPing[id] = sent
                web.evaluateJavaScript("typeof ping === 'function' ? ping() : 0") { _, error in
                    let took = Date().timeIntervalSince(sent)
                    #if DEBUG
                    if took > 2 || gap > 30 || error != nil {
                        print("[ext] keep-alive \(id): answered after \(String(format: "%.1f", took)) s, \(String(format: "%.0f", gap)) s since last\(error.map { ", error \($0.localizedDescription)" } ?? "")")
                    }
                    #endif
                }
            }
        }
        #if DEBUG
        print("[ext] keep-alive page started for \(id)")
        #endif
    }

    /// The keep-alive page's ping, without waiting for the timer: wakes the background now. A popup
    /// opened on a cold background talks to a worker that is only just starting (Proton Pass's
    /// activation then times out, and its in-page fill never asks it anything).
    private func pokeKeepAlive(_ extensionID: String) {
        guard let id = contexts[extensionID]?.uniqueIdentifier else { return }
        keepAlives[id]?.evaluateJavaScript("typeof ping === 'function' ? ping() : 0") { _, _ in }
    }

    /// Every website: what an extension asking for <all_urls> is given. Not <all_urls> itself: with
    /// chrome-extension:// registered, WebKit counts other extensions' pages in it, and one extension's
    /// content scripts (Grammarly's, say) would run inside another's popup. Chrome never allows that.
    /// The compat script answers permissions.contains(<all_urls>) from this (as Search does, see
    /// ExtensionAddress).
    static let everyWebsite = try? WKWebExtension.MatchPattern(string: "*://*/*")

    /// What the extension may do, and which sites it may do it on (ExtensionAccess).
    func grant(_ context: WKWebExtensionContext, id: String) {
        let ext = context.webExtension
        for p in ext.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: p) }
        // What it may ask for later, only once you've said yes to it.
        let allowed = ExtensionGrants.of(id)
        for p in ext.optionalPermissions where !ext.requestedPermissions.contains(p) {
            context.setPermissionStatus(allowed.contains(p.rawValue) ? .grantedExplicitly : .unknown, for: p)
        }
        context.grantedPermissionMatchPatterns = [:]
        for site in allowedSites(id, context) { context.setPermissionStatus(.grantedExplicitly, for: site) }
        guard ExtensionAccess.mode(id) == .everySite else {
            for (host, until) in ExtensionAccess.sites(id) { allow(host, until: until, in: context) }
            return
        }
        for m in ext.allRequestedMatchPatterns where !Self.reachesExtensionPages(m) && !m.matchesAllURLs {
            context.setPermissionStatus(.grantedExplicitly, for: m)
        }
        // Every website only for an extension that asks for it (<all_urls>, or *://*/*). One that lists
        // a few sites gets those sites, as in Chrome, so `browsa.fetch` can't reach the rest.
        if Self.asksForEveryWebsite(ext), let every = Self.everyWebsite {
            context.setPermissionStatus(.grantedExplicitly, for: every)
        }
    }

    private func allow(_ host: String, until: Date, in context: WKWebExtensionContext) {
        guard let pattern = try? WKWebExtension.MatchPattern(string: "*://\(host)/*") else { return }
        context.setPermissionStatus(.grantedExplicitly, for: pattern, expirationDate: until)
    }

    func applySiteAccess(_ catalogID: String) {
        guard let context = contexts[catalogID] else { return }
        grant(context, id: catalogID)
    }

    /// Its button was clicked on a page: an extension that only sees sites you click it on may see this one until
    /// tomorrow. True if that's new, so the page needs loading again for the extension's scripts to be in it.
    private func allowClickedSite(_ id: String, _ context: WKWebExtensionContext, page: WebKitPage?) -> Bool {
        guard let page, let url = page.webView.url else { return false }
        return allowClickedSite(id, context, url: url, isPrivate: page.profile == .ephemeral)
    }

    func allowClickedSite(_ id: String, _ context: WKWebExtensionContext, url: URL, isPrivate: Bool) -> Bool {
        guard ExtensionAccess.mode(id) == .whenClicked, url.scheme == "http" || url.scheme == "https",
              let host = url.host(), !context.hasAccess(to: url),
              context.webExtension.allRequestedMatchPatterns.contains(where: { $0.matches(url) }) else { return false }
        let until = Date.now.addingTimeInterval(24 * 3600)
        // Not kept for a private page: the list would say you were there.
        if !isPrivate { ExtensionAccess.allow(id, host: host, until: until) }
        allow(host, until: until, in: context)
        return true
    }

    /// Whether the manifest asks for every website: <all_urls>, or a pattern for any host on http(s).
    static func asksForEveryWebsite(_ ext: WKWebExtension) -> Bool {
        ext.allRequestedMatchPatterns.contains { m in
            m.matchesAllURLs || m.matchesAllHosts
        }
    }

    /// A pattern naming extension pages (another extension's, or all of them). Never granted, as in
    /// Chrome; an extension's own pages are its own without asking.
    static func reachesExtensionPages(_ pattern: WKWebExtension.MatchPattern) -> Bool {
        ExtensionAddress.schemes.contains(pattern.scheme?.lowercased() ?? "")
    }

    func unloadAll() {
        ExtensionNativeHosts.stopAll()
        ExtensionTabAudio.stop()
        // Whatever set a proxy is going: traffic goes direct until it's loaded and sets one again.
        ExtensionProxy.release()
        for c in contexts.values { ExtensionOffscreen.close(for: c); try? controller.unload(c) }
        contexts = [:]
        sources = [:]
        declared = [:]
        loaded = []
    }

    /// One extension, with the others left running.
    func unload(_ catalogID: String) {
        guard let context = contexts.removeValue(forKey: catalogID) else { return }
        ExtensionNativeHosts.stopAll(for: catalogID)
        ExtensionTabAudio.stop(for: catalogID)
        declared[catalogID] = nil
        ExtensionProxy.release(catalogID)
        ExtensionOffscreen.close(for: context)
        keepAliveTimers.removeValue(forKey: context.uniqueIdentifier)?.invalidate()
        keepAlives[context.uniqueIdentifier] = nil
        keepAliveLastPing[context.uniqueIdentifier] = nil
        try? controller.unload(context)
        sources[catalogID] = nil
        loaded.removeAll { $0.id == catalogID }
    }

    /// The extension was removed: added again, it starts afresh on Chrome's address.
    func usesLegacyAddress(_ catalogID: String) -> Bool { ExtensionAddress.usesLegacyAddress(catalogID) }

    /// Onto Chrome's address (ExtensionAddress.moveToChromeAddress). Everything is unloaded first; the
    /// app loads them again.
    func moveToChromeAddress(_ catalogID: String) {
        unloadAll()
        ExtensionAddress.moveToChromeAddress(catalogID)
    }

    func forget(_ catalogID: String) {
        ExtensionAddress.forget(catalogID)
        WebKitExtensionsPrivacy.set(catalogID, allowed: false)
        ExtensionAccess.forget(catalogID)
        ExtensionGrants.set(catalogID, [])
        ExtensionProxy.release(catalogID)
    }

    /// Lets an extension into private windows, or keeps it out, as its switch in the Library says.
    func applyPrivateAccess(_ catalogID: String) {
        contexts[catalogID]?.hasAccessToPrivateData = WebKitExtensionsPrivacy.isAllowed(catalogID)
        ExtensionProxy.privateAccessChanged(catalogID, allowed: WebKitExtensionsPrivacy.isAllowed(catalogID))
    }

    // MARK: Actions

    func actionState(extensionID: String, for page: WebKitPage?) -> EngineActionState? {
        guard let context = contexts[extensionID], let action = context.action(for: page) else { return nil }
        let icon = action.icon(for: CGSize(width: 16, height: 16))?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        return EngineActionState(label: action.label, badgeText: action.badgeText, hasUnreadBadge: action.hasUnreadBadgeText,
                                 isEnabled: action.isEnabled, icon: icon)
    }

    func performAction(extensionID: String, for page: WebKitPage?, anchor: NSView?) {
        guard let context = contexts[extensionID] else { return }
        pressed[extensionID] = Date()
        // The button opens the side panel when the extension asked for that
        // (chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: true })), or when it has a side
        // panel and no popup: in Chrome those extensions open their panel from the button, but some do it
        // from script WebKit doesn't run the same way (ChatGPT), so the button did nothing.
        let manifest = context.webExtension.manifest
        let hasPanel = (manifest["side_panel"] as? [String: Any])?["default_path"] != nil
            || (manifest["sidebar_action"] as? [String: Any])?["default_panel"] != nil
        let hasPopup = context.action(for: page)?.presentsPopup ?? false
        if ExtensionBridges.opensPanelOnAction(extensionID) || (hasPanel && !hasPopup),
           host?.showExtensionPanel(extensionID: extensionID, url: ExtensionBridges.panelPages[extensionID]) == true { return }
        // A second click on the button closes the popup it opened.
        if hasPopup, ExtensionPopup.shared.dismissesOnToggle(context.uniqueIdentifier) { return }
        pokeKeepAlive(extensionID)
        popupAnchor = anchor
        let isNew = allowClickedSite(extensionID, context, page: page)
        context.performAction(for: page)
        if isNew, let page { page.delegate?.page(page, wasSharedWithExtension: context.webExtension.displayName ?? extensionID) }
    }

    /// Extension pages (popups aside) only load in web views made from their extension's configuration.
    func configuration(for url: URL) -> WKWebViewConfiguration? {
        guard ExtensionAddress.isExtensionPage(url) else { return nil }
        return contexts.values.first { $0.baseURL.scheme == url.scheme && $0.baseURL.host() == url.host() }?.webViewConfiguration
    }

    // MARK: Tabs and windows

    /// The window in front, as extensions see it.
    func frontWindow() -> ExtensionWindow? { host?.extensionWindows.first.map { window($0.id) } }

    func window(_ id: UUID) -> ExtensionWindow {
        if let w = windows[id] { return w }
        let w = ExtensionWindow(id: id, extensions: self)
        windows[id] = w
        return w
    }

    func currentWindows() -> [ExtensionWindow] {
        let infos = host?.extensionWindows ?? []
        windows = windows.filter { id, _ in infos.contains { $0.id == id } }
        return infos.map { window($0.id) }
    }

    func info(for id: UUID) -> EngineWindowInfo? { host?.extensionWindows.first { $0.id == id } }

    func windowInfo(containing page: WebKitPage) -> EngineWindowInfo? {
        host?.extensionWindows.first { $0.pages.contains { $0 === page } }
    }

    func pageOpened(_ page: WebKitPage) { if !contexts.isEmpty { controller.didOpenTab(page) } }
    func pageClosed(_ page: WebKitPage) { if !contexts.isEmpty { controller.didCloseTab(page, windowIsClosing: false) } }

    func pageActivated(_ page: WebKitPage) {
        guard !contexts.isEmpty else { return }
        if let info = windowInfo(containing: page) { controller.didFocusWindow(window(info.id)) }
        controller.didActivateTab(page, previousActiveTab: nil)
    }

    func pageChanged(_ page: WebKitPage) {
        guard !contexts.isEmpty else { return }
        controller.didChangeTabProperties([.URL, .title, .loading], for: page)
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        currentWindows()
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        currentWindows().first
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let windowID = (configuration.window as? ExtensionWindow)?.id
        let page = host?.openExtensionTab(url: configuration.url, windowID: windowID, active: configuration.shouldBeActive)
        completionHandler(page as? WebKitPage, nil)
    }

    /// Browsa has no extension popup windows: a new window's tabs open as tabs in the window in use.
    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        let windowID = host?.extensionWindows.first?.id
        for url in configuration.tabURLs {
            _ = host?.openExtensionTab(url: url, windowID: windowID, active: true)
        }
        completionHandler(currentWindows().first, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        Task {
            let yes = (try? await ask(extensionContext, permissions: Set(permissions.map(\.rawValue)), sites: [], gesture: true)) ?? false
            completionHandler(yes ? permissions : [], nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        // Never a yes: the sites an extension may see are granted when it loads, and WebKit asks this for any tab an
        // extension only lists, so a yes let one with nothing but `tabs` read every page. A list of tabs (no `tab` here)
        // shows their titles and addresses while this answer runs, and no longer (`shouldBypassPermissions` below).
        // With a tab it may be about to run a script or take a picture, so nothing is shown; the compat script takes
        // tabs.get from the list instead.
        if tab == nil, extensionContext.hasPermission(.tabs) { listing = extensionContext }
        completionHandler([], nil)
        listing = nil
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        Task {
            let yes = (try? await ask(extensionContext, permissions: [], sites: Set(matchPatterns.map(\.string)), gesture: true)) ?? false
            completionHandler(yes ? matchPatterns : [], nil)
        }
    }

    // Native messaging. WebKit only routes it to the handler inside an extension's own app, and
    // refuses it for extensions in a third-party browser, so there's nothing to forward to yet.
    // Browsa plugins will message the app itself here (host "app.browsa", see PluginRequest).

    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any, toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        #if DEBUG
        // The compat diagnostics (BROWSA_EXT_DIAGNOSTICS) log through native messaging to "browsa.log".
        if applicationIdentifier == "browsa.log" {
            print("[ext-log] \(Date().timeIntervalSince1970) \((message as? [String: Any])?["line"] ?? message)")
            replyHandler(nil, nil)
            return
        }
        #endif
        if applicationIdentifier == ExtensionOffscreen.applicationIdentifier {
            ExtensionOffscreen.handle(message, for: extensionContext, reply: replyHandler)
            return
        }
        if applicationIdentifier == ExtensionOffscreen.clipboardIdentifier {
            ExtensionOffscreen.writeClipboard(message, for: extensionContext, reply: replyHandler)
            return
        }
        if applicationIdentifier == ExtensionFetch.bridgeName {
            // Only for sites the extension has been given access to, as Chrome sends cookies only there,
            // and with the cookies of the profile the extension is working in: the focused window's tab.
            // Private windows send none. (Native messages come from the extension's own background and
            // pages, never content scripts.)
            guard let store = fetchCookieStore(for: extensionContext) else {
                replyHandler(nil, NSError(domain: "Browsa.Fetch", code: 3,
                                          userInfo: [NSLocalizedDescriptionKey: "Signed-in requests aren't made from private windows"]))
                return
            }
            ExtensionFetch.handle(message as? [String: Any] ?? [:], store: store,
                                  hasAccess: { [weak extensionContext] in extensionContext?.hasAccess(to: $0) ?? false },
                                  reply: replyHandler)
            return
        }
        if applicationIdentifier == ExtensionAuth.bridgeName {
            let id = catalogID(for: extensionContext)
            ExtensionAuth.handle(message as? [String: Any] ?? [:], storeID: id.hasPrefix("chrome:") ? String(id.dropFirst(7)) : nil,
                                 host: host, reply: replyHandler)
            return
        }
        if applicationIdentifier == Self.permissionsBridge { return handlePermissions(message, for: extensionContext, reply: replyHandler) }
        if let name = applicationIdentifier, ExtensionBridges.names.contains(name) {
            if let needed = ExtensionBridges.permission[name], !holds(needed, catalogID(for: extensionContext)) {
                return replyHandler(nil, ExtensionBridges.error("This extension doesn't have the \(needed) permission"))
            }
            ExtensionBridges.handle(name, message: message, extensionID: catalogID(for: extensionContext),
                                    displayName: extensionContext.webExtension.displayName ?? "An extension",
                                    baseURL: extensionContext.baseURL, host: host, reply: replyHandler)
            return
        }
        if applicationIdentifier == ExtensionProxy.bridgeName {
            // chrome.proxy (Proton VPN): real proxying via the website data stores' proxyConfigurations.
            // Only for an extension whose own manifest asks for `proxy`: every extension can send
            // native messages here, and a proxy sees every page you load.
            let id = catalogID(for: extensionContext)
            guard holds("proxy", id) else {
                replyHandler(nil, NSError(domain: "Browsa.Proxy", code: 7,
                                          userInfo: [NSLocalizedDescriptionKey: "This extension doesn't have the proxy permission"]))
                return
            }
            ExtensionProxy.handle(message as? [String: Any] ?? [:], from: id,
                                  allowedInPrivate: WebKitExtensionsPrivacy.isAllowed(id), reply: replyHandler)
            return
        }
        // Anything else: an app on this Mac registered as a Chrome native messaging host.
        let id = catalogID(for: extensionContext)
        guard let name = applicationIdentifier, let origin = nativeOrigin(for: id) else {
            replyHandler(nil, Self.noNativeMessaging(applicationIdentifier))
            return
        }
        ExtensionNativeHosts.send(message, to: name, origin: origin, extensionID: id, reply: replyHandler)
    }

    /// The cookies `browsa.fetch` uses: those of the profile the focused window's tab is in (a Space's own
    /// profile, say). Nil in a private window, which has no logins to lend.
    private func fetchCookieStore(for context: WKWebExtensionContext) -> WKHTTPCookieStore? {
        let window = currentWindows().first
        if window?.isPrivate(for: context) == true { return nil }
        guard let page = window?.activeTab(for: context) as? WebKitPage else { return WKWebsiteDataStore.default().httpCookieStore }
        let store = page.webView.configuration.websiteDataStore
        return store.isPersistent ? store.httpCookieStore : nil
    }

    /// The origin a native messaging host is told, for an extension that may start one: a Chrome Web
    /// Store extension whose own manifest asks for nativeMessaging.
    private func nativeOrigin(for catalogID: String) -> String? {
        guard holds("nativeMessaging", catalogID) else { return nil }
        return ExtensionAddress.chromeOrigin(for: catalogID)
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        // Browsa's own names, answered in-process: no helper app is started.
        if port.applicationIdentifier == ExtensionWebSocket.portName {
            ExtensionWebSocket.accept(port, for: extensionContext)
            completionHandler(nil)
            return
        }
        let id = catalogID(for: extensionContext)
        if port.applicationIdentifier == ExtensionTabAudio.portName {
            if let refusal = tabAudioRefusal(id, uniqueID: extensionContext.uniqueIdentifier) {
                completionHandler(ExtensionBridges.error(refusal))
                return
            }
            let pages = (host?.extensionWindows ?? []).flatMap(\.pages).compactMap { ($0 as? WebKitPage)?.webView }
            ExtensionTabAudio.accept(port, extensionID: id, pages: pages)
            completionHandler(nil)
            return
        }
        guard let origin = nativeOrigin(for: id) else {
            completionHandler(Self.noNativeMessaging(port.applicationIdentifier))
            return
        }
        do {
            try ExtensionNativeHosts.connect(port, origin: origin, extensionID: id)
            completionHandler(nil)
        } catch {
            engineLog.info("extension: \(id, privacy: .public) couldn't reach \(port.applicationIdentifier ?? "", privacy: .public): \(error.localizedDescription, privacy: .public)")
            completionHandler(error)
        }
    }

    /// Why an extension may not listen to what's playing, or nil if it may.
    private func tabAudioRefusal(_ id: String, uniqueID: String) -> String? {
        guard holds("tabCapture", id) else { return "This extension doesn't have the tabCapture permission" }
        let justPressed = pressed[id].map { Date().timeIntervalSince($0) < 60 } ?? false
        guard justPressed || ExtensionPopup.shared.isShowing(uniqueID) else {
            return "The extension has not been invoked for the current page"
        }
        // All of Browsa's sound comes together, a private window's with it.
        let privateSound = (host?.extensionWindows ?? []).contains { $0.isPrivate && $0.pages.contains { $0.state.isPlayingAudio } }
        if privateSound, !WebKitExtensionsPrivacy.isAllowed(id) { return "A private window is playing sound" }
        return nil
    }

    private static func noNativeMessaging(_ name: String?) -> NSError {
        NSError(domain: "Browsa.Extensions", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Browsa can't reach the app \(name ?? "") from an extension yet."])
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        host?.extensionActionsDidChange()
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let anchor = popupAnchor ?? NSApp.keyWindow?.contentView else {
            completionHandler(nil)
            return
        }
        // Browsa's own popover, with a view from the extension's configuration (ExtensionPopup): from
        // WebKit's, some extensions' messages never reach their background (Bitwarden spun for ever).
        // WebKit's popup page only tells which page it is.
        let manifest = context.webExtension.manifest
        let declared = ((manifest["action"] as? [String: Any]) ?? (manifest["browser_action"] as? [String: Any]))?["default_popup"] as? String
        if let url = action.popupWebView?.url ?? declared.flatMap({ Self.page($0, in: context.baseURL) }) {
            action.closePopup()
            ExtensionPopup.shared.show(url, for: context, from: anchor, host: host, extensions: self)
        } else if let popover = action.popupPopover {
            popover.behavior = .transient
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
        completionHandler(nil)
    }
}

/// Which sites each extension may see, by catalog id. One with nothing kept was added before Browsa asked, and
/// keeps every site it had.
enum ExtensionAccess {
    static let key = "extensions.siteAccess", sitesKey = "extensions.clickedSites"

    static func mode(_ id: String) -> ExtensionSiteAccess {
        ((UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[id]).flatMap(ExtensionSiteAccess.init(rawValue:)) ?? .everySite
    }

    static func set(_ id: String, _ mode: ExtensionSiteAccess) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        all[id] = mode.rawValue
        UserDefaults.standard.set(all, forKey: key)
    }

    /// Sites it was clicked on within the last day.
    static func sites(_ id: String, now: Date = .now) -> [String: Date] {
        ((UserDefaults.standard.dictionary(forKey: sitesKey) as? [String: [String: Date]])?[id] ?? [:]).filter { $0.value > now }
    }

    static func allow(_ id: String, host: String, until: Date) {
        var all = UserDefaults.standard.dictionary(forKey: sitesKey) as? [String: [String: Date]] ?? [:]
        all[id] = sites(id).merging([host: until]) { $1 }
        UserDefaults.standard.set(all, forKey: sitesKey)
    }

    static func forget(_ id: String) {
        for k in [key, sitesKey] {
            var all = UserDefaults.standard.dictionary(forKey: k) ?? [:]
            all[id] = nil
            UserDefaults.standard.set(all, forKey: k)
        }
    }
}

/// Which extensions may run in private windows, by catalog id. None until you allow one, as in Chrome:
/// an extension there could read what you do in private and keep it.
enum WebKitExtensionsPrivacy {
    static let key = "extensions.allowedInPrivate"
    static func isAllowed(_ id: String) -> Bool { (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id) }
    static func set(_ id: String, allowed: Bool) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if allowed { ids.insert(id) } else { ids.remove(id) }
        UserDefaults.standard.set(ids.sorted(), forKey: key)
    }
}

/// A Browsa window, for extensions.
@available(macOS 15.4, *)
@MainActor
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    let id: UUID
    private weak var extensions: WebKitExtensions?

    init(id: UUID, extensions: WebKitExtensions) {
        self.id = id
        self.extensions = extensions
    }

    private var info: EngineWindowInfo? { extensions?.info(for: id) }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        info?.pages.compactMap { $0 as? WebKitPage } ?? []
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { info?.activePage as? WebKitPage }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { info?.isPrivate ?? false }
    func frame(for context: WKWebExtensionContext) -> CGRect { info?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { NSScreen.main?.frame ?? .null }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        extensions?.host?.focusExtensionWindow(id)
        completionHandler(nil)
    }
}

/// A Browsa tab, for extensions: its page.
@available(macOS 15.4, *)
extension WebKitPage: WKWebExtensionTab {
    private var extensions: WebKitExtensions? { engine?.webExtensions }
    private var windowInfo: EngineWindowInfo? { extensions?.windowInfo(containing: self) }

    public func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        guard let info = windowInfo else { return nil }
        return extensions?.window(info.id)
    }

    public func indexInWindow(for context: WKWebExtensionContext) -> Int {
        windowInfo?.pages.firstIndex { $0 === self } ?? 0
    }

    public func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    public func title(for context: WKWebExtensionContext) -> String? { webView.title }
    public func url(for context: WKWebExtensionContext) -> URL? { webView.url }
    public func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !webView.isLoading }
    /// Whether an extension without this site may still see the tab's title and address.
    public func shouldBypassPermissions(for context: WKWebExtensionContext) -> Bool {
        guard extensions?.listing === context else { return false }
        return windowInfo?.isPrivate != true || context.hasAccessToPrivateData
    }
    public func isSelected(for context: WKWebExtensionContext) -> Bool { windowInfo?.activePage === self }
    public func zoomFactor(for context: WKWebExtensionContext) -> Double { webView.pageZoom }

    public func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        extensions?.host?.activateExtensionTab(self)
        completionHandler(nil)
    }

    public func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    public func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        extensions?.host?.closeExtensionTab(self)
        completionHandler(nil)
    }
}
#endif
