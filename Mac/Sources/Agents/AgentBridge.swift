import AppKit
import SwiftUI
import Observation
import BrowserCore
import BrowserEngine
import Extensibility

/// Something an agent is waiting for you to allow, shown in the Agents panel.
struct AgentRequest: Identifiable, Equatable {
    let id = UUID()
    let caller: String
    let action: String
    let grant: AgentAccess.Grant
    /// For one of your tabs: its title.
    let tabTitle: String?
    let at = Date()
}

/// Lets coding agents (Claude Code, Codex, Cursor…) use Browsa over MCP.
///
/// What an agent gets that a separate automation browser can't give it:
/// - the user's real browser, with an **Agent space** they can watch, signed in as them;
/// - **Margin notes**, the user's feedback pinned to pages, as a shared to-do list;
/// - a gate on every call, reads included: the Agent space is the agent's to drive, and your own
///   tabs ask first, inline in the Agents panel, never as a popup;
/// - a **Stop** button the browser owns, not the agent.
@MainActor @Observable
final class AgentBridge {
    static let port: UInt16 = {
        #if DEBUG
        // The debug checks run beside your everyday Browsa, which holds the usual port.
        if let p = ProcessInfo.processInfo.environment["BROWSA_AGENT_PORT"].flatMap(UInt16.init) { return p }
        #endif
        // SpikeBrowsa sets its own in Info.plist, so it can run beside Browsa too.
        if let p = (Bundle.main.object(forInfoDictionaryKey: "BrowsaAgentPort") as? NSNumber)?.uint16Value { return p }
        return 47913
    }()
    /// An agent counts as driving for this long after its last call.
    static let idleAfter: TimeInterval = 10 * 60

    var isEnabled: Bool {
        didSet {
            Preferences.agentsEnabled = isEnabled
            if isEnabled { start() } else { endCalls(); stop() }
        }
    }
    /// After Stop: every call is refused, reads included, until resumed.
    private(set) var isPaused = false
    private(set) var activity: [AgentActivity] = []
    /// Asks waiting for you, oldest first. The Agents panel shows them; nothing pops up.
    private(set) var requests: [AgentRequest] = []
    /// Allowed until Browsa quits: your own tabs, and the list of them.
    private(set) var grants: Set<AgentAccess.Grant> = []
    private(set) var connectedAgents: [String] = []
    /// An agent called in the last few minutes, or is waiting on you. Shows the Agent space.
    private(set) var isDriving = false
    var isRunning: Bool { server?.isRunning ?? false }
    var problem: String? { server?.problem }

    private(set) var token: String
    @ObservationIgnored let toolbox: AgentToolbox
    @ObservationIgnored private var server: AgentServer?
    @ObservationIgnored private unowned let library: Library
    /// Calls waiting on each request.
    @ObservationIgnored private var waiting: [UUID: [CheckedContinuation<Bool, Never>]] = [:]
    @ObservationIgnored private var lastCall: Date?
    @ObservationIgnored private var idleTimer: Timer?

    /// For Settings: paste into a terminal once.
    /// The name agents know Browsa by. SpikeBrowsa uses its own, so it never replaces Browsa's.
    static let mcpName = Bundle.main.object(forInfoDictionaryKey: "BrowsaMCPName") as? String ?? "browsa"
    var endpoint: String { "http://127.0.0.1:\(Self.port)/mcp" }
    /// Watch a Demo, in the Agents panel.
    @ObservationIgnored let demo = AgentDemo()
    /// One-click Add for every supported client, in Settings and the Agents panel.
    @ObservationIgnored let setup = AgentSetup()
    /// When something last called with a missing or old token: usually an agent set up before a
    /// Reset Token, or pasted with the token cut off. Settings and the Agents panel say so.
    private(set) var lastRejected: Date?

    var claudeCodeCommand: String { setupText(for: .claudeCode) }

    /// The exact setup text for an agent, token included.
    func setupText(for client: AgentClient) -> String {
        client.setupText(name: Self.mcpName, url: endpoint, token: token)
    }

    func isConnected(_ client: AgentClient) -> Bool {
        isEnabled && connectedAgents.contains { $0 != AgentDemo.agentName && client.matches($0) }
    }

    func add(_ client: AgentClient) async { await setup.add(client, name: Self.mcpName, url: endpoint, token: token) }
    @discardableResult func remove(_ client: AgentClient) async -> Bool { await setup.remove(client, name: Self.mcpName) }
    func refreshSetup() async { await setup.refresh(name: Self.mcpName, token: token) }

    init(library: Library) {
        self.library = library
        token = Preferences.agentToken
        isEnabled = Preferences.agentsEnabled
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        toolbox = AgentToolbox(serverVersion: version)
        toolbox.authorize = { [weak self] tool, args, caller in
            await self?.authorize(tool, args: args, caller: caller) ?? .deny("Browsa is closing.")
        }
        toolbox.onActivity = { [weak self] entry in self?.record(entry) }
        // Connected as soon as it starts a session, so setup can tick before the first task.
        toolbox.onConnect = { [weak self] caller in
            guard let self else { return }
            if !connectedAgents.contains(caller.name) { connectedAgents.append(caller.name) }
            lastRejected = nil
        }
        BrowserAgentTools.register(in: toolbox, bridge: self)
        if isEnabled { start() }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDriving() }
        }
    }

    func start() {
        guard server == nil else { return }
        let toolbox = toolbox
        let server = AgentServer(port: Self.port, token: token) { body, session in
            await toolbox.handle(body, session: session)
        }
        server.onRejected = { [weak self] in self?.lastRejected = .now }
        server.start()
        self.server = server
    }

    /// A new token: the old one stops working at once. Every supported agent that has it gets the
    /// new one. Returns those it updated.
    @discardableResult
    func resetToken() async -> [AgentClient] {
        let old = token
        UserDefaults.standard.removeObject(forKey: "agentToken")
        token = Preferences.agentToken
        // The listener keeps running; only the token it checks changes.
        server?.token = token
        lastRejected = nil
        let updated = await setup.updateAll(name: Self.mcpName, url: endpoint, oldToken: old, token: token)
        await refreshSetup()
        return updated
    }

    /// Why the endpoint isn't up, in words a person can act on.
    var problemDescription: String? {
        guard let problem else { return nil }
        if problem.localizedCaseInsensitiveContains("address already in use") || problem.contains("48") {
            return String(localized: "Another app is using port \(String(Self.port)), so agents can't reach Browsa. Quit that app, then turn agents off and on again.")
        }
        return problem
    }

    func stop() {
        server?.stop()
        server = nil
    }

    /// Your own tabs agents may use until quit, for Settings.
    var allowedTabCount: Int {
        grants.filter { if case .yourTab = $0 { true } else { false } }.count
    }

    /// Takes back everything allowed so far.
    func forgetGrants() { grants.removeAll(); declined.removeAll() }

    // MARK: Stop

    /// Halts every agent now: running calls answer "stopped" and are cancelled, waiting asks
    /// close as "Don't Allow", Agent space pages stop loading, and nothing runs until Resume.
    func stopAll() {
        isPaused = true
        endCalls()
    }

    /// Ends what's running and what's waiting on you. Turning agents off does this too.
    private func endCalls() {
        toolbox.stopAll()
        actingTask?.cancel()
        withAnimation(.easeInOut(duration: 0.4)) { presence.removeAll(); isActing = false }
        for id in requests.map(\.id) { answer(id, allow: false) }
        // Nothing's waiting on you any more. A tab you took yourself stays yours.
        holds = holds.filter { $0.value.reason == nil }
        // Closed by Stop, not refused by you.
        declined.removeAll()
        if let space = existingAgentSpace {
            for tab in space.today where tab.isLoading { library.controller(for: tab).page.stopLoading() }
        }
    }

    func resume() { isPaused = false }

    func clearActivity() { activity.removeAll(); activityText.removeAll(); activitySteps.removeAll() }

    /// Stop, from a window: with a way back, since the bars that said Stop go away with it.
    func stopAll(from window: Browser) {
        stopAll()
        window.showToast(String(localized: "Agents stopped"), actions: [
            ToastAction(title: String(localized: "Resume")) { [weak self] in self?.resume() }
        ])
    }

    // MARK: The Agent space

    /// Where agents open pages: its own space, so their tabs never mix with yours.
    var agentSpace: Space {
        if let space = existingAgentSpace { return space }
        let space = library.addSpace()
        space.name = "Agent"
        space.symbol = AgentIdentity.symbol
        Preferences.agentSpaceID = space.id
        library.scheduleSave()
        // It opens on the Agents panel: what's happening, what's waiting on you, and Stop.
        library.windows.forEach { $0.setPanel("agents", for: space, ifUnset: true) }
        return space
    }

    /// The Agent space if there is one, without making it.
    var existingAgentSpace: Space? {
        let space = Preferences.agentSpaceID.flatMap { id in library.regularSpaces.first { $0.id == id } }
        // Made before the icon changed.
        if let space, space.symbol == "sparkles" { space.symbol = AgentIdentity.symbol; library.scheduleSave() }
        return space
    }

    /// The sidebar shows the Agent space only while an agent is driving or has pages open there.
    func showsInSidebar(_ space: Space) -> Bool {
        space.id != Preferences.agentSpaceID || isDriving || !space.allTabs.isEmpty
    }

    /// The tab an agent means: the one it named, else the newest in the Agent space. Never the
    /// tab you happen to be looking at: an agent has to name one of yours, and that asks.
    func tab(_ id: String?) -> BrowserTab? {
        if let id {
            if let uuid = UUID(uuidString: id) { return library.tab(id: uuid).flatMap { $0.isPrivate ? nil : $0 } }
            // The short form agents are given: a full id costs them some twenty tokens every time.
            guard id.count >= 8 else { return nil }
            let matches = allTabs.filter { $0.id.uuidString.hasPrefix(id.uppercased()) }
            return matches.count == 1 ? matches[0] : nil
        }
        return existingAgentSpace?.today.first
    }

    static func shortID(_ tab: BrowserTab) -> String { String(tab.id.uuidString.prefix(8)) }

    func isInAgentSpace(_ tab: BrowserTab) -> Bool {
        guard let id = Preferences.agentSpaceID else { return false }
        return space(of: tab)?.id == id
    }

    func controller(for tab: BrowserTab) -> TabController { library.controller(for: tab) }

    var margin: MarginStore { library.margin }
    var allTabs: [BrowserTab] { library.allTabs.filter { !$0.isPrivate } }
    func space(of tab: BrowserTab) -> Space? { library.space(containing: tab) }

    /// Opens a page in the Agent space. It never switches your window there: the driving pill in
    /// the sidebar offers Watch instead. (`show` is kept for the tool's schema.)
    func openTab(_ url: URL, show: Bool) -> BrowserTab {
        let tab = library.insertTab(url: url, in: agentSpace, source: .link, for: watcher)
        follow(tab)
        return tab
    }

    /// A window that pressed Watch, while it's still looking at the Agent space: it follows the
    /// agent from tab to tab.
    @ObservationIgnored private weak var watcher: Browser?

    private func follow(_ tab: BrowserTab) {
        guard let w = watcher, w.selectedSpaceID == agentSpace.id, w.currentTab?.id != tab.id else { return }
        withAnimation(Motion.snappy) { w.select(tab) }
    }

    /// Watch: shows the agent's current tab (or the Agent space) in the window you're using.
    func watch(in window: Browser) {
        let tab = card?.tabID.flatMap { library.tab(id: $0) } ?? agentSpace.today.first
        // One of your own tabs: it stays in the window it's in.
        if let tab, !isInAgentSpace(tab) { return AgentAsk.show(tab.id, in: window) }
        // The agent's tabs move to the window watching them.
        for t in agentSpace.today where t.favoriteID == nil { t.windowKey = window.windowKey }
        window.selectSpace(agentSpace)
        if let tab { window.select(tab) }
        watcher = window
    }

    // MARK: Asking

    /// Every call comes through here, reads included.
    private func authorize(_ tool: AgentTool, args: JSONValue, caller: AgentCaller) async -> AgentToolbox.Verdict {
        if isPaused { return .deny(AgentToolbox.stoppedMessage) }
        if !connectedAgents.contains(caller.name) { connectedAgents.append(caller.name) }
        lastCall = Date()
        updateDriving()
        if tool.name.hasPrefix("page_") || tool.name == "tab_close", let id = tab(args["tab"]?.string)?.id, holds[id] != nil {
            return .deny(Self.heldMessage)
        }
        for grant in grants(for: tool, args: args) {
            let allowed = await ask(grant, caller: caller.name, action: tool.title)
            if isPaused { return .deny(AgentToolbox.stoppedMessage) }
            if !allowed { return .deny("The user declined this in Browsa.") }
        }
        noteWork(tool, args: args, caller: caller.name)
        step(tool, args: args, caller: caller.name)
        return .allow
    }

    @ObservationIgnored private let stage = AgentStage()

    // MARK: Watching it act

    /// What an agent is doing right now, for the caption on the page and the driving pill.
    struct Step: Equatable {
        let caller: String
        let tabID: UUID?
        let text: String
        let at: Date
        /// The agent handed you a tab: `text` is what for.
        var needsYou = false
        /// Short, as the sidebar is narrow. The icon beside it says who.
        @MainActor var title: String { needsYou ? String(localized: "Needs you") : AgentIdentity.displayName(caller) }
    }

    /// The last thing an agent did, while it's fresh.
    private(set) var currentStep: Step?
    /// An agent made a call in the last `actingFor` seconds: what "Driving" means.
    private(set) var isActing = false
    static let actingFor: TimeInterval = 20
    /// When each agent last called, to grey out ones that have gone quiet.
    private(set) var lastSeen: [String: Date] = [:]
    @ObservationIgnored private var actingTask: Task<Void, Never>?

    /// What the sidebar's agent card says: first what's waiting on you, for as long as it waits, then what's
    /// happening now. Nil when there's nothing to say.
    var card: Step? {
        guard isEnabled else { return nil }
        if let ask = requests.first {
            var tab: UUID?
            if case .yourTab(let id, _) = ask.grant { tab = id }
            return Step(caller: ask.caller, tabID: tab, text: String(localized: "Waiting for you to allow"), at: ask.at)
        }
        if let (id, hold) = holds.first(where: { $0.value.reason != nil && library.tab(id: $0.key) != nil }) {
            return Step(caller: hold.caller, tabID: id, text: hold.reason ?? "", at: .distantPast, needsYou: true)
        }
        return isActing ? currentStep : nil
    }

    func isIdle(_ agent: String) -> Bool {
        lastSeen[agent].map { Date().timeIntervalSince($0) > Self.idleAfter } ?? true
    }

    // MARK: On the page

    /// An agent at work in one tab: what the cursor and the bar on that page show.
    struct Presence: Equatable {
        var caller: String
        /// "Clicking ‘Add to basket’".
        var text: String
        var at = Date()
        /// Where its cursor is, in the page's own view. Nil until it first points at something.
        var cursor: CGPoint?
        /// Goes up with every click, for the ripple.
        var clicks = 0
        /// The field it's typing into.
        var field: CGRect?
    }

    /// Tabs agents are working in now. Several agents can each have their own.
    private(set) var presence: [UUID: Presence] = [:]
    @ObservationIgnored private var leaving: [UUID: Task<Void, Never>] = [:]

    /// A tab you've taken over, or that an agent handed you, and why.
    struct Hold: Equatable {
        let caller: String
        /// What the agent needs you to do. Nil when you took the tab yourself.
        let reason: String?
    }

    /// No agent can use these tabs, reads included, until you give them back.
    private(set) var holds: [UUID: Hold] = [:]

    static let heldMessage = "The user has control of this tab now. Don't work around it: tell them what you were doing and wait until they say to carry on, then read the page again, as it may have changed."

    /// Take Over: agents keep off this tab from their next step on.
    func takeOver(_ tab: UUID, caller: String? = nil, reason: String? = nil) {
        led[tab] = nil
        holds[tab] = Hold(caller: caller ?? presence[tab]?.caller ?? "", reason: reason)
        presence[tab] = nil
    }

    func giveBack(_ tab: UUID) { holds[tab] = nil }

    /// Says what an agent is doing in a tab, on the page, in the sidebar and in the activity list.
    func narrate(_ tab: BrowserTab, caller: String, tool: String, label: String?, text: String? = nil, url: URL? = nil, picks: Bool = false) {
        var fields = ["label": label ?? "the page"]
        // So a dropdown reads "Chose ‘Yes’ in …", not "Typed ‘Yes’ into …".
        if picks { fields["control"] = "select" }
        fields["text"] = text
        fields["url"] = url?.absoluteString
        let sentence = AgentWords.sentence(tool: tool, fields: fields, tabTitle: tab.displayTitle)
        if let call = AgentToolbox.currentCall {
            if manyStepCalls.contains(call) { activitySteps[call, default: []].append(sentence) } else { activityText[call] = sentence }
        }
        withAnimation(Motion.snappy) { currentStep = Step(caller: caller, tabID: tab.id, text: sentence, at: Date()) }
        show(tab.id, caller: caller, text: AgentWords.caption(sentence))
    }

    /// Moves the agent's cursor there, and waits for it to arrive when you can see it. Out of sight it
    /// costs no time at all.
    func point(at rect: CGRect, in tab: BrowserTab, field: Bool) async {
        guard var p = presence[tab.id] else { return }
        let zoom = tab.pageZoom
        let r = CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
        let spot = CGPoint(x: r.minX + min(r.width / 2, 40), y: r.midY)
        let far = p.cursor.map { hypot($0.x - spot.x, $0.y - spot.y) > 4 } ?? true
        p.cursor = spot
        p.field = field ? r : nil
        p.at = Date()
        presence[tab.id] = p
        guard far, library.window(showing: tab) != nil, !Motion.reduced else { return }
        try? await Task.sleep(for: .seconds(AgentCursorView.glide))
    }

    func clicked(in tab: BrowserTab) { presence[tab.id]?.clicks += 1 }

    private func show(_ id: UUID, caller: String, text: String) {
        library.noteInUse([id])
        var p = presence[id] ?? Presence(caller: caller, text: text)
        p.caller = caller; p.text = text; p.at = Date()
        if presence[id] == nil { withAnimation(.easeOut(duration: 0.45)) { presence[id] = p } } else { presence[id] = p }
        leaving[id]?.cancel()
        leaving[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.actingFor))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.7)) { self?.presence[id] = nil }
        }
    }

    /// The first free element number in a tab (see `AgentPageScript.call`).
    @ObservationIgnored var nextNumber: [UUID: Int] = [:]

    /// Puts a tab nobody is looking at in the hidden window, so it lays out and paints.
    func prepare(_ tab: BrowserTab) {
        if library.window(showing: tab) == nil { stage.host(library.controller(for: tab).page.view) }
    }

    /// Closes a tab in the Agent space.
    func close(_ tab: BrowserTab) {
        presence[tab.id] = nil; holds[tab.id] = nil; nextNumber[tab.id] = nil; heldBack[tab.id] = nil
        library.close(tab)
    }

    /// Records the step, so the sidebar and the page can show it. A click or typing says more
    /// once it has found what it's about (`narrate`).
    private func step(_ tool: AgentTool, args: JSONValue, caller: String) {
        lastSeen[caller] = Date()
        let tab = tool.name.hasPrefix("page_") ? self.tab(args["tab"]?.string) : nil
        if let tab { prepare(tab) }
        if let tab, isInAgentSpace(tab) { follow(tab) }
        var fields = AgentWords.fields(args)
        // Not until it's known what the field is: it may be a password.
        if tool.name == "page_type" { fields["text"] = nil }
        let text = AgentWords.sentence(tool: tool.name, fields: fields, tabTitle: tab?.displayTitle)
        withAnimation(Motion.snappy) {
            currentStep = Step(caller: caller, tabID: tab?.id, text: text, at: Date())
            isActing = true
        }
        if let tab, tool.name != "page_handoff" { show(tab.id, caller: caller, text: AgentWords.caption(text)) }
        actingTask?.cancel()
        actingTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.actingFor))
            guard !Task.isCancelled, let self else { return }
            withAnimation(Motion.snappy) { self.isActing = false }
        }
    }

    /// Pages an agent is working on right now, by `MarginStore.pageKey`, for the Notes panel's
    /// "on it" line. A page counts while the agent's last call on it is under `workingFor` old.
    private(set) var workingPages: [String: (agent: String, at: Date)] = [:]
    static let workingFor: TimeInterval = 20

    func working(on url: URL?) -> String? {
        guard let url, let w = workingPages[MarginStore.pageKey(url)], Date().timeIntervalSince(w.at) < Self.workingFor else { return nil }
        return w.agent
    }

    private func noteWork(_ tool: AgentTool, args: JSONValue, caller: String) {
        var url: URL?
        if tool.name.hasPrefix("page_") { url = tab(args["tab"]?.string)?.url }
        if tool.name == "notes_reply" || tool.name == "notes_resolve",
           let id = args["id"]?.string.flatMap(UUID.init(uuidString:)) {
            url = library.margin.note(id).flatMap { URL(string: $0.url) }
        }
        guard let url else { return }
        workingPages[MarginStore.pageKey(url)] = (caller, Date())
    }

    /// What a call touches. Notes and plugins' own tools don't touch a page; tabs_list asks for
    /// itself, since without your tabs it can still list the Agent space.
    private func grants(for tool: AgentTool, args: JSONValue) -> [AgentAccess.Grant] {
        guard tool.pluginID == nil, tool.name.hasPrefix("page_") else { return [] }
        let target = tab(args["tab"]?.string).map {
            AgentAccess.Target(tabID: $0.id, host: $0.url?.host()?.lowercased() ?? "", inAgentSpace: isInAgentSpace($0))
        }
        return AgentAccess.grants(target: target)
    }

    /// Asks once for each thing, however many calls are waiting on it. The ask waits in the
    /// Agents panel, which opens in the window you're using, so it never takes the keyboard.
    func ask(_ grant: AgentAccess.Grant, caller: String, action: String) async -> Bool {
        if grants.contains(grant) { return true }
        if isPaused || !isEnabled { return false }
        // The agent took the tab there itself: your yes goes with it.
        if case .yourTab(let id, _) = grant, let at = led[id], Date().timeIntervalSince(at) < Self.leadsFor {
            grants.insert(grant)
            return true
        }
        // An agent that tries again straight away doesn't get to ask you again.
        if let at = declined[grant], Date().timeIntervalSince(at) < Self.declinedFor { return false }
        let request: AgentRequest
        if let existing = requests.first(where: { $0.grant == grant }) {
            request = existing
        } else {
            request = AgentRequest(caller: caller, action: action, grant: grant, tabTitle: title(of: grant))
            requests.append(request)
            updateDriving()
            // No panel switching: the ask shows as a bar on the tab you're on, and in the Agents panel.
        }
        return await withCheckedContinuation { cont in waiting[request.id, default: []].append(cont) }
    }

    /// Answers a request from the Agents panel.
    func answer(_ id: UUID, allow: Bool) {
        guard let i = requests.firstIndex(where: { $0.id == id }) else { return }
        let request = requests.remove(at: i)
        if allow, !isPaused { grants.insert(request.grant) }
        declined[request.grant] = allow ? nil : Date()
        for cont in waiting.removeValue(forKey: id) ?? [] { cont.resume(returning: allow && !isPaused) }
        updateDriving()
    }

    /// When an agent last did something in a tab that could take it to another page.
    @ObservationIgnored private var led: [UUID: Date] = [:]
    /// Long enough for a slow page and the redirects of a sign-in.
    private static let leadsFor: TimeInterval = 30

    /// An agent is about to act in a tab it may use. Where the tab goes next is its doing.
    func leads(_ tab: BrowserTab) { if !isInAgentSpace(tab) { led[tab.id] = Date() } }
    /// You took the tab somewhere yourself, so an agent asks before using it there.
    func userLeads(_ tab: BrowserTab) { led[tab.id] = nil }

    /// What you said no to, and when.
    @ObservationIgnored private var declined: [AgentAccess.Grant: Date] = [:]
    private static let declinedFor: TimeInterval = 60

    /// The site a script may run on in this tab, as the tab's address says now, once you've allowed it. Nil in
    /// the Agent space, where any site is fine. The script checks it again in the page (`AgentPageScript.call`).
    func allowedSite(in tab: BrowserTab, host: String? = nil) async throws -> String? {
        guard !isInAgentSpace(tab) else { return nil }
        let site = AgentAccess.site(host ?? tab.url?.host() ?? "")
        let caller = AgentToolbox.currentCaller?.name ?? currentStep?.caller ?? "An agent"
        guard await ask(.yourTab(tab.id, host: site), caller: caller, action: "Carry on") else {
            throw Refused(site: site)
        }
        return site
    }

    /// Whether agents can use this tab as it is, without asking you.
    func maySee(_ tab: BrowserTab) -> Bool {
        isInAgentSpace(tab) || grants.contains(.yourTab(tab.id, host: AgentAccess.site(tab.url?.host() ?? "")))
    }

    /// One of your tabs went to a site you haven't let agents use it on.
    struct Refused: LocalizedError {
        let site: String
        var errorDescription: String? { "The tab is on \(site.isEmpty ? "another page" : site) now, and the user declined that in Browsa." }
    }

    // MARK: What a page tries while an agent works in it

    /// Whether an agent is at work in this tab, so what the page does next is probably the agent's doing.
    func isWorking(in tab: BrowserTab) -> Bool { isEnabled && presence[tab.id] != nil }

    /// Things Browsa kept a page from doing, to tell the agent with its next answer.
    @ObservationIgnored private var heldBack: [UUID: [String]] = [:]

    func holdBack(_ tab: BrowserTab, _ what: String) { heldBack[tab.id, default: []].append(what) }
    func takeHeldBack(_ tab: BrowserTab) -> [String] { heldBack.removeValue(forKey: tab.id) ?? [] }

    private func title(of grant: AgentAccess.Grant) -> String? {
        guard case .yourTab(let id, _) = grant else { return nil }
        return library.tab(id: id)?.displayTitle
    }

    private func updateDriving() {
        let now = !requests.isEmpty || toolbox.hasRunningCalls
            || lastCall.map { Date().timeIntervalSince($0) < Self.idleAfter } ?? false
        if now != isDriving { isDriving = now }
    }

    /// The plain sentence for each activity row, written when the call started (with names the
    /// page had then).
    private(set) var activityText: [UUID: String] = [:]
    /// What a call of several steps (`page_do`) did, one line each.
    private(set) var activitySteps: [UUID: [String]] = [:]
    @ObservationIgnored private var manyStepCalls: Set<UUID> = []

    private func record(_ entry: AgentActivity) {
        if entry.tool == "page_do", entry.outcome == .running { manyStepCalls.insert(entry.id) } else { manyStepCalls.remove(entry.id) }
        // A click or typing says more once it has found what it's about (`narrate`).
        if activityText[entry.id] == nil, let step = currentStep, step.caller == entry.caller, Date().timeIntervalSince(step.at) < 3 {
            activityText[entry.id] = step.text
        }
        var entry = entry
        // "tab: 600B939B-…" says nothing to you; the tab's title does.
        if let range = entry.summary.range(of: #"tab: [0-9A-Fa-f-]{8,36}"#, options: .regularExpression),
           case let id = String(entry.summary[range].dropFirst(5)) {
            entry.summary.replaceSubrange(range, with: "tab: “\(tab(id)?.displayTitle ?? "closed tab")”")
        }
        // What was typed may be a password. The sentence says it when it isn't.
        entry.summary.replace(#/\bsteps: .*?(?=, tab: |$)/#, with: "steps: …")
        if entry.tool == "page_type" { entry.summary.replace(#/\btext: .*$/#, with: "text: …") }
        if let i = activity.firstIndex(where: { $0.id == entry.id }) {
            activity[i] = entry
        } else {
            activity.insert(entry, at: 0)
            if activity.count > 200 {
                let old = activity.removeLast().id
                activityText[old] = nil; activitySteps[old] = nil
            }
        }
    }
}

extension Preferences {
    static var agentsEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "agentsEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "agentsEnabled") }
    }

    /// Made once, kept in user defaults. Each agent has it in a settings file of its own too, so the keychain
    /// wouldn't add much.
    static var agentToken: String {
        if let t = UserDefaults.standard.string(forKey: "agentToken") { return t }
        var bytes = [UInt8](repeating: 0, count: 24)
        // A token anyone could guess is worse than none.
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { fatalError("macOS gave no random numbers") }
        let t = "browsa_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        UserDefaults.standard.set(t, forKey: "agentToken")
        return t
    }

    static var agentSpaceID: UUID? {
        get { UserDefaults.standard.string(forKey: "agentSpaceID").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "agentSpaceID") }
    }
}


/// A window off every screen where agent tabs nobody is watching are drawn. WebKit only lays out,
/// paints and screenshots a page that's in a window; this one is never seen, never takes clicks or
/// focus, and isn't in the Window menu or Mission Control. A tab moves out of it the moment you
/// look at it (PageHost adopts its view).
///
/// Being off every screen isn't something macOS leaves alone: when the displays change (one wakes, is
/// plugged in or is rearranged) it moves a window that's on no screen back onto one. This window then
/// sat over other apps as a white box that took no clicks, until Browsa was quit. So it doesn't count
/// on where it was put: it goes back whenever it's moved, it's only up while it holds a page, and it
/// has no background of its own.
@MainActor
final class AgentStage {
    private static let parked = NSPoint(x: -40_000, y: -40_000)
    private static let pages = 4
    private var observers: [NSObjectProtocol] = []

    private lazy var window: NSWindow = {
        let w = NSWindow(contentRect: NSRect(origin: Self.parked, size: NSSize(width: 1200, height: 820)),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.isExcludedFromWindowsMenu = true
        w.collectionBehavior = [.transient, .ignoresCycle, .stationary, .fullScreenNone]
        w.title = "Agent Stage"
        let content = StageContent(frame: NSRect(origin: .zero, size: w.frame.size))
        content.onEmpty = { [weak w] in w?.orderOut(nil) }
        w.contentView = content
        let center = NotificationCenter.default
        let park: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.park() } }
        observers = [
            center.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main, using: park),
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: w, queue: .main, using: park),
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: park),
        ]
        return w
    }()

    func host(_ view: NSView) {
        guard view.window == nil, let content = window.contentView else { return }
        // A few at once, so agents working side by side don't keep taking the window from each other.
        content.subviews.dropLast(Self.pages - 1).forEach { $0.removeFromSuperview() }
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        park()
        if !window.isVisible { window.orderFrontRegardless() }
    }

    /// Puts the window back off every screen. If macOS won't let it go there, it comes down instead:
    /// a page that stops painting is better than a box over someone's work.
    private func park() {
        guard window.frame.origin != Self.parked else { return }
        window.setFrameOrigin(Self.parked)
        if window.frame.origin != Self.parked { window.orderOut(nil) }
    }
}

/// The stage's content: tells the stage when the last page has left, so the window can come down.
private final class StageContent: NSView {
    var onEmpty: (() -> Void)?

    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        // Asked on the next turn: `host` takes the old page out just before it puts the new one in.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.subviews.isEmpty else { return }
            self.onEmpty?()
        }
    }
}
