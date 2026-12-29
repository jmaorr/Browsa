import BrowserCore
import BrowserEngine
import ChatKit
import Extensibility
import Foundation

/// What the AI in Chat can do for one question: Browsa's own tools (the ones coding agents get), a few of its
/// own, and those of the connected apps. Every one that changes something, or goes to a new site, asks first.
@MainActor
final class ChatTools {
    static let mostSteps = 40
    /// OpenAI takes no more than this.
    private static let mostTools = 128
    private static let mostText = 40_000

    private struct Entry {
        let spec: ChatToolSpec
        let symbol: String
        let title: @MainActor (JSONValue) -> String
        let run: @MainActor (JSONValue) async -> AgentTool.Result
    }

    private unowned let session: ChatSession
    private let exchange: UUID
    private weak var browser: Browser?
    private let library: Library
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    /// Once something was done, the question can't simply be asked again.
    private(set) var hasRun = false

    var specs: [ChatToolSpec] { order.compactMap { entries[$0]?.spec } }

    init(session: ChatSession, exchange: UUID, browser: Browser, service: ChatService) async {
        self.session = session
        self.exchange = exchange
        self.browser = browser
        library = browser.library
        addBrowser(pictures: service == .claude)
        addOwn()
        await addConnectors()
    }

    private func add(_ spec: ChatToolSpec, symbol: String, title: @escaping @MainActor (JSONValue) -> String,
                     run: @escaping @MainActor (JSONValue) async -> AgentTool.Result) {
        guard order.count < Self.mostTools, entries[spec.name] == nil else { return }
        entries[spec.name] = Entry(spec: spec, symbol: symbol, title: title, run: run)
        order.append(spec.name)
    }

    // MARK: Running

    func run(_ call: ChatToolCall) async -> ChatToolResult {
        func answer(_ text: String, images: [ChatToolResult.Image] = [], isError: Bool = false) -> ChatToolResult {
            ChatToolResult(id: call.id, name: call.name, text: text, images: images, isError: isError)
        }
        if let problem = call.problem { return answer(problem, isError: true) }
        guard let e = entries[call.name] else { return answer("There is no tool called \(call.name).", isError: true) }
        if let problem = e.spec.problem(with: call.arguments) { return answer("INVALID_ARGUMENTS: \(problem)", isError: true) }
        hasRun = true
        var step = ChatStep(title: e.title(call.arguments), symbol: e.symbol)
        session.noteStep(exchange, step)
        let result = await e.run(call.arguments)
        var text = "", images: [ChatToolResult.Image] = []
        for c in result.content {
            switch c {
            case .text(let s): text += (text.isEmpty ? "" : "\n") + s
            case .image(let data, let type): images.append(.init(base64: data, mimeType: type))
            }
        }
        step.state = text == Self.declined || text.contains("The user declined this") ? .declined : result.isError ? .failed : .done
        session.noteStep(exchange, step)
        if text.count > Self.mostText { text = text.prefix(Self.mostText) + "\n(There was more, which was left out.)" }
        return answer(text.isEmpty && images.isEmpty ? "Done." : text, images: images, isError: result.isError)
    }

    private static let declined = "The user said no to this. Don't try it another way; ask what they'd like instead."

    /// Asks once for each `key`, when the user picks the button that says so.
    private func allows(_ key: String?, _ approval: ChatApproval) async -> Bool {
        if let key, session.allowed.contains(key) { return true }
        switch await session.ask(for: approval) {
        case .no: return false
        case .once: return true
        case .always:
            if let key { session.allowed.insert(key) }
            return true
        }
    }

    // MARK: The browser

    private static let browserTools: [String: String] = [
        "tabs_list": "square.on.square", "tab_open": "globe", "tab_close": "xmark.square", "page_navigate": "globe",
        "page_read": "doc.text.magnifyingglass", "page_screenshot": "camera.viewfinder", "page_click": "cursorarrow.click",
        "page_type": "character.cursor.ibeam", "page_do": "cursorarrow.motionlines", "page_handoff": "hand.raised",
        "notes_list": "text.bubble", "notes_add": "text.bubble",
    ]
    private static let caller = AgentCaller(name: "Chat", version: "1")

    private func addBrowser(pictures: Bool) {
        guard let bridge = library.agents else { return }
        for tool in bridge.toolbox.tools.values.sorted(by: { $0.name < $1.name }) where tool.pluginID == nil {
            // page_eval stays with coding agents. Pictures are only understood by some.
            guard let symbol = Self.browserTools[tool.name], pictures || tool.name != "page_screenshot" else { continue }
            add(ChatToolSpec(name: tool.name, description: tool.description, schema: tool.inputSchema), symbol: symbol,
                title: { [weak self] in self?.describe(tool, $0) ?? tool.title }) { [weak self] args in
                guard let self else { return .error("The chat was closed.") }
                if let why = await self.mayUse(tool.name, args) { return .error(why) }
                return await AgentConfirm.$current.withValue({ [weak self] step in await self?.confirm(step) }) {
                    await bridge.toolbox.call(named: tool.name, args: args, caller: Self.caller)
                }
            }
        }
    }

    private func describe(_ tool: AgentTool, _ args: JSONValue) -> String {
        let site = args["url"]?.string.flatMap(URL.init(string:))?.host() ?? args["url"]?.string
        let page = library.agents?.tab(args["tab"]?.string)?.displayTitle
        switch tool.name {
        case "tab_open", "page_navigate": return "Open \(site ?? "a page")"
        case "page_read": return "Read \(page.map { "“\($0)”" } ?? "the page")"
        case "page_click", "page_type", "page_do": return "\(tool.title) on \(page.map { "“\($0)”" } ?? "the page")"
        default: return tool.title
        }
    }

    /// A site is asked about the first time in a chat. Opening an address can carry words from an earlier page
    /// or an email out to a stranger, so that counts too, not only clicking.
    private func mayUse(_ tool: String, _ args: JSONValue) async -> String? {
        var hosts: [String] = []
        if let u = args["url"]?.string.flatMap(URL.init(string:)), tool == "tab_open" || tool == "page_navigate" { hosts.append(u.host()?.lowercased() ?? "") }
        if tool.hasPrefix("page_"), tool != "page_handoff", let tab = library.agents?.tab(args["tab"]?.string) {
            // One of the user's own tabs: the bridge asks about those itself, by name.
            if library.agents?.isInAgentSpace(tab) == true { hosts.append(tab.url?.host()?.lowercased() ?? "") }
        }
        for host in hosts where !host.isEmpty && !session.allowed.contains("site:" + host) && !session.allowed.contains("sites") {
            switch await session.ask(for: ChatApproval(title: "Use \(host)?", detail: "Signed in as you, in the Agent space. Chat asks again before it sends, buys or deletes.",
                                                       symbol: "globe", always: "Any Site")) {
            case .no: return Self.declined
            case .once: session.allowed.insert("site:" + host)
            case .always: session.allowed.insert("sites")
            }
        }
        return nil
    }

    /// Words on buttons that can't be taken back.
    private static let serious = try! NSRegularExpression(pattern: #"\b(buy|pay|order|checkout|check out|purchase|subscribe|donate|send|submit|post|publish|share|reply|delete|remove|confirm|book|reserve|transfer|sign|accept|agree|apply|save|invite|cancel|kopen|koop|betaal|betalen|bestel|bestellen|afrekenen|verstuur|versturen|verzend|verzenden|plaats|plaatsen|verwijder|verwijderen|bevestig|bevestigen|boek|boeken|akkoord|opslaan|kaufen|bezahlen|bestellen|senden|löschen|bestätigen|acheter|payer|commander|envoyer|supprimer|confirmer|comprar|pagar|enviar|eliminar|confirmar)\b"#, options: .caseInsensitive)

    private func confirm(_ step: AgentConfirm.Step) async -> String? {
        let label = step.label ?? ""
        let isSearch = label.range(of: #"search|zoek|such|recherch|busca"#, options: [.regularExpression, .caseInsensitive]) != nil
        let sends = step.submits && !isSearch
        let isSerious = step.kind == "click" && Self.serious.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
        guard sends || isSerious else { return nil }
        // Pressing Return is mostly searching, so that can be allowed for a site. A button like Send never can.
        let key = isSerious ? nil : "submit:" + step.host
        let what = isSerious ? "Click “\(label)” on \(step.host)?" : label.isEmpty ? "Press Return on \(step.host)?" : "Send “\(label)” on \(step.host)?"
        return await allows(key, ChatApproval(title: what, detail: "This may not be possible to undo.", symbol: "hand.raised",
                                              always: key == nil ? nil : "Always on This Site")) ? nil : Self.declined
    }

    // MARK: Chat's own

    private func addOwn() {
        let find: JSONValue = ["type": "object", "required": ["query"], "properties": ["query": ["type": "string", "description": "A few words"]]]
        func query(_ args: JSONValue) -> String { args["query"]?.string ?? "" }
        let history = ChatApproval(title: "Search your history and earlier chats?", detail: "What it finds goes to the AI you picked.",
                                   symbol: "clock.arrow.circlepath", always: "For This Chat")
        add(ChatToolSpec(name: "history_search", description: "Searches the pages the user visited before, by title and address.", schema: find),
            symbol: "clock.arrow.circlepath", title: { "Search history for “\(query($0))”" }) { [weak self] args in
            guard let self, await allows("history", history) else { return .error(Self.declined) }
            let found = await library.history.candidates(matching: query(args), limit: 30)
            return .json(.array(found.map { ["title": .string($0.title), "url": .string($0.url.absoluteString)] }))
        }
        add(ChatToolSpec(name: "chats_search", description: "Searches the user's earlier chats with you and returns the matching questions and answers.", schema: find),
            symbol: "bubble.left.and.text.bubble.right", title: { "Search earlier chats for “\(query($0))”" }) { [weak self] args in
            guard let self, await allows("history", history) else { return .error(Self.declined) }
            let found = ChatHistory.shared.search(query(args)).filter { $0.record.id != self.session.chatID }.prefix(8)
            return .json(.array(found.map { ["date": .string($0.record.updated.formatted(.iso8601)), "question": .string($0.exchange.question),
                                             "answer": .string(String($0.exchange.answer.prefix(3_000)))] }))
        }
        add(ChatToolSpec(name: "page_save_pdf", description: "Saves an open page as a PDF in the user's Downloads folder. Leave tab out for the page the user has open.",
                         schema: ["type": "object", "properties": ["tab": ["type": "string"]]]),
            symbol: "arrow.down.doc", title: { _ in "Save the page as a PDF" }) { [weak self] args in
            guard let self, let browser else { return .error("The window was closed.") }
            let tab = args["tab"]?.string.map { self.library.agents?.tab($0) } ?? browser.currentTab
            guard let tab, !tab.isPrivate, ChatSession.canRead(tab.url) else { return .error("There's no page to save.") }
            do { return .text("Saved as “\(try await browser.savePDF(of: tab).lastPathComponent)” in Downloads.") }
            catch { return .error(error.localizedDescription) }
        }
        add(ChatToolSpec(name: "task_schedule", description: """
            Plans something for you to do for the user later, once or repeatedly. It runs as a new chat, with only the words in \
            "prompt" to go on, and the user is notified. Times are the user's local time.
            """, schema: ["type": "object", "required": ["title", "prompt", "repeats", "hour", "minute"], "properties": [
                "title": ["type": "string"], "prompt": ["type": "string"],
                "repeats": ["type": "string", "enum": ["once", "daily", "weekly"]],
                "hour": ["type": "integer"], "minute": ["type": "integer"],
                "date": ["type": "string", "description": "For once: YYYY-MM-DD"],
                "weekdays": ["type": "array", "items": ["type": "integer"], "description": "For weekly: 1 is Sunday, 7 is Saturday"],
            ]]), symbol: "calendar.badge.clock", title: { "Schedule “\($0["title"]?.string ?? "a task")”" }) { [weak self] args in
            guard let self else { return .error("The chat was closed.") }
            guard let task = ChatTask(args) else { return .error("INVALID_ARGUMENTS: that isn't a time in the future.") }
            guard await allows(nil, ChatApproval(title: "Schedule “\(task.title)”?", detail: task.when + ": " + task.prompt, symbol: "calendar.badge.clock"))
            else { return .error(Self.declined) }
            ChatTasks.shared.save(task)
            return .text("Scheduled: \(task.when).")
        }
        if !ChatSkills.shared.skills.isEmpty {
            add(ChatToolSpec(name: "skill_read", description: "Reads one of the user's skills: their instructions for a kind of task. Do so before a task a skill is about.",
                             schema: ["type": "object", "required": ["name"], "properties": ["name": ["type": "string"]]]),
                symbol: "book", title: { "Use the skill “\($0["name"]?.string ?? "")”" }) { args in
                ChatSkills.shared.skills.first { $0.name == args["name"]?.string }.map { .text($0.instructions) } ?? .error("There's no skill with that name.")
            }
        }
        if let events = ChatSources.calendar?() {
            add(ChatToolSpec(name: "calendar_events", description: "The user's calendar events from the Mac's Calendar app, from now up to \"days\" ahead (at most 31).",
                             schema: ["type": "object", "properties": ["days": ["type": "integer"]]]),
                symbol: "calendar", title: { _ in "Look at your calendar" }) { [weak self] args in
                guard let self, await allows("calendar", ChatApproval(title: "Look at your calendar?", detail: "Your events go to the AI you picked.",
                                                                       symbol: "calendar", always: "For This Chat")) else { return .error(Self.declined) }
                return .json(events(min(31, max(1, args["days"]?.int ?? 7))))
            }
        }
    }

    // MARK: Connected apps

    private func addConnectors() async {
        for c in Connectors.shared.list where c.isOn {
            let prefix = String(ChatSkill.slug(c.name).replacing("-", with: "_").prefix(20))
            for tool in c.tools {
                // Names are letters, digits, _ and -, 64 at most, for every company.
                let clean = tool.name.replacing(/[^A-Za-z0-9_-]/, with: "_")
                add(ChatToolSpec(name: String("\(prefix)__\(clean)".prefix(64)), description: "\(c.name): \(tool.description.isEmpty ? tool.title : tool.description)", schema: tool.schema),
                    symbol: c.symbol, title: { _ in "\(c.name): \(tool.title)" }) { [weak self] args in
                    guard let self else { return .error("The chat was closed.") }
                    if !tool.readsOnly, !Connectors.shared.isAllowed(tool.name, in: c.id) {
                        switch await session.ask(for: ChatApproval(title: "\(tool.title) in \(c.name)?", detail: Self.short(args), symbol: c.symbol, always: "Always Allow")) {
                        case .no: return .error(Self.declined)
                        case .once: break
                        case .always: Connectors.shared.allow(tool.name, in: c.id)
                        }
                    }
                    do { return try await Connectors.shared.call(tool.name, args, in: c.id) } catch { return .error(error.localizedDescription) }
                }
            }
        }
    }

    /// What goes to the app, in a few lines, so a yes is to something.
    private static func short(_ args: JSONValue) -> String {
        (args.object ?? [:]).sorted { $0.key < $1.key }.map { k, v in
            let text = v.string ?? (try? v.data()).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return "\(k): \(text.count > 300 ? text.prefix(300) + "…" : text)"
        }.joined(separator: "\n")
    }
}
