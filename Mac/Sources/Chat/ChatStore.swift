import SwiftUI
import BrowserCore
import BrowserEngine
import ChatKit

/// Which AI is picked, and which services the user added.
@MainActor @Observable
final class ChatSettings {
    static let shared = ChatSettings()
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// The services with a key, and the models each offered. The keys themselves are only in the keychain, and
    /// only read when a question is sent, so opening the panel never brings up a keychain prompt.
    private(set) var models: [ChatService: [ChatModel]] = [:]
    var service: ChatService { didSet { defaults.set(service.rawValue, forKey: "chatService") } }
    /// Off: only Apple's model, so nothing asked can leave this Mac. The keys stay for when it's on again.
    var allowsServices: Bool {
        didSet {
            defaults.set(allowsServices, forKey: "chatAllowsServices")
            if !allowsServices, !service.staysOnMac { service = .apple }
        }
    }
    private var picked: [String: String] { didSet { defaults.set(picked, forKey: "chatModels") } }

    private init() {
        allowsServices = defaults.object(forKey: "chatAllowsServices") as? Bool ?? true
        service = defaults.string(forKey: "chatService").flatMap(ChatService.init) ?? .apple
        picked = defaults.dictionary(forKey: "chatModels") as? [String: String] ?? [:]
        for s in ChatService.connectable + ChatService.locals {
            if let data = defaults.data(forKey: "chatModelList.\(s.rawValue)"),
               let list = try? JSONDecoder().decode([ChatModel].self, from: data) { models[s] = list }
        }
        if service != .apple, models[service] == nil || !(allowsServices || service.staysOnMac) { service = .apple }
    }

    /// Local ones stay usable with the companies switched off, as long as they're on this Mac.
    var connected: [ChatService] {
        (ChatService.connectable + ChatService.locals).filter { models[$0] != nil && (allowsServices || $0.staysOnMac) }
    }
    /// Models that turned a request down because of its tools. They're asked without from then on.
    @ObservationIgnored var withoutTools: Set<String> = []

    func model(for s: ChatService) -> ChatModel? {
        let list = models[s] ?? []
        return list.first { $0.id == picked[s.rawValue] } ?? list.first { $0.id == s.preferredModel } ?? list.first
    }

    func pick(_ s: ChatService, model: String? = nil) {
        if let model { picked[s.rawValue] = model }
        service = s
    }

    /// Checks the key with the service, then keeps it. Chat switches to the new service.
    func connect(_ s: ChatService, key: String) async throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A key is one word of plain characters: anything else can't go in a header.
        guard !key.isEmpty, key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw ChatError(String(localized: "That doesn’t look like an API key.")) }
        let list = try await ChatAPI(service: s, key: key).models()
        try ChatKeychain.save(key, for: s)
        setModels(list, for: s)
        service = s
    }

    /// Finds a server on this computer (or the address given) and keeps it. The key is only for servers that want one.
    func connect(_ s: ChatService, address: String, key: String) async throws {
        guard let url = LocalServer.address(address) else { throw ChatError(String(localized: "That address isn’t valid. It looks like http://127.0.0.1:1234.")) }
        let before = defaults.string(forKey: "chatAddress.\(s.rawValue)")
        defaults.set(url.absoluteString, forKey: "chatAddress.\(s.rawValue)")
        do {
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard key.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { throw ChatError(String(localized: "That doesn’t look like an API key.")) }
            guard allowsServices || s.staysOnMac else { throw ChatError(String(localized: "That server is on another computer. Turn on “Your own chat services” first.")) }
            let list = try await ChatAPI(service: s, key: key).models()
            if key.isEmpty { _ = ChatKeychain.remove(s) } else { try ChatKeychain.save(key, for: s) }
            defaults.set(!key.isEmpty, forKey: "chatHasKey.\(s.rawValue)")
            setModels(list, for: s)
            service = s
        } catch {
            defaults.set(before, forKey: "chatAddress.\(s.rawValue)")
            throw error
        }
    }

    /// Whether to look in the keychain at all: most local servers have no key.
    func hasKey(_ s: ChatService) -> Bool { s.local == nil || defaults.bool(forKey: "chatHasKey.\(s.rawValue)") }

    /// Models come and go on a local server.
    func refreshLocal() async {
        for s in connected where s.local != nil {
            let key = hasKey(s) ? await Task.detached { ChatKeychain.key(for: s) }.value ?? "" : ""
            if let list = try? await ChatAPI(service: s, key: key).models(), list != models[s] { setModels(list, for: s) }
        }
    }

    private func setModels(_ list: [ChatModel], for s: ChatService) {
        models[s] = list
        defaults.set(try? JSONEncoder().encode(list), forKey: "chatModelList.\(s.rawValue)")
    }

    func disconnect(_ s: ChatService) throws {
        guard !hasKey(s) || ChatKeychain.remove(s) else { throw ChatError(String(localized: "Browsa couldn’t remove the key from your keychain.")) }
        models[s] = nil
        picked[s.rawValue] = nil
        defaults.removeObject(forKey: "chatModelList.\(s.rawValue)")
        if service == s { service = .apple }
    }
}

/// A question and its answer.
struct ChatExchange: Identifiable, Codable, Sendable {
    var id = UUID()
    var question: String
    var service: ChatService
    var modelName: String
    /// The page that went with the question, if one did.
    var pageTitle: String?
    /// Its site, for the icon beside its name: no more of the address than an icon needs.
    var pageSite: URL?
    /// Only parts of the page fit.
    var isPart = false
    /// Asked in a private tab. Never sent on to a company as part of a later question.
    var isPrivate = false
    /// The page was meant to go along but couldn't be read.
    var pageProblem = false
    var answer = ""
    var error: ChatError?
    var isRunning = true
    /// The documents that went along. Their text is only kept while the chat is open.
    var documentNames: [String] = []
    var documents: [ChatDocument] = []
    /// The page's form, and the values proposed for it.
    var form: ChatForm?
    var fill: [ChatFillItem] = []
    var isFilling = false
    var isFilled = false
    var fillProblem: String?
    /// What the AI did on the way, and the skill it followed. Optional: older chats on disk have neither.
    var steps: [ChatStep]?
    var skill: String?

    /// "https://docs.google.com/spreadsheets": Google's apps are told apart by their first folder, everyone else by host.
    static func site(_ address: String) -> URL? {
        guard let url = URL(string: address), let host = url.host(), var c = URLComponents(string: "https://\(host)") else { return nil }
        if host.hasSuffix(".google.com"), let first = url.pathComponents.dropFirst().first { c.path = "/" + first }
        return c.url
    }

    /// The answer with its proposed values as a plain list: for the history, and for later questions.
    var fullAnswer: String {
        !fill.contains(where: \.isOn) ? answer : ([answer, ""] + fill.filter(\.isOn).map { "- \($0.field.name): \($0.value)" }).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What's kept on disk.
    private enum CodingKeys: String, CodingKey { case id, question, service, modelName, pageTitle, pageSite, isPart, answer, documentNames, steps, skill }
}

/// One thing the AI did on the way to an answer.
struct ChatStep: Codable, Identifiable, Sendable, Equatable {
    enum State: String, Codable, Sendable { case running, done, failed, declined }
    var id = UUID()
    var title: String
    var symbol: String
    var state = State.running
}

/// Something the AI may only do with the user's yes. It waits in the chat.
struct ChatApproval: Identifiable {
    enum Answer { case no, once, always }
    let id = UUID()
    let title: String
    var detail: String?
    let symbol: String
    /// The button that also says yes to the next ones, when there is one.
    var always: String?
}

/// A question that waits for the answer before it.
struct ChatQueued: Identifiable, Equatable { let id = UUID(); var text: String }

/// A tab, or a group of them, named in a question.
struct ChatMention: Identifiable, Equatable {
    let id: UUID
    let title: String
    let symbol: String
    let tabs: [UUID]
}

/// One conversation: a window's panel has one, and so does every chat tab. `ChatHistory` keeps it on this Mac after each answer.
@MainActor @Observable
final class ChatSession {
    private static var sessions: [UUID: ChatSession] = [:]
    static func session(for browser: Browser) -> ChatSession { session(browser.id) }

    /// The conversation of a window (its id) or a chat tab (the tab's).
    private static func session(_ id: UUID) -> ChatSession {
        if let s = sessions[id] { return s }
        let s = ChatSession()
        sessions[id] = s
        return s
    }

    /// The conversation in a chat tab. Its address holds the chat's id, so it comes back after a restart.
    static func session(for tab: BrowserTab) -> ChatSession {
        let s = session(tab.id)
        if s.exchanges.isEmpty, let id = ChatTab.chatID(tab.url), s.chatID != id {
            s.chatID = id
            s.includesPage = false
        }
        return s
    }

    /// Moves a conversation to a tab, so the panel is free for another.
    static func move(_ session: ChatSession, to tab: BrowserTab) {
        for (key, s) in sessions where s === session { sessions[key] = nil }
        sessions[tab.id] = session
        session.includesPage = false
    }

    /// A task's conversation isn't in a window or tab until it's opened.
    static func keep(_ session: ChatSession) { sessions[session.chatID] = session }
    static func running(_ chat: UUID) -> ChatSession? { sessions.values.first { $0.chatID == chat && !$0.exchanges.isEmpty } }
    static func closed(tab: UUID) { sessions.removeValue(forKey: tab)?.stop() }

    /// Chat was switched off: nothing keeps answering in the background.
    static func stopAll() { sessions.values.forEach { $0.stop() } }

    var draft = ""
    /// Send the page in front along with questions.
    var includesPage = true
    /// Go along with every question, like the page, until they're taken off.
    private(set) var documents: [ChatDocument] = []
    /// How many files are being read.
    private(set) var reading = 0
    var documentProblem: String?
    /// The list of earlier chats is showing.
    var showsHistory = false
    var chatID = UUID()
    private(set) var exchanges: [ChatExchange] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Tabs and groups that go with the next question.
    var mentions: [ChatMention] = []
    /// May the AI use tools at all in this chat?
    var usesTools = true
    private(set) var queue: [ChatQueued] = []
    /// Waits before the next step, and before the next question in the queue.
    var isPaused = false { didSet { if !isPaused { resume() } } }
    /// The question being changed: sending puts the new one in its place, and what came after goes.
    private(set) var editing: UUID?
    private(set) var approval: ChatApproval?
    @ObservationIgnored private var approvalReply: CheckedContinuation<ChatApproval.Answer, Never>?
    /// What was allowed for the rest of this chat: sites, "any site", history.
    @ObservationIgnored var allowed: Set<String> = []
    /// Told when a task's chat is done, or waits for the user.
    @ObservationIgnored var onFinish: ((ChatSession) -> Void)?
    @ObservationIgnored var onApproval: ((ChatSession, ChatApproval) -> Void)?

    var isRunning: Bool { exchanges.last?.isRunning == true }

    /// A new chat. This one stays in the history.
    func clear() {
        stop()
        exchanges = []
        documents = []
        documentProblem = nil
        chatID = UUID()
        showsHistory = false
        mentions = []; queue = []; editing = nil; allowed = []; isPaused = false
    }

    func stop() {
        answer(.no)
        // Stop means stop: the next one doesn't start by itself.
        if !queue.isEmpty { isPaused = true }
        task?.cancel()
        guard isRunning else { return }
        finish(exchanges.last?.id)
    }

    /// Goes on with an earlier chat.
    func open(_ record: ChatRecord) {
        if record.id != chatID {
            clear()
            chatID = record.id
            exchanges = record.exchanges.map { var e = $0; e.isRunning = false; return e }
        }
        showsHistory = false
    }

    func load(_ record: ChatRecord) {
        guard exchanges.isEmpty else { return }
        exchanges = record.exchanges.map { var e = $0; e.isRunning = false; return e }
    }

    func mention(_ m: ChatMention) { if !mentions.contains(where: { $0.id == m.id }) { mentions.append(m) } }

    /// The chat was deleted: windows that have it open start afresh.
    static func forget(_ id: UUID) {
        for s in sessions.values where s.chatID == id {
            s.task?.cancel()
            s.exchanges = []
            s.chatID = UUID()
        }
    }

    // MARK: Approvals

    /// Asks in the chat and waits. Stopping the answer counts as no.
    func ask(for approval: ChatApproval) async -> ChatApproval.Answer {
        guard !Task.isCancelled else { return .no }
        answer(.no)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                approvalReply = c
                withAnimation(Motion.snappy) { self.approval = approval }
                onApproval?(self, approval)
            }
        } onCancel: { Task { @MainActor in if self.approval?.id == approval.id { self.answer(.no) } } }
    }

    func answer(_ a: ChatApproval.Answer) {
        guard let c = approvalReply else { return }
        approvalReply = nil
        withAnimation(Motion.snappy) { approval = nil }
        c.resume(returning: a)
    }

    // MARK: Queue

    func changeQueued(_ id: UUID, _ text: String) {
        if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].text = text }
    }
    func unqueue(_ id: UUID) { queue.removeAll { $0.id == id } }

    /// Puts an earlier question back in the box, to change it.
    func edit(_ id: UUID) {
        guard !isRunning, let e = exchanges.first(where: { $0.id == id }) else { return }
        draft = e.question
        editing = id
    }
    func cancelEdit() { editing = nil; draft = "" }

    @ObservationIgnored private weak var window: Browser?
    private func resume() {
        guard !isPaused, !isRunning, !queue.isEmpty, let window else { return }
        ask(queue.removeFirst().text, in: window)
    }

    func waitWhilePaused() async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
    }

    private func save() {
        let keep = exchanges.filter { !$0.isPrivate && !$0.isRunning && !$0.answer.isEmpty }
            .map { var e = $0; e.answer = e.fullAnswer; return e }
        guard !keep.isEmpty else { return }
        ChatHistory.shared.save(ChatRecord(id: chatID, updated: .now, exchanges: keep))
    }

    /// The answer is in, or was stopped.
    private func finish(_ id: UUID?) {
        update(id) {
            $0.isRunning = false
            guard let form = $0.form else { return }
            let said = exchanges.map(\.question).joined(separator: "\n")
            let (text, items) = form.parse($0.answer, sources: $0.documents.map(\.text).joined(separator: "\n") + "\n" + said)
            // Only guesses, and nothing they could have come from.
            let isGuess = $0.documents.isEmpty && !items.contains(where: \.isOn)
            $0.fill = isGuess ? [] : items
            $0.answer = isGuess && !$0.answer.isEmpty ? String(localized: "Add a document with your details, or tell me what to fill in.")
                : !items.isEmpty ? (text.isEmpty ? String(localized: "Here’s what I found for this form.") : text)
                : $0.answer.isEmpty ? "" : String(localized: "I couldn’t find anything to fill in on this form.")
        }
        save()
        onFinish?(self)
        if !isPaused { Task { self.resume() } }
    }

    // MARK: Documents

    func attach(_ urls: [URL]) {
        documentProblem = nil
        showsHistory = false
        for url in urls where url.isFileURL {
            reading += 1
            let chat = chatID
            Task {
                defer { reading -= 1 }
                do {
                    let d = try await ChatDocument.read(url)
                    // Not into a chat that was started meanwhile.
                    guard chat == chatID else { return }
                    documents.removeAll { $0.name == d.name }
                    documents.append(d)
                } catch { documentProblem = error.localizedDescription }
            }
        }
    }

    func detach(_ id: UUID) { documents.removeAll { $0.id == id } }

    // MARK: Forms

    func changeFill(_ exchange: UUID, _ item: Int, _ change: (inout ChatFillItem) -> Void) {
        update(exchange) { e in
            guard let i = e.fill.firstIndex(where: { $0.id == item }) else { return }
            change(&e.fill[i])
        }
    }

    /// Types the values the user kept into the page they were made for. Only ever from the button.
    func fill(_ id: UUID, in browser: Browser) async {
        guard let e = exchanges.first(where: { $0.id == id }), let form = e.form, !e.isFilling, !e.isFilled else { return }
        guard let tab = browser.library.allTabs.first(where: { $0.id == form.tab }) else {
            update(id) { $0.fillProblem = String(localized: "That page’s tab is closed. Ask again to fill in the one in front.") }
            return
        }
        update(id) { $0.isFilling = true; $0.fillProblem = nil }
        do {
            let problems = try await form.fill(e.fill.filter(\.isOn), on: browser.controller(for: tab).page)
            update(id) {
                for i in $0.fill.indices { $0.fill[i].problem = problems[$0.fill[i].id] }
                $0.isFilling = false
                $0.isFilled = true
            }
            save()
        } catch {
            update(id) { $0.isFilling = false; $0.fillProblem = error.localizedDescription }
        }
    }

    /// Asks the last question again, with whichever AI is picked now.
    func retry(in browser: Browser) {
        guard !isRunning, let last = exchanges.last else { return }
        // From the history, only the names are left: say so rather than answer without them.
        let missing = last.documentNames.filter { name in !(last.documents + documents).contains { $0.name == name } }
        guard missing.isEmpty else {
            documentProblem = String(localized: "Add \(missing.map { "“\($0)”" }.formatted(.list(type: .and))) again first. Chats keep a document’s name, not its text.")
            return
        }
        exchanges.removeLast()
        ask(last.question, in: browser, documents: last.documents.isEmpty ? nil : last.documents)
    }

    func ask(_ text: String, in browser: Browser, documents given: [ChatDocument]? = nil) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, reading == 0 else { return }
        window = browser
        if isRunning { queue.append(ChatQueued(text: question)); return }
        if let i = exchanges.firstIndex(where: { $0.id == editing }) { exchanges.removeSubrange(i...) }
        editing = nil
        documentProblem = nil
        let documents = given ?? documents
        let settings = ChatSettings.shared
        let service = settings.service
        let model = settings.model(for: service)
        let tab = browser.currentTab
        // Also in a private Space where no page is open yet.
        let isPrivate = tab?.isPrivate == true || browser.currentSpace.isPrivate
        var exchange = ChatExchange(question: question, service: service, modelName: model?.name ?? service.title)
        exchange.isPrivate = isPrivate
        exchange.documents = documents
        exchange.documentNames = documents.map(\.name)
        let called = ChatSkills.shared.called(in: question)
        exchange.skill = called?.skill.name
        let asked = called.map { "Follow this skill, instructions I wrote for this kind of task:\n<skill name=\"\($0.skill.name)\">\n\($0.skill.instructions)\n</skill>\n\n\($0.rest.isEmpty ? String(localized: "Do it now.") : $0.rest)" } ?? question
        let named = mentions
        mentions = []
        let id = exchange.id
        // Text from a private tab stays on this Mac, and so does what was said about it.
        let history = exchanges.filter { !$0.answer.isEmpty && $0.error == nil && (service.staysOnMac || !$0.isPrivate) }
            .suffix(10).flatMap { [ChatTurn(role: .user, text: $0.question), ChatTurn(role: .assistant, text: $0.fullAnswer)] }
        let wantsPage = includesPage && Self.canRead(tab?.url) && (service.staysOnMac || !isPrivate)
        let engine: (any EnginePage)? = wantsPage ? tab.flatMap { browser.controller(for: $0).page } : nil
        withAnimation(Motion.snappy) { exchanges.append(exchange) }

        task = Task { [weak self] in
            do {
                var documents = documents
                for m in named {
                    documents += await Self.read(m, in: browser.library, withPrivate: service.staysOnMac)
                    self?.update(id) { $0.documentNames.append(m.title) }
                }
                try Task.checkCancellation()
                var page: ChatPage?
                var form: ChatForm?
                if let engine, let tab {
                    page = await Self.read(engine)
                    if ChatForm.isAsked(question) { form = await ChatForm.read(engine, tab: tab.id) }
                    try Task.checkCancellation()
                    self?.update(id) { $0.pageTitle = page.map { $0.title.isEmpty ? $0.url : $0.title }; $0.pageSite = page.flatMap { ChatExchange.site($0.url) }; $0.pageProblem = page == nil; $0.form = form }
                }
                var api: ChatAPI?
                if service != .apple, !ChatSettings.shared.hasKey(service) {
                    api = ChatAPI(service: service, key: "")
                } else if service != .apple {
                    // The keychain can stop to ask for permission, so not on the main thread.
                    let key = await Task.detached { ChatKeychain.key(for: service) }.value
                    try Task.checkCancellation()
                    guard let key else { throw ChatError(String(localized: "Browsa couldn’t read your \(service.title) key. Add it again on Chat’s page in the Library."), isKeyProblem: true) }
                    api = ChatAPI(service: service, key: key)
                }
                var budget = service == .apple ? AppleChat.budget : service.local != nil ? ChatPage.localBudget : ChatPage.cloudBudget
                var turns = history
                let modelID = model?.id ?? service.preferredModel
                // What's private stays here, so nothing that could carry it elsewhere. A form has its own way.
                var tools: ChatTools?
                if let self, api != nil, form == nil, !isPrivate, usesTools, !ChatSettings.shared.withoutTools.contains(modelID) {
                    tools = await ChatTools(session: self, exchange: id, browser: browser, service: service)
                }
                let hasMaterial = page != nil || !documents.isEmpty || !turns.isEmpty
                let about = ChatPrompt.instructions(hasMaterial: hasMaterial) + (tools == nil ? ChatPrompt.withoutTools : ChatPrompt.withTools)
                    + " Today is \(Date.now.formatted(date: .complete, time: .shortened))." + (tools == nil ? "" : ChatSkills.shared.list)
                // Text can take more room than guessed (Japanese, code): try again with less, twice.
                for attempt in 0... {
                    let (prompt, isPart) = form?.prompt(question, documents: documents, budget: budget)
                        ?? ChatPrompt.question(asked, page: page, documents: documents, budget: budget)
                    self?.update(id) { $0.isPart = isPart }
                    do {
                        if let api {
                            let past = turns.map { $0.role == .user ? ChatEntry.user($0.text) : .assistant($0.text) }
                            try await self?.converse(id, past + [.user(prompt)], api: api, model: modelID, instructions: about, tools: tools)
                        } else {
                            for try await text in AppleChat.answer(prompt, history: turns, instructions: ChatPrompt.instructions(hasMaterial: hasMaterial) + ChatPrompt.withoutTools) {
                                self?.update(id) { $0.answer = text }
                            }
                        }
                        break
                    } catch let error as ChatError where error.isRefusedRequest && service.local != nil && tools?.hasRun == false {
                        // Many local models can't use tools. Ask the same again, plainly.
                        tools = nil
                        ChatSettings.shared.withoutTools.insert(modelID)
                    } catch let error as ChatError where error.isTooLong && attempt < 2 && tools?.hasRun != true {
                        budget /= 2
                        turns = []
                    }
                }
                self?.finish(id)
            } catch {
                let cancelled = error is CancellationError || Task.isCancelled
                self?.update(id) {
                    $0.isRunning = false
                    if !cancelled { $0.error = error as? ChatError ?? ChatError(error.localizedDescription) }
                }
                if !cancelled, let self {
                    // The rest of the queue would most likely fail too.
                    if !queue.isEmpty { isPaused = true }
                    onFinish?(self)
                }
            }
        }
    }

    func update(_ id: UUID?, _ change: (inout ChatExchange) -> Void) {
        guard let i = exchanges.lastIndex(where: { $0.id == id }) else { return }
        // On a copy: `change` may look at the conversation, which Swift doesn't allow while it's being changed.
        var e = exchanges[i]
        change(&e)
        exchanges[i] = e
    }

    /// One answer, in as many steps as it takes: the AI says something or asks for tools, Browsa runs them, and
    /// the AI goes on with what they gave.
    private func converse(_ id: UUID, _ start: [ChatEntry], api: ChatAPI, model: String, instructions: String, tools: ChatTools?) async throws {
        var entries = start
        var written = ""
        var pauses = 0
        for _ in 0..<ChatTools.mostSteps {
            try await waitWhilePaused()
            let before = written
            let reply = try await api.step(entries, model: model, instructions: instructions, tools: tools?.specs ?? []) { [weak self] text in
                await self?.show(before + text, in: id)
            }
            written = before + reply.text
            update(id) { $0.answer = written }
            if !reply.text.isEmpty { written += "\n\n" }
            entries.append(.reply(reply))
            switch reply.stop {
            case .done, .failed: return
            case .cutOff:
                update(id) { $0.answer += "\n\n(The answer was cut off: it got too long.)" }
                return
            case .paused:
                pauses += 1
                if pauses > 5 { return }
            case .tools:
                guard let tools else { return }
                var results: [ChatToolResult] = []
                for call in reply.calls {
                    try await waitWhilePaused()
                    results.append(await tools.run(call))
                    try Task.checkCancellation()
                }
                entries.append(.results(results))
            }
        }
        update(id) { $0.answer = written + String(localized: "I stopped here: this took more steps than I take for one question. Say “go on” to continue.") }
    }

    @ObservationIgnored private var lastShown = ContinuousClock.now
    /// Words can come in a hundred times a second; drawing them twenty times looks the same. `converse` shows the
    /// last ones itself.
    private func show(_ text: String, in id: UUID) {
        guard lastShown.duration(to: .now) > .milliseconds(50) else { return }
        lastShown = .now
        update(id) { $0.answer = text }
    }

    func noteStep(_ exchange: UUID, _ step: ChatStep) {
        update(exchange) { e in
            if let i = e.steps?.firstIndex(where: { $0.id == step.id }) { e.steps?[i] = step } else { e.steps = (e.steps ?? []) + [step] }
        }
    }

    /// The text of the tabs behind a mention. A sleeping one is loaded first.
    private static func read(_ m: ChatMention, in library: Library, withPrivate: Bool) async -> [ChatDocument] {
        var out: [ChatDocument] = []
        for tab in m.tabs.prefix(12).compactMap({ library.tab(id: $0) }) where canRead(tab.url) && (withPrivate || !tab.isPrivate) {
            guard let bridge = library.agents else { break }
            let engine: any EnginePage = library.controller(for: tab).page
            await BrowserAgentTools.loaded(tab, bridge)
            if Task.isCancelled { break }
            guard let page = await read(engine) else { continue }
            out.append(ChatDocument(name: tab.displayTitle, text: "Address: \(page.url)\n\n\(page.text)"))
        }
        return out
    }

    /// Web pages only, not Browsa's own pages or a new tab.
    static func canRead(_ url: URL?) -> Bool { ["http", "https", "file"].contains(url?.scheme?.lowercased() ?? "") }

    /// The page's visible text and what's selected. Read in the agents' own script world, so the page can't
    /// see it happen or change the script.
    private static func read(_ page: any EnginePage) async -> ChatPage? {
        let raw = try? await page.evaluate("""
        const text = (document.body?.innerText || '').replace(/\\n{3,}/g, '\\n\\n');
        return { title: document.title, url: location.origin + location.pathname, text: text.slice(0, 400000),
                 selection: String(getSelection() || '').slice(0, 20000) };
        """, inWorld: BrowserAgentTools.world)
        guard let o = raw as? [String: Any], let text = o["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ChatPage(title: o["title"] as? String ?? "", url: o["url"] as? String ?? "", text: text,
                        selection: o["selection"] as? String ?? "")
    }
}
