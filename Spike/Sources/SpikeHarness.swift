import AppKit
import WebKit
import WebKitEngine
import ApplicationServices
import SwiftUI
import BrowserCore
import BrowserEngine
import Extensibility

/// SpikeBrowsa: the real Browsa Mac UI over mock data, with a control channel so Claude can drive
/// it precisely. Compiled only into the SpikeBrowsa target (the `SPIKE` flag); Browsa never sees it.
///
/// - Its own bundle ID (`com.orriginal.browsa.spike`), so its sandbox container, defaults, history
///   and website data are separate from the daily driver's.
/// - Mock dev servers on 47940–47943 that Radar lists and that serve real pages.
/// - Seeded Notes and a scripted agent that calls Browsa's real MCP tools.
/// - The control channel on `127.0.0.1:47930`; see `Spike/README.md` and `tools/spikectl`.
@MainActor
enum SpikeHarness {
    static let controlPort = UInt16((Bundle.main.object(forInfoDictionaryKey: "SpikeControlPort") as? NSNumber)?.intValue ?? 47930)

    private static var servers: [Int: SpikeHTTPServer] = [:]
    private static var control: SpikeHTTPServer?
    /// The theme editor on its own, and what the space looked like before a test changed it.
    private static var themeWindow: NSWindow?
    private static var themeBefore: (Double?, [ThemePoint]?, Double?)?
    private weak static var delegate: AppDelegate?
    private static let defaults = UserDefaults.standard

    /// Before the library loads: honour a reset, swap in mock data, skip the intro.
    static func willMakeLibrary() {
        crashQuietly()
        let env = ProcessInfo.processInfo.environment
        if defaults.bool(forKey: "spikeResetOnLaunch") || env["SPIKE_RESET"] == "1" {
            if let id = Bundle.main.bundleIdentifier { defaults.removePersistentDomain(forName: id) }
            try? FileManager.default.removeItem(at: Library.defaultSnapshotURL().deletingLastPathComponent())
            try? FileManager.default.removeItem(at: HistoryStore.defaultFileURL())
        }
        RadarSample.servers = SpikeMocks.servers
        if env["SPIKE_WELCOME"] != "1" { Preferences.hasSeenWelcome = true }
        if defaults.object(forKey: "agentsEnabled") == nil { defaults.set(true, forKey: "agentsEnabled") }
    }

    /// A crash here is often the thing being looked for, many times over. It ends the app with the reason on stderr, and
    /// without macOS's "quit unexpectedly" window or a crash report.
    private static func crashQuietly() {
        NSSetUncaughtExceptionHandler { e in
            FileHandle.standardError.write(Data("SPIKE CRASHED \(e.name.rawValue): \(e.reason ?? "")\n\(e.callStackSymbols.joined(separator: "\n"))\n".utf8))
            _exit(3)
        }
        for number in [SIGABRT, SIGTRAP, SIGSEGV, SIGBUS, SIGILL] { signal(number) { _exit(128 + $0) } }
    }

    static func start(delegate: AppDelegate) {
        self.delegate = delegate
        for s in SpikeMocks.servers where s.isUp { startMock(s.port) }
        SpikeInput.watchMenus()
        let control = SpikeHTTPServer(port: controlPort) { request in
            // Driving the app must never take the screen from whatever you are using. If a click or
            // a focused field makes SpikeBrowsa active, hand activation straight back.
            let before = NSWorkspace.shared.frontmostApplication
            let wasActive = NSApp.isActive
            let response = await route(request)
            let wantsFront = request.path == "/do" && request.json["action"] as? String == "front"
            if !wasActive, !wantsFront {
                try? await Task.sleep(for: .milliseconds(120))
                if NSApp.isActive, let before, before.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    before.activate()
                }
            }
            return response
        }
        control.start()
        self.control = control
        NSLog("SpikeBrowsa: control channel on http://127.0.0.1:\(controlPort)")

        Task {
            let library = delegate.library
            while library.windows.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            fakeRestarts(library)
            if !defaults.bool(forKey: "spikeSeeded") {
                seed(library)
                defaults.set(true, forKey: "spikeSeeded")
            }
            try? await Task.sleep(for: .seconds(2))
            _ = await runScenario("history", delay: 0)
        }
    }

    private static func startMock(_ port: Int) {
        guard servers[port] == nil else { return }
        let server = SpikeHTTPServer(port: UInt16(port)) { request in
            if request.path == "/favicon.ico" { return HTTPResponse(status: 404, body: "") }
            return .html(SpikeMocks.page(port: port, path: request.path))
        }
        server.start()
        servers[port] = server
    }

    private static func stopMock(_ port: Int) {
        servers.removeValue(forKey: port)?.stop()
    }

    /// Restart takes a moment and then the server is back, as a dev script would be.
    private static func fakeRestarts(_ library: Library) {
        RadarStore.shared.restartHandler = { [weak library] s in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.6))
                guard let library else { return }
                startMock(s.port)
                withAnimation(Motion.spring) { RadarStore.shared.set(port: s.port, up: true, in: library) }
            }
        }
    }

    /// First launch (and after a reset): tabs on the mock servers, notes on their pages.
    private static func seed(_ library: Library) {
        for note in SpikeMocks.notes() { _ = library.margin.add(note) }
        let spaces = library.regularSpaces
        let personal = spaces[0]
        _ = library.insertTab(url: SpikeMocks.url(47943), in: personal, source: .link)
        _ = library.insertTab(url: SpikeMocks.url(47941), in: personal, source: .link)
        let shop = library.insertTab(url: SpikeMocks.url(47940, "/checkout"), in: personal, source: .link)
        if spaces.count > 1 {
            _ = library.insertTab(url: SpikeMocks.url(47940, "/cart"), in: spaces[1], source: .link)
        }
        if let window = library.activeWindow {
            window.selectSpace(personal)
            window.select(shop)
        }
        library.scheduleSave()
    }

    // MARK: Agents

    /// Runs a scripted agent session through Browsa's real MCP toolbox.
    static func runScenario(_ name: String, delay: Double) async -> [String: Any] {
        guard let library = delegate?.library else { return ["ok": false, "error": "Not ready"] }
        guard let (agent, steps) = SpikeMocks.scenario(name) else { return ["ok": false, "error": "No scenario \(name)"] }
        var results: [[String: Any]] = []
        for step in steps {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            results.append(await callTool(step.tool, args: step.args, agent: agent, library: library))
        }
        return ["ok": true, "agent": agent, "results": results]
    }

    static func callTool(_ tool: String, args: [String: Any], agent: String, library: Library) async -> [String: Any] {
        let toolbox = library.agents.toolbox
        let session = "spike-" + agent
        let initialize: [String: Any] = ["jsonrpc": "2.0", "id": 0, "method": "initialize",
                                         "params": ["protocolVersion": AgentToolbox.protocolVersion, "capabilities": [:] as [String: Any],
                                                    "clientInfo": ["name": agent, "version": "mock"]]]
        _ = await toolbox.handle(try! JSONSerialization.data(withJSONObject: initialize), session: session)
        let call: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": args]]
        guard let reply = await toolbox.handle(try! JSONSerialization.data(withJSONObject: call), session: session),
              let json = try? JSONSerialization.jsonObject(with: reply) as? [String: Any] else { return ["tool": tool, "reply": NSNull()] }
        // Screenshots come back as base64; keep the reply small.
        var result = json["result"] as? [String: Any] ?? json
        if var content = result["content"] as? [[String: Any]] {
            for i in content.indices where content[i]["data"] != nil { content[i]["data"] = "<\((content[i]["data"] as? String)?.count ?? 0) chars>" }
            result["content"] = content
        }
        return ["tool": tool, "result": result]
    }

    // MARK: Control channel

    private static func route(_ r: SpikeHTTPServer.Request) async -> HTTPResponse {
        // Pages can reach localhost, but always send an Origin; the CLI doesn't.
        if let origin = r.headers["origin"], !origin.hasPrefix("http://127.0.0.1"), !origin.hasPrefix("http://localhost:\(controlPort)") {
            return .error("Forbidden", status: 403)
        }
        guard let delegate, let library = Optional(delegate.library) else { return .error("Not ready", status: 503) }
        let j = r.json
        func num(_ k: String) -> Double? { (j[k] as? NSNumber)?.doubleValue ?? r.query[k].flatMap(Double.init) }
        func str(_ k: String) -> String? { j[k] as? String ?? r.query[k] }
        let mods = SpikeInput.flags(j["mods"] as? [String] ?? (str("mods")?.split(separator: ",").map(String.init) ?? []))

        switch (r.method, r.path) {
        case ("GET", "/"), ("GET", "/health"):
            return .json(["ok": true, "app": "SpikeBrowsa", "routes": routes])
        case ("GET", "/state"):
            return .json(state(library))
        case ("GET", "/window"):
            return .json(windowInfo() ?? ["error": "No window"])
        case ("GET", "/tree"):
            SpikeInput.debugAttributes = r.query["debug"] == "1"
            return .json(SpikeInput.tree(maxDepth: Int(num("depth") ?? 40)))
        case ("GET", "/find"), ("POST", "/find"):
            let found = SpikeInput.find(str("text") ?? "", role: str("role"))
            return .json(found.prefix(30).map { f in
                ["label": SpikeInput.label(f.element) ?? "",
                 "role": SpikeInput.role(f.element) ?? "",
                 "frame": [Int(f.frame.minX), Int(f.frame.minY), Int(f.frame.width), Int(f.frame.height)]] as [String: Any]
            })
        case ("POST", "/click"):
            guard let x = num("x"), let y = num("y") else { return .error("Give x and y in window points") }
            await SpikeInput.click(x: x, y: y, count: Int(num("count") ?? 1), right: j["right"] as? Bool ?? false, flags: mods)
            return .ok
        case ("POST", "/press"):
            guard let text = str("text") else { return .error("Give text: a label, title or identifier") }
            let found = SpikeInput.find(text, role: str("role"))
            let index = Int(num("index") ?? 0)
            guard found.indices.contains(index) else { return .error("Nothing matches \"\(text)\" (\(found.count) found)", status: 404) }
            let how = await SpikeInput.press(found[index])
            let f = found[index].frame
            return .json(["ok": true, "how": how, "matches": found.count, "frame": [Int(f.minX), Int(f.minY), Int(f.width), Int(f.height)]])
        case ("POST", "/hover"):
            guard let x = num("x"), let y = num("y") else { return .error("Give x and y") }
            SpikeInput.hover(x: x, y: y)
            return .ok
        case ("POST", "/drag"):
            guard let from = j["from"] as? [Double], let to = j["to"] as? [Double], from.count == 2, to.count == 2 else {
                return .error("Give from: [x, y] and to: [x, y]")
            }
            await SpikeInput.drag(from: (from[0], from[1]), to: (to[0], to[1]), steps: Int(num("steps") ?? 12), flags: mods)
            return .ok
        case ("POST", "/scroll"):
            guard let x = num("x"), let y = num("y") else { return .error("Give x and y") }
            SpikeInput.scroll(x: x, y: y, dx: num("dx") ?? 0, dy: num("dy") ?? 0)
            return .ok
        case ("POST", "/type"):
            guard let text = str("text") else { return .error("Give text") }
            await SpikeInput.type(text)
            return .ok
        case ("POST", "/key"):
            guard let key = str("key") else { return .error("Give key, like \"k\", \"return\", \"escape\", \"left\"") }
            SpikeInput.key(key, flags: mods)
            return .ok
        case ("POST", "/do"):
            return await perform(str("action") ?? "", j, library: library)
        case ("POST", "/agent/run"):
            let name = str("scenario") ?? "fix-notes"
            let delay = num("delay") ?? 1.2
            if j["wait"] as? Bool == false {
                Task { _ = await runScenario(name, delay: delay) }
                return .json(["ok": true, "started": name])
            }
            return .json(await runScenario(name, delay: delay))
        case ("POST", "/agent/call"):
            guard let tool = str("tool") else { return .error("Give tool, and args") }
            return .json(await callTool(tool, args: j["args"] as? [String: Any] ?? [:], agent: str("agent") ?? "Claude Code", library: library))
        case ("POST", "/reset"):
            defaults.set(true, forKey: "spikeResetOnLaunch")
            defaults.synchronize()
            Task { try? await Task.sleep(for: .milliseconds(200)); exit(0) }
            return .json(["ok": true, "note": "Quitting; the next launch starts from fresh mock data"])
        default:
            return .error("No route \(r.method) \(r.path)", status: 404)
        }
    }

    private static let routes = [
        "GET /state", "GET /window", "GET /tree?depth=", "GET /find?text=&role=",
        "POST /click {x,y,count?,right?,mods?}", "POST /press {text,role?,index?}", "POST /hover {x,y}",
        "POST /drag {from,to,steps?}", "POST /scroll {x,y,dy,dx?}", "POST /type {text}", "POST /key {key,mods?}",
        "POST /do {action,…}", "POST /agent/run {scenario,delay?,wait?}", "POST /agent/call {tool,args,agent?}", "POST /reset",
    ]

    /// App-level actions that would be fiddly to click: layout, appearance, window size.
    private static func perform(_ action: String, _ j: [String: Any], library: Library) async -> HTTPResponse {
        guard let browser = library.activeWindow else { return .error("No window", status: 503) }
        switch action {
        case "welcomeFocus":
            // {"stop":"spaces"} opens that card as if hovered; {} lets go.
            WelcomeDebug.shared.focus = (j["stop"] as? String).flatMap(WelcomeStop.init(rawValue:))
        case "welcomeSpaceKey":
            // {"n":2}: ⌃2 as the Spaces card's shortcut monitor would receive it.
            WelcomeInput.shared.send(.space((j["n"] as? Int ?? 1) - 1))
        case "welcomeShortcut":
            // {"key":"t"} or {"key":"k"}: ⌘T / ⌘K as the welcome page catches them.
            WelcomeInput.shared.send(.shortcut(j["key"] as? String == "k" ? .commands : .newTab))
        case "importScan":
            // Reads (never lands) what each browser here would import, as counts.
            var out: [[String: Any]] = []
            for src in BrowserImport.detect() {
                var row: [String: Any] = ["id": src.id, "profiles": src.profiles.map(\.name)]
                do {
                    let d = try await BrowserImport.read(src, options: ImportOptions())
                    row["bookmarks"] = d.bookmarks.count; row["bar"] = d.bar.count; row["history"] = d.history.count
                    row["spaces"] = d.spaces.map { ["pinned": $0.pinned.count, "open": $0.open.count] }
                } catch { row["error"] = error.localizedDescription }
                out.append(row)
            }
            return .json(["sources": out])
        case "welcomeImportSheet":
            // {"source":"Safari"}: picks that browser and opens Configure.
            let m = WelcomeImport.shared
            if m.sources.isEmpty { m.scan() }
            if let name = j["source"] as? String, let src = m.sources.first(where: { $0.name == name }) { m.pick(src) }
            m.showingSheet = j["open"] as? Bool ?? true
        case "welcomeAct":
            // {"stop":"importing","choice":"Arc"}: a card's main action, as if clicked.
            if let st = (j["stop"] as? String).flatMap(WelcomeStop.init(rawValue:)) {
                WelcomeDebug.shared.act = (st, j["choice"] as? String, UUID())
            }
        case "welcomeComplete":
            if let s = (j["stop"] as? String).flatMap(WelcomeStop.init(rawValue:)) { WelcomeProgress.shared.complete(s) }
        case "welcome":
            // {"intro":true,"reset":true}: open the welcome tab, optionally clearing its progress first.
            if j["reset"] as? Bool == true { WelcomeProgress.shared.reset() }
            browser.openWelcome(playingIntro: j["intro"] as? Bool ?? true)
        case "zap":
            // Starts picking on the page in front, as the menu does. {"back":true} empties that site's zaps instead.
            if j["back"] as? Bool == true {
                guard let url = browser.currentTab?.url, let page = browser.currentController?.page,
                      var boost = BoostStore.shared.boostOrNew(for: url) else { return .error("No page") }
                boost.zaps = []
                BoostStore.shared.save(boost)
                await BoostStore.shared.preview(boost, on: page)
            } else { ZapPicker.zapOnCurrentPage(in: browser) }
        case "newWindow":
            library.openWindow()
        case "closeEmptyWindows":
            // Every window without a tab of its own in any Space, but always leaving one.
            for w in library.windows where library.windows.count > 1 && library.spaces.allSatisfy({ w.listedToday(in: $0).isEmpty }) {
                w.nsWindow?.close()
            }
            return .json(["windows": library.windows.count])
        case "pull":
            // {"by":300}: pulls the page down with two fingers on the trackpad.
            await SpikeInput.pull(x: j["x"] as? Double ?? 900, y: j["y"] as? Double ?? 400, by: j["by"] as? Double ?? 300)
        case "bar":
            // {"at":"floating"}: where the address bar goes. {"docked":false} hides the sidebar.
            if let p = (j["at"] as? String).flatMap(AddressBarPlacement.init(rawValue:)) { browser.addressBarPlacement = p }
            if let d = j["docked"] as? Bool { browser.isSidebarDocked = d }
            if let c = j["compact"] as? Bool { browser.tabDensity = c ? .compact : .comfortable }
            return .json(["compact": browser.tabDensity == .compact, "at": browser.addressBarPlacement.rawValue, "docked": browser.isSidebarDocked])
        case "external":
            // {"url":"…"}: a link as if clicked in another app.
            guard let u = (j["url"] as? String).flatMap(URL.init(string:)) else { return .error("Give url") }
            NSApp.delegate?.application?(NSApp, open: [u])
            return .json(["space": (library.activeWindow ?? browser).currentSpace.name, "littleWindows": library.littleWindows.count,
                          "tab": browser.currentTab?.url?.absoluteString ?? ""])
        case "routes":
            // {"set":[["meet.google.com","Work"]]}: Space Routing's custom rules, and turns it on. The last is a Space, "current" or "little".
            if let rows = j["set"] as? [[String]] {
                for rule in SpaceRouter.shared.rules { SpaceRouter.shared.remove(rule.id) }
                for r in rows {
                    SpaceRouter.shared.add(pattern: r[0], to: r[1] == "little" ? .littleWindow : r[1] == "current" ? .currentSpace
                        : .space(library.regularSpaces.first { $0.name == r[1] }?.id ?? UUID()))
                }
            }
            // {"arc":"{\"rules\":…}"}: lands Arc's routes file as an import does, with no spaces beside it.
            if let arc = j["arc"] as? String {
                let r = await library.land(ImportedData(routes: ArcRoute.read(Data(arc.utf8))), from: ImportSource(id: "arc", name: "Arc", kind: .safari, profiles: []),
                                           options: ImportOptions(importBookmarks: false, history: false))
                return .json(["new": r.routes, "on": SpaceRouter.shared.isEnabled, "sets": SpaceRouter.shared.sets.count,
                              "routes": SpaceRouter.shared.rules.map { "\($0.pattern) \($0.destination)" }])
            }
            return .json(["routes": SpaceRouter.shared.rules.map { "\($0.pattern) \($0.destination)" }])
        case "emailLink":
            // {"link":"mailto:…"}: the page it would open, for every website.
            guard let l = (j["link"] as? String).flatMap(URL.init(string:)) else { return .error("Give link") }
            return .json(["pages": EmailLinks.Site.allCases.map { $0.compose(l)?.absoluteString ?? "" }])
        case "glance":
            // {"url":"…"} opens a Peek; {} closes it.
            if let u = (j["url"] as? String).flatMap(URL.init(string:)) { browser.openGlance(u, isPrivate: false) } else { browser.closeGlance() }
        case "closeWindow":
            // Only one with nothing open in it, so it can't take anyone's tabs along.
            guard browser.currentTab == nil else { return .error("The window in front has a tab open") }
            browser.nsWindow?.close()
        case "appearance":
            // {"dark":true}, or {} for the Mac's own.
            NSApp.appearance = (j["dark"] as? Bool).map { NSAppearance(named: $0 ? .darkAqua : .aqua)! }
        case "newTab":
            browser.newTab(url: (j["url"] as? String).flatMap(URL.init(string:)))
        case "theme":
            // {"mix":"268,0.9;24,0.8","shade":0.3} sets the current space's colours; {"revert":true} puts back what it had;
            // {"editor":true} shows its theme editor in a window of its own, {"editor":false} closes it.
            let space = browser.currentSpace
            if j["revert"] as? Bool == true, let was = Self.themeBefore { (space.themeHue, space.themeMix, space.themeShade) = was; Self.themeBefore = nil }
            if let text = j["mix"] as? String, let mix = ThemePoint.points(text) {
                if Self.themeBefore == nil { Self.themeBefore = (space.themeHue, space.themeMix, space.themeShade) }
                space.themeHue = mix[0].hue
                space.themeMix = mix
                if let shade = j["shade"] as? Double { space.themeShade = shade }
            }
            // "look": "light", "dark" or "" for the Space's own appearance.
            if let look = j["look"] as? String { space.appearance = look.isEmpty ? nil : look }
            if let grain = j["grain"] as? Double { space.themeGrain = grain > 0 ? grain : nil }
            if let show = j["editor"] as? Bool {
                Self.themeWindow?.close()
                Self.themeWindow = nil
                if show {
                    let w = NSWindow(contentViewController: NSHostingController(rootView: SpaceThemeEditor(space: space) {}))
                    w.isReleasedWhenClosed = false
                    w.orderFront(nil)
                    Self.themeWindow = w
                    if Self.themeBefore == nil { Self.themeBefore = (space.themeHue, space.themeMix, space.themeShade) }
                    // {"drag":[x1,y1,x2,y2]} drags in it, with it in front as it is for a person. Undo with {"revert":true}.
                    if let d = j["drag"] as? [Double], d.count == 4 {
                        w.makeKeyAndOrderFront(nil)
                        try? await Task.sleep(for: .milliseconds(400))
                        await SpikeInput.drag(from: (d[0], d[1]), to: (d[2], d[3]), in: w)
                    }
                }
            }
            return .json(["window": Self.themeWindow?.windowNumber ?? 0])
        case "accessibility":
            // Any of {"smallest":14,"underline":true,"focus":true,"tab":true,"motion":true,"zoom":1.25}; anything left out goes off.
            library.pageAccessibility = PageAccessibility(smallestText: j["smallest"] as? Int ?? 0, underlinesLinks: j["underline"] as? Bool ?? false,
                                                          outlinesFocus: j["focus"] as? Bool ?? false, tabReachesLinks: j["tab"] as? Bool ?? false,
                                                          reducesMotion: j["motion"] as? Bool ?? false)
            library.defaultZoom = j["zoom"] as? Double ?? 1
        case "connection":
            // What the address bar says about the current page, and why. {"url":"…","private":true} loads that in a new tab first.
            // {"visit":true} presses Visit Anyway. {"data":"example.com"} lists what's stored for sites with that in their name.
            if let url = (j["url"] as? String).flatMap(URL.init) { browser.newTab(url: url, isPrivate: j["private"] as? Bool ?? false, source: .link) }
            if j["visit"] != nil { browser.visitAnyway() }
            // {"lookups":"quad9"}, or anything else for off. {"clear":true} asks to clear this site's data. {"panel":true} opens the certificate.
            if let name = j["lookups"] as? String { library.lookupService = LookupService(rawValue: name) }
            // {"fail":-1009}: the page for that system error, without having to cause it.
            if let code = j["fail"] as? Int, let tab = browser.currentTab {
                tab.loadError = LoadError(url: tab.url, error: URLError(URLError.Code(rawValue: code)) as NSError)
            }
            // {"blocking":false,"protect":true}: the Settings switches for blocking and for private windows.
            if let on = j["blocking"] as? Bool { library.settings.blockContent = on; library.applyBlocking(); await library.blockingApplied() }
            if let on = j["protect"] as? Bool { library.protectsPrivateWindows = on; await library.blockingApplied() }
            if j["clear"] != nil { browser.run(command: "clear-site") }
            if j["panel"] != nil, let tab = browser.currentTab, let chain = library.controller(for: tab).page?.state.certificateChain {
                CertificatePanelPresenter.show(chain: chain, in: browser)
            }
            guard let tab = browser.currentTab else { return .error("No tab") }
            let page = library.controller(for: tab).page
            var out: [String: Any] = ["url": tab.url?.absoluteString ?? "", "loading": tab.isLoading, "secure": tab.isSecure, "private": tab.isPrivate,
                                      "status": "\(ConnectionStatus(tab: tab, page: page))", "chain": page?.state.certificateChain?.certificates.count ?? 0,
                                      "host": page?.state.certificateChain?.host ?? "", "error": tab.loadError.map { "\($0.kind)" } ?? ""]
            if let name = j["data"] as? String {
                let stores = [WKWebsiteDataStore.default()]
                var names: [String] = []
                for store in stores { names += await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).map(\.displayName).filter { $0.contains(name) } }
                out["data"] = names
            }
            return .json(out)
        case "selectSpace":
            guard let name = j["name"] as? String, let space = library.spaces.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                return .error("No space named that; spaces: \(library.spaces.map(\.name))")
            }
            browser.selectSpace(space)
        case "selectTab":
            guard let n = j["index"] as? Int, browser.orderedTabs.indices.contains(n) else { return .error("Give index into the current space's tabs") }
            browser.select(browser.orderedTabs[n])
        case "split":
            // Puts tab `index` beside the current one, then sets the split's look and opens its popover.
            if let i = j["index"] as? Int { let t = browser.currentSpace.allTabs; if t.indices.contains(i) { browser.openInSplit(t[i]) } }
            if let tab = browser.splitTabs?.first, let g = browser.library.splits.group(containing: tab.id) {
                browser.library.splits.edit(g.id) {
                    if let v = j["name"] as? String { $0.name = v }
                    if let v = j["hue"] as? Double { $0.hue = v }
                    if let v = j["strength"] as? Int { $0.strength = v }
                    if let v = j["symbol"] as? String { $0.symbol = v }
                }
                if j["open"] as? Bool == true { browser.styleSplit(containing: tab, fromSidebar: j["sidebar"] as? Bool ?? true) }
                if j["end"] as? Bool == true { browser.separateSplit(containing: tab) }
            }
        case "todayFolder":
            browser.newFolder(holding: j["index"].flatMap { $0 as? Int }.flatMap { i in browser.currentSpace.today.indices.contains(i) ? browser.currentSpace.today[i] : nil })
            browser.renamingFolderID = nil
            if let f = browser.currentSpace.todayFolders.last { browser.library.editFolder(f.id, in: browser.currentSpace) {
                $0.name = j["name"] as? String ?? $0.name; $0.color = j["color"] as? String; $0.symbol = j["symbol"] as? String } }
        case "todayLines":
            // What Today shows, line by line, with the middle of each in sidebar points (for `spikeDrag`).
            let frames = SidebarDragging.latest?.rowFrames ?? [:]
            return .json(["lines": browser.todayLines(in: browser.currentSpace).map { line in
                let name = switch line { case .folder(let f): "[\(f.name)]"; case .tab(let t, let f): (f == nil ? "" : "    ") + browser.rowTabs(t).map(\.displayTitle).joined(separator: " | ") }
                return "\(Int(frames[line.id]?.midY ?? -1)) \(name)"
            }])
        case "barDrop":
            // {"from":"Example","on":"Research","pinned":false}: a chip dropped on another in the top bar, by name. No "on": past the last.
            let space = browser.currentSpace, pinned = j["pinned"] as? Bool ?? false
            func id(_ name: String?) -> UUID? {
                guard let name else { return nil }
                let folders = pinned ? PinnedOutline.folders(space.pinnedTree).map(\.folder) : space.todayFolders
                return folders.first { "[\($0.name)]" == name }?.id ?? (pinned ? space.pinned : space.today).first { $0.displayTitle == name }?.id
            }
            guard let from = id(j["from"] as? String) else { return .error("Nothing by that name") }
            return .json(["done": browser.dropInTabBar(from, on: id(j["on"] as? String), pinned: pinned, in: space)])
        case "pinnedLines":
            let space = browser.currentSpace
            return .json(["lines": browser.pinnedRows(in: space).map { r in
                String(repeating: "    ", count: r.depth) + (r.isFolder ? "[\(space.folder(r.id)?.name ?? "?")]" : space.pinned.first { $0.id == r.id }?.displayTitle ?? "?")
            }])
        case "todayFolderEnd":
            for f in browser.currentSpace.todayFolders where f.name == j["name"] as? String { browser.library.removePinnedFolder(f.id, in: browser.currentSpace) }
        case "panel":
            // {"tool":"developer","section":"Design"} opens Developer on one of its tabs.
            if let section = j["section"] as? String { UserDefaults.standard.set(section, forKey: "developerPanelSection") }
            withAnimation(Motion.dock) { browser.panel = j["tool"] as? String }
        case "easel":
            // A new easel with a page, a note, some text and a drawing on it.
            let easel = Easel.with(UUID())
            easel.file.title = "Kitchen ideas"
            easel.addPage(URL(string: "https://www.rijksmuseum.nl/en")!, title: "Rijksmuseum", browser: browser)
            easel.update(easel.file.items[0].id) { $0.x = 60; $0.y = 90 }
            easel.add(EaselItem(kind: .note, x: 580, y: 96, w: 200, h: 150, text: "Ask about the blue tiles", color: 0))
            easel.add(EaselItem(kind: .text, x: 582, y: 280, w: 300, h: 50, text: "Delft, but modern"))
            easel.add(EaselItem(kind: .drawing, x: 590, y: 340, w: 220, h: 60, color: 1, points: (0...40).map { [Double($0) / 40, 0.5 + 0.45 * sin(Double($0) / 4)] }))
            // {"shapes":true}: every shape instead, with words inside.
            if j["shapes"] as? Bool == true {
                easel.file.items = EaselShape.allCases.enumerated().map { n, s in
                    var style = EaselTextStyle(for: .shape)
                    style.side = [.center, .leading, .trailing][n % 3]; style.height = [nil, .top, .bottom][n % 3]
                    return EaselItem(kind: .shape, x: 60 + Double(n % 4) * 240, y: 90 + Double(n / 4) * 210, w: s.size.width, h: s.size.height, text: "Words inside", color: [0, 6, 7, 8, EaselColor.custom(hex: "#0B6E4F")!, 5, 2, 1][n],
                                     style: style, shape: s, isOutline: n == 3 || n == 6 ? true : nil)
                }
            }
            // {"lines":true}: boxes with lines between them in every direction, near and far.
            if j["lines"] as? Bool == true {
                easel.file.title = "Lines"
                func box(_ x: Double, _ y: Double, _ t: String) -> EaselItem { EaselItem(kind: .shape, x: x, y: y, w: 140, h: 70, text: t, color: 3, shape: .square) }
                let b = [box(400, 60, "Start"), box(120, 160, "Low left"), box(700, 168, "Low right"), box(400, 330, "Below"), box(720, 420, "Far"), box(110, 420, "Beside"), box(290, 424, "Near")]
                easel.file.items = b
                for (n, l) in [(0, 1, false), (0, 2, false), (0, 3, false), (3, 4, true), (6, 5, true), (3, 6, false)].enumerated() {
                    easel.file.items.append(EaselItem(kind: .link, x: 0, y: 0, w: 0, h: 0, text: n == 1 ? "No" : n == 0 ? "Yes" : "", isDashed: n == 3 ? true : nil, heads: n == 2 ? 2 : nil, isAcross: l.2, from: b[l.0].id, to: b[l.1].id))
                }
                easel.file.items.append(EaselItem(kind: .link, x: 0, y: 0, w: 0, h: 0, ink: 1, ends: [120, 560, 360, 610]))
            }
            easel.save(); browser.openEasel(easel.id)
        case "toastAction": browser.toastActions.first?.run()
        case "pretendKey":
            // The window says it's the key one while the app stays in the background, so taps land as they do in front.
            SpikeInput.pretendKey()
        case "popoverDrag":
            // {"from":[x,y],"to":[x,y]}: a drag inside the open popover, in its own points.
            guard let a = j["from"] as? [Double], let b = j["to"] as? [Double], let w = browser.nsWindow?.childWindows?.last else { return .error("Give from and to, with a popover open") }
            await SpikeInput.drag(from: (a[0], a[1]), to: (b[0], b[1]), in: w)
            return .json(["size": [w.frame.width, w.frame.height], "open": w.isVisible,
                          "strengths": browser.currentSpace.todayFolders.map { "\($0.name) \($0.strength ?? -1)" }])
        case "folderLook":
            // {"name":"Kitchen","out":path}: the colour and icon picker of that folder, drawn to a picture.
            guard let f = browser.currentSpace.todayFolders.first(where: { $0.name == j["name"] as? String }), let out = j["out"] as? String else { return .error("No such folder") }
            let host = NSHostingView(rootView: FolderLookPicker(folder: f, space: browser.currentSpace).environment(browser).background(Color(white: 0.3)).environment(\.colorScheme, .dark))
            host.frame.size = host.fittingSize
            let holder = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            holder.contentView = host
            try? await Task.sleep(for: .seconds(1))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return .error("No picture") }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: out))
        case "ungroup":
            // {"names":["Swift"]}: those folders go, their tabs stay.
            for f in browser.currentSpace.todayFolders where (j["names"] as? [String] ?? []).contains(f.name) { browser.library.removePinnedFolder(f.id, in: browser.currentSpace) }
        case "easelCursors":
            // {"path":file} writes the drawing pointers side by side, on light and dark: a screenshot leaves the pointer out.
            guard let path = j["path"] as? String else { return .error("Needs a path") }
            let all = EaselPen.allCases.flatMap { p in p.widths.enumerated().map { EaselCursor.image(p, color: $0.offset, width: $0.element) } }
            let sheet = NSImage(size: NSSize(width: 1240, height: 220), flipped: false) { _ in
                for (row, paper) in [NSColor.white, NSColor(white: 0.12, alpha: 1)].enumerated() {
                    paper.setFill(); NSRect(x: 0, y: row * 110, width: 1240, height: 110).fill()
                    for (n, c) in all.enumerated() {
                        let spot = NSPoint(x: 40 + n * 100, y: row * 110 + 50)
                        c.0.draw(at: NSPoint(x: spot.x - c.1.x * c.0.size.width, y: spot.y - (1 - c.1.y) * c.0.size.height), from: .zero, operation: .sourceOver, fraction: 1)
                    }
                }
                return true
            }
            guard let tiff = sheet.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return .error("No picture") }
            try? png.write(to: URL(fileURLWithPath: path))
            return .json(["ok": true])
        case "easelView":
            // {"pan":[x,y],"scale":n,"select":n,"angles":[..]}: moves the easel in front without the pointer; answers with what's on it.
            guard let id = EaselPage.id(browser.currentTab?.url) else { return .error("Open an easel") }
            let seen = Easel.with(id)
            if let h = j["hold"] as? Int { SpikeInput.holds = h }
            if let p = j["pan"] as? [Double], p.count == 2 { seen.isFitted = false; seen.offset.width += p[0]; seen.offset.height += p[1] }
            if let s = j["scale"] as? Double { seen.isFitted = false; seen.zoom(to: s) }
            if let n = j["select"] as? Int { seen.selection = seen.file.items.indices.contains(n) ? seen.file.items[n].id : nil }
            for (n, a) in ((j["angles"] as? [Double]) ?? []).enumerated() where seen.file.items.indices.contains(n) { seen.file.items[n].angle = a == 0 ? nil : a }
            // {"pick":[x,y,w,h]} chooses as dragging over the paper does; {"do":name}; {"wheel":[dx,dy]} drags with the wheel held.
            if let r = j["pick"] as? [Double], r.count == 4 { seen.pick(in: CGRect(x: r[0], y: r[1], width: r[2], height: r[3])) }
            switch j["do"] as? String {
            case "group": seen.group()
            case "table": seen.addTable([["Item", "Who", "Cost"], ["Tiles", "Ana", "240"], ["Lamp", "Bo", "85"]], color: 2)
            case "line": seen.drawLine(from: CGPoint(x: 0, y: 520), to: CGPoint(x: 260, y: 600), ink: 1)
            // {"do":"keep","path":folder} keeps easels in a folder, without a path on this Mac only again.
            // {"do":"trash"} as the button on it in the sidebar; {"do":"untrash"} presses Undo.
            case "trash": browser.deleteEasel(id, title: seen.file.title); return .json(["toast": browser.toast ?? ""])
            case "keep": if let p = j["path"] as? String { print("keep", EaselCloud.shared.use(URL(fileURLWithPath: p))) } else { EaselCloud.shared.stop() }
            case "ask": if let p = j["path"] as? String { seen.take([URL(fileURLWithPath: p)], at: nil, browser: browser) }
            case "save": if let p = j["path"] as? String { try? seen.pdf()?.write(to: URL(fileURLWithPath: p + ".pdf")); try? seen.rendered()?.tiffRepresentation?.write(to: URL(fileURLWithPath: p + ".tiff")) }
            case "export": print(seen.diagram?.mermaid ?? "no diagram", seen.csv ?? "no words")
            case "magic": await seen.perform(EaselMagic(rawValue: j["what"] as? String ?? "") ?? .mermaid, j["words"] as? String ?? "", browser: browser)
            case "file": if let p = j["path"] as? String { seen.asked = ([URL(fileURLWithPath: p)], nil); seen.takeAsked(asLinks: j["link"] as? Bool == true, browser: browser); try? await Task.sleep(for: .seconds(1)) }
            case "picture": if let p = j["path"] as? String, let i = NSImage(contentsOfFile: p) { seen.addPicture(i, name: "", at: nil) }
            case "page": if let i = seen.file.items.last(where: { $0.kind == .file }) { seen.turnPage(i, by: 1) }
            case "ungroup": seen.ungroup()
            case "section": seen.enclose(seen.chosen, color: 2)
            case "duplicate": seen.duplicate(seen.chosen)
            case "copy": seen.copy(seen.chosen)
            case "remove": seen.remove(seen.chosen)
            case "undo": seen.undo.undo()
            case "draw", "mark":
                let mark = j["do"] as? String == "mark"
                if let i = EaselItem(drawing: (0...20).map { CGPoint(x: Double($0) * 30, y: mark ? -60 : -100) }, color: mark ? 8 : 6, line: mark ? 16 : 3, marker: mark) { seen.add(i) }
            case "erase": let was = seen.file; seen.erase(from: CGPoint(x: 300, y: -130), to: CGPoint(x: 300, y: -30), radius: 12); seen.registerUndo(was)
            default: break
            }
            if let w = j["wheel"] as? [Double], w.count == 2 { await SpikeInput.wheelDrag(from: (800, 400), by: (w[0], w[1])) }
            return .json(["offset": [seen.offset.width, seen.offset.height], "scale": seen.scale, "cloud": "\(EaselCloud.shared.state)", "id": id.uuidString, "keys": String(describing: NSApp.mainWindow?.firstResponder.map { type(of: $0) }), "chosen": seen.chosen.count, "groups": Set(seen.file.items.compactMap(\.group)).count,
                          "items": seen.file.items.map { ["kind": $0.kind.rawValue, "frame": [$0.x, $0.y, $0.w, $0.h], "angle": $0.turned, "points": $0.points.count, "color": $0.color, "line": $0.line ?? 0, "marker": $0.isMarker, "text": $0.text, "cells": $0.cells ?? [], "remarks": ($0.remarks ?? []).map(\.text), "page": $0.page ?? 0, "size": seen.picture($0.id).map { [$0.size.width, $0.size.height] } ?? []] }])
        case "easelShare":
            // {} shares the easel in front and returns the invitation; {"join":text} joins one; {"leave":true} stops.
            if let t = j["join"] as? String { guard let i = LiveInvite(t) else { return .error("Bad invitation") }; browser.joinEasel(i); return .json(["ok": true]) }
            guard let id = EaselPage.id(browser.currentTab?.url) else { return .error("Open an easel") }
            let easel = Easel.with(id)
            if j["leave"] as? Bool == true { easel.leave(); return .json(["ok": true]) }
            easel.share()
            return .json(["invite": easel.live?.invite.text ?? "", "state": "\(easel.live!.state)", "people": easel.live?.people.map(\.name) ?? []])
        case "easelItems":
            // What's on the easel in front. {"select":n} picks one, {"template":"plan"} fills it, {"pdf":path} writes one.
            guard let id = EaselPage.id(browser.currentTab?.url) else { return .error("Open an easel") }
            let easel = Easel.with(id)
            if let t = (j["template"] as? String).flatMap(EaselTemplate.init) { easel.change { $0.items = t.items }; easel.zoomToFit() }
            if let n = j["select"] as? Int, easel.file.items.indices.contains(n) { easel.selection = easel.file.items[n].id }
            if let a = j["connect"] as? [Int], a.count == 2 { easel.connect(easel.file.items[a[0]].id, to: easel.file.items[a[1]].id) }
            if let f = j["file"] as? String { _ = await easel.addFile(URL(filePath: f), at: nil) }
            if j["sort"] as? Bool == true { await easel.sortIntoColumns(browser: browser) }
            if let out = j["pdf"] as? String { try? easel.pdf()?.write(to: URL(filePath: out)) }
            return .json(["items": easel.file.items.map { "\($0.kind.rawValue) \(Int($0.x)),\(Int($0.y)) \(Int($0.w))x\(Int($0.h)) \($0.column == nil ? "" : "in column ")\($0.text.prefix(30))" }])
        case "easelZoom":
            guard let id = EaselPage.id(browser.currentTab?.url) else { return .error("Open an easel") }
            let easel = Easel.with(id)
            if let to = j["to"] as? Double { easel.zoom(to: to, at: CGPoint(x: j["x"] as? Double ?? 0, y: j["y"] as? Double ?? 0)) } else { easel.zoomToFit() }
            return .json(["scale": easel.scale, "x": easel.offset.width, "y": easel.offset.height])
        case "easelPicture":
            guard let id = EaselPage.id(browser.currentTab?.url), let out = j["out"] as? String, let tiff = Easel.with(id).rendered()?.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return .error("Open an easel and give out") }
            try? png.write(to: URL(filePath: out))
        case "downloads":
            return .json(["files": browser.downloads.map(\.filename)])
        case "menuAt":
            // {"x":…,"y":…}: the right-click menu there, each item with whether it has an icon. It isn't opened.
            guard let w = browser.nsWindow, let root = w.contentView, let x = j["x"] as? Double, let y = j["y"] as? Double else { return .error("x and y") }
            let p = NSPoint(x: x, y: root.bounds.height - y)
            guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return .error("No event") }
            var view = root.superview?.hitTest(p) ?? root.hitTest(p), found: NSMenu?
            while let v = view, found == nil { found = v.menu(for: e); view = v.superview }
            guard let found else { return .json(["menu": []]) }
            found.delegate?.menuNeedsUpdate?(found)
            found.delegate?.menuWillOpen?(found)
            return .json(["menu": found.items.map { $0.isSeparatorItem ? "—" : "\($0.image == nil ? "[no icon]" : "[icon]") \($0.title)" }])
        case "divider":
            // {"dx":0,"dy":60}: moves the pointer over the split's divider, that far from its middle. Says what takes a click there.
            func find(_ v: NSView) -> NSView? { String(reflecting: type(of: v)).contains("SplitDivider.Handle") ? v : v.subviews.lazy.compactMap(find).first }
            guard let w = browser.nsWindow, let root = w.contentView, let v = find(root) else { return .error("No split") }
            let at = v.convert(NSPoint(x: v.bounds.midX + (j["dx"] as? Double ?? 0), y: v.bounds.midY + (j["dy"] as? Double ?? 0)), to: nil)
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return .error("No event") }
            // Entered, then something else takes the cursor, then moved: the resize cursor has to come back.
            if j["out"] != nil { v.mouseExited(with: e) } else { v.mouseEntered(with: e); NSCursor.arrow.set(); v.mouseMoved(with: e) }
            return .json(["dividerTakesClick": root.superview?.hitTest(at) === v, "x": at.x, "y": root.bounds.height - at.y,
                          "shown": v.layer?.sublayers?.first?.opacity ?? -1, "resizeCursor": NSCursor.current == .resizeLeftRight, "widths": browser.splitTabs.map { browser.splitWidths($0) } ?? [],
                          "realPointer": "\(w.mouseLocationOutsideOfEventStream)", "windowIsKey": w.isKeyWindow])
        case "menuBar":
            // Every menu in the menu bar with its items; ✓ is ticked, ○ is off.
            func list(_ m: NSMenu) -> [Any] {
                m.delegate?.menuNeedsUpdate?(m); m.update()
                return m.items.map { i in
                    let t = i.isSeparatorItem ? "—" : (i.state == .on ? "✓ " : "") + (i.isEnabled ? "" : "○ ") + i.title + (i.keyEquivalent.isEmpty ? "" : "  [\(i.keyEquivalent)]")
                    return i.submenu.map { [t: list($0)] } ?? t
                }
            }
            return .json(["menus": NSApp.mainMenu.map(list) ?? []])
        case "scrollTo":
            // {"y":900}: the largest scroll view in the window, for native pages.
            func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            if let root = browser.nsWindow?.contentView,
               let page = all(root).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                page.contentView.scroll(to: NSPoint(x: 0, y: j["y"] as? Double ?? 0)); page.reflectScrolledClipView(page.contentView)
            }
        case "scrollTrace":
            // {"dy":40,"steps":60}: scrolls the native page a step a frame (up when negative). Says where it didn't land where it
            // should, where the page changed height on the way, and how long the main thread took over each step.
            func scrollers(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollers) }
            guard let root = browser.nsWindow?.contentView,
                  let page = scrollers(root).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { return .error("No page") }
            let dy = j["dy"] as? Double ?? 40, middle = root.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), from: page)
            var jumps: [String] = [], heights: [String] = [], times: [Double] = []
            var height = page.documentView?.frame.height ?? 0
            for _ in 0..<(j["steps"] as? Int ?? 60) {
                let before = page.contentView.bounds.minY, limit = max(0, height - page.contentView.bounds.height)
                let start = CACurrentMediaTime()
                SpikeInput.scroll(x: middle.x, y: root.isFlipped ? middle.y : root.bounds.height - middle.y, dx: 0, dy: dy)
                root.layoutSubtreeIfNeeded(); CATransaction.flush()
                times.append((CACurrentMediaTime() - start) * 1000)
                try? await Task.sleep(for: .milliseconds(16))
                let after = page.contentView.bounds.minY, now = page.documentView?.frame.height ?? 0
                if abs(after - min(limit, max(0, before + dy))) > 1 { jumps.append("\(Int(before)) to \(Int(after))") }
                if abs(now - height) > 0.5 { heights.append("at \(Int(after)): \(Int(height)) to \(Int(now))"); height = now }
            }
            return .json(["y": page.contentView.bounds.minY, "height": height, "jumps": jumps, "heights": heights,
                          "slow": times.filter { $0 > 8 }.count, "worst": times.max() ?? 0, "average": times.reduce(0, +) / Double(max(1, times.count))])
        case "aiSettings":
            // {"split":3}: a split pane's open menu, as one of that many panes.
            // {"pane":"appearance"}: Settings, on that page.
            if let pane = j["pane"] as? String { library.openSettings(pane: pane); break }
            let shown = j["split"] != nil ? AnyView(HStack { if let t = browser.currentTab { PaneControls(tab: t, index: 1, count: j["split"] as? Int ?? 2, open: .constant(true)) } }.padding(24)) : AnyView(EmptyView())
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.title = "AI test"
            w.contentView = NSHostingView(rootView: shown.environment(library).environment(browser))
            w.setContentSize(w.contentView!.fittingSize)
            w.center()
            w.orderFrontRegardless()
            return .json(["window": w.windowNumber])
        case "library":
            // {"page":"agents"}: that page of the Library. {"id":"agents","on":false}: turns a plugin on or off, as its switch does.
            if let id = j["id"] as? String { LibraryActions.set(id, on: j["on"] as? Bool ?? true, in: browser) }
            // {"flip":"radar"}: the same through its switch, which asks the first time. "again" forgets it was ever on.
            if let id = j["flip"] as? String {
                if j["again"] as? Bool == true { UserDefaults.standard.removeObject(forKey: "libraryAddedPlugins") }
                if let pack = LibraryCatalog.pack(id) { LibraryActions.flipPack(pack, on: j["on"] as? Bool ?? true, in: browser) }
                else { LibraryActions.flip(id, on: j["on"] as? Bool ?? true, in: browser) }
            }
            // {"deleteData":"notes"}: deletes what a plugin has saved, as Delete does once you've said yes.
            if let id = j["deleteData"] as? String { FeatureData.delete(id, in: browser.library) }
            if let page = j["page"] as? String { browser.openLibrary(page) }
        case "whatsNew":
            // {"moves":true} plays the pictures in a window behind; {"y":600} scrolls.
            browser.openWhatsNew()
            if let moves = j["moves"] as? Bool { WhatsNew.Debug.shared.moves = moves }
            if let y = j["y"] as? Double { WhatsNew.Debug.shared.y = y }
        case "closeTabs":
            // {"title":"…"}: closes the current Space’s tabs with exactly that title, for clearing up after a test.
            for t in browser.orderedTabs where !t.isPinned && t.displayTitle == j["title"] as? String { browser.close(t) }
        case "window":
            // {"new":true} opens a window with a tab at "url"; {"close":true} closes the one in front unless it's the last.
            if j["new"] != nil { library.openWindow(.externalLink(URL(string: j["url"] as? String ?? "https://example.com")!)) }
            if j["close"] != nil { guard library.windows.count > 1 else { return .error("The last window") }; browser.nsWindow?.close() }
        case "idle":
            // {"minutes":61}: unloads idle tabs as if that much time had passed. {"after":5} sets the choice in Settings.
            // Answers with the tabs whose page is still there.
            // {"notifies":"localhost"} lets that site send notifications.
            if let host = j["notifies"] as? String { library.setSitePermission(EnginePermission.notifications.rawValue, true, for: host, isPrivate: false) }
            if let after = j["after"] as? Double { library.unloadAfterMinutes = after }
            if let minutes = j["minutes"] as? Double { library.unloadIdleTabs(now: .now.addingTimeInterval(minutes * 60)) }
            return .json(["after": library.unloadAfterMinutes, "loaded": library.allTabs.filter { library.existingController(for: $0) != nil }
                .map { "\($0.isPinned ? "pinned " : "")\($0.favoriteID != nil ? "favourite " : "")\($0.url?.absoluteString ?? "")" }])
        case "applescript":
            // Runs {"script":"count tabs"} against SpikeBrowsa from the inside, so macOS has no reason to ask first.
            guard let script = j["script"] as? String, let id = Bundle.main.bundleIdentifier else { return .error("Give script") }
            var problem: NSDictionary?
            let answer = NSAppleScript(source: "tell application id \"\(id)\"\n\(script)\nend tell")?.executeAndReturnError(&problem)
            let items = answer.map { a in a.numberOfItems > 0 ? (1...a.numberOfItems).map { a.atIndex($0)?.stringValue ?? "?" } : [a.stringValue ?? ""] } ?? []
            return .json(["answer": items, "error": problem?[NSAppleScript.errorMessage] as? String ?? ""])
        case "tabs":
            // Several tabs at once: {"pick":[0,1]}, {"folder":true}, {"command":"id"}, {"state":true}.
            if let n = j["pick"] as? [Int] { browser.pickedTabs = Set(n.compactMap { browser.orderedTabs.indices.contains($0) ? browser.orderedTabs[$0].id : nil }) }
            if j["folder"] != nil { browser.newFolder(of: browser.orderedTabs.filter { browser.pickedTabs.contains($0.id) }) }
            if let c = j["command"] as? String { browser.run(command: c) }
            // {"fill":4}: that open tab, picked in the address bar. {"lose":4}: a drag of it that never ends.
            if let n = j["fill"] as? Int, browser.orderedTabs.indices.contains(n), let url = browser.orderedTabs[n].url {
                browser.perform(.switchToTab(id: browser.orderedTabs[n].id, url: url), mode: .editCurrent)
            }
            if let n = j["lose"] as? Int, browser.orderedTabs.indices.contains(n) {
                SidebarDragging.latest?.spikeLoseRelease(of: browser.orderedTabs[n], browser: browser)
            }
            return .json(["space": browser.currentSpace.name, "picked": browser.pickedTabs.count, "folders": browser.currentSpace.todayFolders.map { "\($0.name) [\($0.symbol ?? "-")]" },
                          "movable": browser.nsWindow?.isMovable ?? true, "closedWindows": library.closedWindows.count, "windows": library.windows.count,
                          "muted": browser.currentTab.map(library.isMuted) ?? false, "tabs": browser.orderedTabs.map(\.displayTitle)])
        case "toggleSidebar":
            browser.toggleSidebar()
        case "dragHold":
            // {"ms":800}: how much longer `spikectl drag` (real mouse events) stays down at its end, for a photo of it.
            SpikeInput.holds = j["ms"] as? Int ?? 0
        case "spikeDrag":
            // {"from":[x,y],"to":[x,y],"duration":0.4,"hold":1.5} — sidebar-space points (origin
            // at the sidebar's top-left); holds before dropping so screenshots catch the lift.
            guard let dragging = SidebarDragging.latest else { return .error("No sidebar") }
            guard let f = j["from"] as? [Double], let t = j["to"] as? [Double], f.count == 2, t.count == 2 else {
                return .error("Give from: [x, y] and to: [x, y] in sidebar points")
            }
            let ok = await dragging.spikeDrag(from: CGPoint(x: f[0], y: f[1]), to: CGPoint(x: t[0], y: t[1]),
                                              duration: (j["duration"] as? Double) ?? 0.4,
                                              hold: (j["hold"] as? Double) ?? 0, browser: browser)
            return ok ? .ok : .error("No tab under from")
        case "closeTab":
            // {"index":n,"removingPinned":true} — closes the current space's nth tab (pinned
            // first, then Today), as the tab menu's Close Tab does.
            let pinned = browser.currentSpace.pinned
            let today = browser.listedToday(in: browser.currentSpace)
            let all = pinned + today
            guard let i = j["index"] as? Int, all.indices.contains(i) else {
                return .error("Give index into pinned+Today (\(all.count) there)")
            }
            browser.close(all[i], removingPinned: (j["removingPinned"] as? Bool) ?? false)
        case "pin":
            // {"index":n}: pin the current space's nth Today tab via the same togglePinned the
            // tab menu's Pin Tab calls.
            let tabs = browser.listedToday(in: browser.currentSpace)
            guard let i = j["index"] as? Int, tabs.indices.contains(i) else {
                return .error("Give index into the current space's Today tabs (\(tabs.count) there)")
            }
            browser.togglePinned(tabs[i])
        case "peek":
            // {"on":true}: hold the left-edge peek open, as resting the pointer at the edge
            // would. Posted events can't fire SwiftUI's onHover, so screenshots drive it here.
            browser.isSidebarPeekHeld = j["on"] as? Bool ?? true
            withAnimation(Motion.peek) { browser.isSidebarPeeking = browser.isSidebarPeekHeld }
        case "toast":
            browser.showToast(j["text"] as? String ?? "Hello from SpikeBrowsa")
        case "appearance":
            switch j["mode"] as? String {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: NSApp.appearance = nil
            }
        case "resize":
            guard let window = SpikeInput.window, let w = j["width"] as? Double, let h = j["height"] as? Double else { return .error("Give width and height") }
            var f = window.frame
            f.origin.y += f.height - h
            f.size = CGSize(width: w, height: h)
            window.setFrame(f, display: true, animate: false)
        case "extensions":
            // Trying Chrome extensions: {"add":["<store id>"]} downloads and installs them as the Library's Add does,
            // {"remove":["<store id>"]} takes them out, {"open":"<store id>","page":"popup"|"panel"} opens that page in a tab.
            // Always answers with what's installed and any errors.
            for id in j["add"] as? [String] ?? [] {
                do { library.install(try await library.previewExtension(link: id), siteAccess: .everySite) }
                catch { return .error("\(id): \(error.localizedDescription)") }
            }
            // {"folder":"/path","access":"whenClicked"|"everySite"} adds an unpacked one, or changes what it may see. {"press":"id"} clicks its button.
            if let path = j["folder"] as? String {
                do {
                    let preview = try library.previewExtension(folder: URL(filePath: path)), access = ExtensionSiteAccess(rawValue: j["access"] as? String ?? "") ?? .whenClicked
                    library.install(preview, siteAccess: access)
                } catch { return .error("\(error)") }
            }
            if let id = j["access"] as? String, let mode = ExtensionSiteAccess(rawValue: j["mode"] as? String ?? "") { library.setSiteAccess(id, mode) }
            if let id = j["press"] as? String { library.engine.performAction(extensionID: id, for: browser.currentController?.page, anchor: browser.nsWindow?.contentView) }
            if let id = j["drop"] as? String { library.removeExtension(id: id) }
            for id in j["remove"] as? [String] ?? [] { library.removeExtension(id: "chrome:" + id) }
            guard let engine = library.engine as? WebKitEngine else { return .error("Not the WebKit engine") }
            let all = engine.debugExtensionPopups()
            if let id = j["open"] as? String {
                let url = j["page"] as? String == "panel" ? library.extensions.first { $0.id == "chrome:" + id }?.panelURL : all.first { $0.id == "chrome:" + id }?.popup
                guard let url, library.openExtensionTab(url: url, windowID: nil, active: true) != nil else { return .error("No such page") }
                return .json(["opened": url.path()])
            }
            if let id = j["press"] as? String {
                engine.performAction(extensionID: "chrome:" + id, for: nil, anchor: browser.nsWindow?.contentView)
            }
            if let script = j["popup"] as? String { return .json(["popup": await engine.debugPopup(script)]) }
            return .json(["panel": browser.panel ?? "", "listening": engine.debugTabAudioListeners, "extensions": all.map { e in
                ["id": e.id, "name": e.name, "popup": e.popup?.path() ?? "", "panel": library.extensions.first { $0.id == e.id }?.panelURL?.path() ?? "", "errors": e.errors] as [String: Any]
            }])
        case "axWindow":
            // What a window manager such as Magnet sees and can do. {"nudge":true} also moves the window 40 pt
            // and makes it 80 pt narrower through accessibility, reads the result, and puts it back.
            func read(_ e: AXUIElement, _ k: String) -> (Int32, CFTypeRef?) {
                var v: CFTypeRef?
                let r = AXUIElementCopyAttributeValue(e, k as CFString, &v)
                return (r.rawValue, v)
            }
            let me = AXUIElementCreateApplication(getpid())
            let found = read(me, "AXFocusedWindow")
            var out: [String: Any] = ["focusedWindowError": Int(found.0), "windowsError": Int(read(me, "AXWindows").0)]
            // The same window as AppKit describes it, beside a plain window for comparison.
            let plain = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
            plain.isReleasedWhenClosed = false
            for (name, win) in [("browsa", browser.nsWindow), ("plain", plain)] {
                guard let win else { continue }
                out[name] = ["role": win.accessibilityRole()?.rawValue ?? "none", "subrole": win.accessibilitySubrole()?.rawValue ?? "none",
                             "element": "\(win.isAccessibilityElement())", "moves": "\(win.isAccessibilitySelectorAllowed(NSSelectorFromString("setAccessibilityFrame:")))",
                             "canPosition": "\(win.accessibilityIsAttributeSettable(.position))", "canSize": "\(win.accessibilityIsAttributeSettable(.size))",
                             "zoom": "\(win.accessibilityZoomButton() != nil)", "close": "\(win.accessibilityCloseButton() != nil)", "fullScreenButton": "\(win.accessibilityFullScreenButton() != nil)",
                             "class": "\(type(of: win))", "level": win.level.rawValue, "min": "\(win.minSize) \(win.contentMinSize)", "max": "\(win.maxSize)", "behaviour": win.collectionBehavior.rawValue]
            }
            out["appFocused"] = "\(type(of: NSApp.accessibilityFocusedWindow() as Any)) \((NSApp.accessibilityFocusedWindow() as? NSWindow) === browser.nsWindow)"
            out["appWindows"] = (NSApp.accessibilityWindows() ?? []).map { "\(type(of: $0))" }
            if j["nudge"] != nil, let real = browser.nsWindow {
                let before = real.frame
                real.accessibilitySetValue(NSValue(size: NSSize(width: before.width - 200, height: before.height)), forAttribute: .size)
                out["appkitSized"] = NSStringFromRect(real.frame)
                real.accessibilitySetValue(NSValue(point: NSPoint(x: before.minX + 60, y: before.minY)), forAttribute: .position)
                out["appkitMoved"] = NSStringFromRect(real.frame)
                real.setFrame(before, display: true, animate: false)
            }
            guard let raw = found.1 else { return .json(out) }
            let w = raw as! AXUIElement
            for k in ["AXRole", "AXSubrole"] { out[k] = read(w, k).1 as? String ?? "none" }
            for k in ["AXPosition", "AXSize"] {
                var can = DarwinBoolean(false)
                let r = AXUIElementIsAttributeSettable(w, k as CFString, &can)
                out[k + "Settable"] = "\(can.boolValue) (\(r.rawValue))"
            }
            if j["nudge"] != nil, let real = browser.nsWindow {
                let before = real.frame
                var size = CGSize(width: before.width - 80, height: before.height)
                var at = CGPoint(x: before.minX + 40, y: (NSScreen.screens.first?.frame.maxY ?? 0) - before.maxY)
                out["setSize"] = Int(AXUIElementSetAttributeValue(w, "AXSize" as CFString, AXValueCreate(.cgSize, &size)!).rawValue)
                out["setPosition"] = Int(AXUIElementSetAttributeValue(w, "AXPosition" as CFString, AXValueCreate(.cgPoint, &at)!).rawValue)
                out["before"] = NSStringFromRect(before)
                out["after"] = NSStringFromRect(real.frame)
                real.setFrame(before, display: true, animate: false)
            }
            return .json(out)
        case "front":
            // The one action that's meant to bring SpikeBrowsa forward.
            NSApp.activate()
            SpikeInput.window?.makeKeyAndOrderFront(nil)
        case "radarStop", "radarStart":
            guard let port = j["port"] as? Int, RadarStore.shared.servers.contains(where: { $0.port == port }) else {
                return .error("Give port, one of \(RadarStore.shared.servers.map(\.port))")
            }
            let up = action == "radarStart"
            up ? startMock(port) : stopMock(port)
            withAnimation(Motion.spring) { RadarStore.shared.set(port: port, up: up, in: library) }
        case "radarAdd":
            // A server starting: the docs site on 47944.
            guard !RadarStore.shared.servers.contains(where: { $0.port == SpikeMocks.extraServer.port }) else { return .ok }
            startMock(SpikeMocks.extraServer.port)
            withAnimation(Motion.spring) { RadarStore.shared.servers.append(SpikeMocks.extraServer) }
        case "radarRemove":
            guard let port = j["port"] as? Int else { return .error("Give port") }
            stopMock(port)
            withAnimation(Motion.spring) { RadarStore.shared.servers.removeAll { $0.port == port } }
        case "radarClear":
            for s in RadarStore.shared.servers { stopMock(s.port) }
            withAnimation(Motion.spring) { RadarStore.shared.servers = [] }
        case "radarRestore":
            for s in SpikeMocks.servers where s.isUp { startMock(s.port) }
            withAnimation(Motion.spring) { RadarStore.shared.servers = SpikeMocks.servers }
        case "selectText":
            // Selects text on the page, as a person would by dragging over it.
            guard let text = j["text"] as? String, let tab = browser.currentTab else { return .error("Give text") }
            let q = String(data: try! JSONSerialization.data(withJSONObject: [text]), encoding: .utf8)!
            let script = """
            const q = \(q)[0]; const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            for (let t = w.nextNode(); t; t = w.nextNode()) { const i = t.data.indexOf(q);
              if (i >= 0) { const r = document.createRange(); r.setStart(t, i); r.setEnd(t, i + q.length);
                const s = getSelection(); s.removeAllRanges(); s.addRange(r); return true; } }
            return false;
            """
            let found = (try? await library.controller(for: tab).page.evaluate(script, inWorld: "browsa.margin")) as? Bool ?? false
            if !found { return .error("\"\(text)\" isn't on the page", status: 404) }
        case "pageMouse":
            // Mouse events straight into the page's DOM at a window point. WebKit ignores posted clicks
            // while SpikeBrowsa is in the background, so the comment tool is driven this way.
            guard let x = j["x"] as? Double, let y = j["y"] as? Double, let tab = browser.currentTab,
                  let window = SpikeInput.window else { return .error("Give x and y in window points") }
            let view = library.controller(for: tab).page.view
            var p = view.convert(NSPoint(x: x, y: window.frame.height - y), from: nil)
            if !view.isFlipped { p.y = view.bounds.height - p.y }
            let types = (j["types"] as? [String]) ?? ["mousemove", "mousedown", "mouseup", "click"]
            let list = String(data: try! JSONSerialization.data(withJSONObject: types), encoding: .utf8)!
            let script = """
            const el = document.elementFromPoint(\(p.x), \(p.y)); if (!el) return null;
            for (const t of \(list)) el.dispatchEvent(new MouseEvent(t, { bubbles: true, cancelable: true, clientX: \(p.x), clientY: \(p.y), view: window }));
            return el.tagName;
            """
            let tag = try? await library.controller(for: tab).page.evaluate(script, inWorld: "page")
            return .json(["ok": true, "element": tag.map { "\($0)" } ?? "none"])
        case "eval":
            // Runs a script body in the current tab (Browsa's notes world unless world says otherwise).
            guard let script = j["script"] as? String, let tab = browser.currentTab else { return .error("Give script") }
            do {
                let page = j["reader"] as? Bool == true ? browser.reader?.page : library.controller(for: tab).page
                guard let page else { return .error("Reader isn't open") }
                let value = try await page.evaluate(script, inWorld: j["world"] as? String ?? "browsa.margin")
                return .json(["ok": true, "value": value.map { "\($0)" } ?? "null"])
            } catch {
                return .error("\(error)")
            }
        case "perform":
            // One of the shortcut actions by its name ("reader", "find", "picture-in-picture"): menu items
            // only catch up with the page while SpikeBrowsa is in front.
            guard let action = (j["name"] as? String).flatMap(ShortcutAction.init(rawValue:)) else { return .error("No such action") }
            browser.perform(action)
        case "media":
            // Without "do", what the current tab's page is playing.
            guard let tab = browser.currentTab else { return .error("No tab") }
            switch j["do"] as? String {
            case "playPause": library.videoPiP.playPause(tab)
            case "screens": library.videoPiP.playOnTV(tab)
            default: break
            }
            return .json(["tabs": library.allTabs.filter { $0.media.hasVideo || $0.media.isPlaying }.map {
                ["title": $0.displayTitle, "media": "\($0.media)"] }])
        case "demo":
            library.agents.demo.start(bridge: library.agents, in: browser)
        case "resetToken":
            await library.agents.resetToken()
            return .json(["ok": true, "tokenPrefix": String(library.agents.token.prefix(12))])
        case "claudeAdd":
            // The same code path as the Add to Claude Code button.
            let a = library.agents!
            await a.add(.claudeCode)
            return .json(["ok": true, "state": "\(a.setup.state(.claudeCode))", "name": AgentBridge.mcpName])
        case "hoverArt":
            // {"id":"chat"} plays that Library card as if the pointer were on it; {} rests them all.
            NotificationCenter.default.post(name: .init("SpikeHoverArt"), object: j["id"] as? String ?? "")
        case "layout":
            // {"tabs":"top","density":"compact","address":"floating"}: any of the three, as Settings changes them.
            if let v = (j["tabs"] as? String).flatMap(TabLayout.init(rawValue:)) { library.tabLayout = v }
            if let v = (j["density"] as? String).flatMap(TabDensity.init(rawValue:)) { library.tabDensity = v }
            if let v = (j["address"] as? String).flatMap(AddressBarPlacement.init(rawValue:)) { library.addressBarPlacement = v }
        case "settingsTab":
            // Which Settings pane shows (general, spaces, privacy, extensions, agents, engine).
            defaults.set(j["tab"] as? String ?? "general", forKey: "settingsTab")
        case "closeMenus":
            SpikeInput.closeMenus()
        // {"allow":true}: answers the oldest thing an agent is asking for. Without "allow": what's waiting.
        case "agentAsk":
            let asks = library.agents.requests
            let list = asks.map { "\($0.caller): \($0.action) \($0.grant)" }
            if let allow = j["allow"] as? Bool, let first = asks.first { library.agents.answer(first.id, allow: allow) }
            return .json(["ok": true, "asks": list])
        case "agentForget":
            library.agents.forgetGrants()
        case "agentsEnabled":
            library.agents.isEnabled = j["on"] as? Bool ?? true
        case "pauseAgents":
            (j["paused"] as? Bool ?? true) ? library.agents.stopAll() : library.agents.resume()
        case "clearActivity":
            library.agents.clearActivity()
        default:
            return .error("Actions: radarStop/radarStart {port}, radarAdd, radarRemove {port}, radarClear, radarRestore, newTab {url}, selectSpace {name}, selectTab {index}, panel {tool|null}, toggleSidebar, toast {text}, appearance {mode}, resize {width,height}, front, pauseAgents {paused}, clearActivity")
        }
        return .ok
    }

    private static func windowInfo() -> [String: Any]? {
        guard let window = SpikeInput.window else { return nil }
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let f = window.frame
        return ["id": window.windowNumber, "isKey": window.isKeyWindow,
                "points": [Int(f.width), Int(f.height)],
                "scale": window.backingScaleFactor,
                // For `screencapture -R`: global, top-left origin.
                "screenRect": [Int(f.minX), Int(primary - f.maxY), Int(f.width), Int(f.height)]]
    }

    private static func state(_ library: Library) -> [String: Any] {
        let b = library.activeWindow
        let spaces = library.spaces.map { s -> [String: Any] in
            ["name": s.name, "selected": s.id == b?.selectedSpaceID,
             "tabs": (s.pinned + s.today).map { t in
                 ["id": t.id.uuidString, "title": t.title, "url": t.url?.absoluteString ?? "", "pinned": s.pinned.contains { $0.id == t.id },
                  "current": t.id == b?.currentTab?.id] as [String: Any]
             }]
        }
        let agents = library.agents!
        return [
            "window": windowInfo() ?? NSNull(),
            "spaces": spaces,
            "panel": b?.panel ?? NSNull(),
            "sidebarDocked": b?.isSidebarDocked ?? false,
            "commandBarOpen": b?.commandBar != nil,
            "menusOpen": SpikeInput.openMenus.map { $0.items.map(\.title) },
            "toast": b?.toast ?? NSNull(),
            "prompt": b?.activePrompt.map { String(describing: $0) } ?? NSNull(),
            "notes": ["open": library.margin.notes.filter { $0.status == .open }.count, "total": library.margin.notes.count],
            "agents": ["enabled": agents.isEnabled, "running": agents.isRunning, "paused": agents.isPaused,
                       "port": Int(AgentBridge.port), "token": agents.token, "connected": agents.connectedAgents,
                       "activity": agents.activity.prefix(10).map { "\($0.caller) \($0.tool): \($0.outcome)" }],
            "radar": RadarSample.servers.map { ["port": $0.port, "project": $0.project, "branch": $0.branch, "up": $0.isUp] },
            "tools": library.workbench.tools.map(\.id),
        ]
    }
}
