import SwiftUI
import AppKit
import BrowserCore

/// The Chat page of the right panel: ask about the page in front, or anything else.
struct ChatPanel: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let session = ChatSession.session(for: browser)
        ChatView(session: session)
            .panelTitleButtons { ChatHeaderButtons(session: session) }
    }
}

/// Earlier chats, a tab of its own, a new chat: over the panel. A chat tab has its own, beside its list of chats.
struct ChatHeaderButtons: View {
    @Environment(Browser.self) private var browser
    let session: ChatSession

    var body: some View {
        PanelIconButton(symbol: "clock.arrow.circlepath", help: session.showsHistory ? String(localized: "Back to Chat") : String(localized: "Earlier Chats"), size: 13) {
            withAnimation(Motion.snappy) { session.showsHistory.toggle() }
        }
        .background(.primary.opacity(session.showsHistory ? 0.1 : 0), in: .circle)
        PanelIconButton(symbol: "arrow.up.left.and.arrow.down.right", help: String(localized: "Open in a Tab"), size: 12) { browser.moveChatToTab() }
        if !session.exchanges.isEmpty || session.showsHistory {
            PanelIconButton(symbol: "square.and.pencil", help: String(localized: "New Chat"), size: 13) {
                withAnimation(Motion.snappy) { session.clear() }
            }
            .transition(.opacity)
        }
    }
}

/// A conversation, in the panel or in a tab.
struct ChatView: View {
    @Environment(Browser.self) private var browser
    let session: ChatSession
    /// Filling a tab: a centred column, a bigger box, and a start screen of its own.
    var isWide = false
    /// The last chats on the start screen; not when they're already listed beside it.
    var showsRecent = true
    @State private var isDropping = false
    static let column: CGFloat = 760

    var body: some View {
        VStack(spacing: 0) {
            if session.showsHistory {
                ChatHistoryList(session: session) { r in withAnimation(Motion.snappy) { session.open(r) } }
            } else if session.exchanges.isEmpty, isWide {
                ChatWideStart(session: session, showsRecent: showsRecent)
            } else if session.exchanges.isEmpty {
                ChatStart(session: session)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(session.exchanges) { e in
                            ChatExchangeView(exchange: e, isLast: e.id == session.exchanges.last?.id, session: session)
                        }
                    }
                    .padding(12)
                    // The scroll bar stays at the page's edge.
                    .frame(maxWidth: isWide ? Self.column : .infinity)
                    .frame(maxWidth: .infinity)
                }
                // Stays at the newest words while an answer grows, unless you scrolled up to read.
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
            }
            if !session.showsHistory, !(isWide && session.exchanges.isEmpty) {
                VStack(spacing: 0) {
                    if let approval = session.approval { ChatApprovalCard(approval: approval, session: session) }
                    if !session.queue.isEmpty { ChatQueueList(session: session) }
                    ChatComposer(session: session, isWide: isWide)
                }
                .frame(maxWidth: isWide ? Self.column : .infinity)
                .padding(.bottom, isWide ? 8 : 0)
            }
        }
        .frame(maxWidth: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            session.attach(files)
            return !files.isEmpty
        } isTargeted: { over in withAnimation(Motion.snappy) { isDropping = over } }
        .overlay {
            if isDropping {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
                    .padding(6).allowsHitTesting(false)
            }
        }
        // Links in an answer open in a tab here. Only web links: an answer can hold anything.
        .environment(\.openURL, OpenURLAction { url in
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
            _ = browser.newTab(url: url, source: .link)
            return .handled
        })
    }
}

/// Before the first question: what it can do, and a few questions ready to ask.
private struct ChatStart: View {
    @Environment(Browser.self) private var browser
    let session: ChatSession
    private var settings: ChatSettings { .shared }

    var body: some View {
        if settings.service == .apple, let problem = AppleChat.problem {
            PanelEmptyState(title: String(localized: "Add an AI to Chat"), symbol: "sparkles",
                            message: problem + String(localized: " Or use your own Claude, ChatGPT, Gemini or Mistral account.")) {
                Button("Add an AI Service") { browser.library.openSettings(pane: "agents") }
            }
        } else {
            // Starts from the bottom, where you type: the suggestions sit right above the box.
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 20, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: settings.service.staysOnMac ? "lock.fill" : "arrow.up.forward").font(.system(size: 9, weight: .semibold))
                    }
                    .labelStyle(NoteLabelStyle())
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                VStack(spacing: 2) {
                    ForEach(suggestions, id: \.title) { s in
                        ChatSuggestionRow(title: s.title, symbol: s.symbol) {
                            if s.usesPage { session.includesPage = true }
                            session.ask(s.question ?? s.title, in: browser)
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private struct Suggestion { let title: String, symbol: String; var question: String?; var usesPage = false }

    private var hasPage: Bool {
        ChatSession.canRead(browser.currentTab?.url) && !(!settings.service.staysOnMac && browser.currentTab?.isPrivate == true)
    }

    private var title: String {
        !session.documents.isEmpty ? (session.documents.count == 1 ? String(localized: "Ask about this document") : String(localized: "Ask about these documents"))
            : hasPage ? String(localized: "Ask about this page") : String(localized: "What’s on your mind?")
    }

    private var suggestions: [Suggestion] {
        if !session.documents.isEmpty {
            let all = Suggestion(title: String(localized: "Summarize"), symbol: "text.alignleft", question: String(localized: "Summarize my documents"))
            guard session.includesPage, hasPage else { return [all] }
            return [all, Suggestion(title: String(localized: "Fill in this page’s form"), symbol: "square.and.pencil", question: String(localized: "Fill in this form with my documents"))]
        }
        guard hasPage else { return [] }
        return [Suggestion(title: String(localized: "Summarize this page"), symbol: "text.alignleft", usesPage: true),
                Suggestion(title: String(localized: "What are the key points?"), symbol: "list.bullet", usesPage: true),
                Suggestion(title: String(localized: "Explain this simply"), symbol: "lightbulb", usesPage: true)]
    }

    private var message: String {
        settings.service.staysOnMac ? String(localized: "Answered on this Mac. Nothing you ask leaves it, unless you let it use a site or app.")
            : browser.currentTab?.isPrivate == true ? String(localized: "Pages in private tabs aren’t sent to \(settings.service.title).")
            : session.documents.isEmpty ? String(localized: "Your question and the page’s text go to \(settings.service.company) when you ask.")
            : String(localized: "Your question, the documents’ text and the page’s go to \(settings.service.company) when you ask.")
    }
}

/// A chat tab before its first question: the box in the middle, things to start from under it, and the last chats.
private struct ChatWideStart: View {
    @Environment(Browser.self) private var browser
    let session: ChatSession
    var showsRecent = true
    private var settings: ChatSettings { .shared }

    private struct Starter: Identifiable { let id: String, title: String; var note = ""; var tabs: [BrowserTab] = []; let run: () -> Void }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Text(greeting).font(.system(size: 32, weight: .semibold)).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 6) {
                    ChatComposer(session: session, isWide: true)
                    Label(privacy, systemImage: settings.service.staysOnMac ? "lock.fill" : "arrow.up.forward")
                        .labelStyle(NoteLabelStyle())
                        .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                if settings.service == .apple, let problem = AppleChat.problem {
                    VStack(spacing: 10) {
                        Text(problem + String(localized: " Or use your own AI account.")).font(.callout).foregroundStyle(.secondary)
                        Button("Add an AI Service") { browser.library.openSettings(pane: "agents") }.buttonStyle(.glass).buttonBorderShape(.capsule)
                    }
                } else {
                    let lines = starters
                    VStack(spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { i, line in
                            if i > 0 { Divider().opacity(0.6).padding(.horizontal, 12) }
                            StarterRow(title: line.title, note: line.note, tabs: line.tabs, action: line.run)
                        }
                    }
                    .padding(.horizontal, 10)
                }
            }
            .frame(maxWidth: 700)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            // In the middle of the page, a little above it: the eye's own centre.
            .containerRelativeFrame(.vertical, alignment: .center) { h, _ in h * 0.92 }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var greeting: String {
        if !session.documents.isEmpty { return session.documents.count == 1 ? String(localized: "Ask about this document") : String(localized: "Ask about these documents") }
        return switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: String(localized: "Good morning. What’s first?")
        case 12..<18: String(localized: "What are you working on?")
        default: String(localized: "Good evening. What’s on your mind?")
        }
    }

    private var privacy: String {
        settings.service.staysOnMac ? String(localized: "Answered on this Mac. Nothing you ask leaves it, unless you let it use a site or app.")
            : String(localized: "Your question, and what you add to it, goes to \(settings.service.company) when you ask.")
    }

    /// Things to do with what's open, then the last chats.
    private var starters: [Starter] {
        let space = browser.currentSpace
        let open = space.allTabs.filter { ChatSession.canRead($0.url) && (settings.service.staysOnMac || !$0.isPrivate) }
        var out: [Starter] = []
        func add(_ tabs: [BrowserTab], title: String, id: UUID, symbol: String) {
            session.mention(ChatMention(id: id, title: title, symbol: symbol, tabs: tabs.map(\.id)))
        }
        if open.count > 1 {
            out.append(Starter(id: "tabs", title: String(localized: "Sum up my open tabs"), tabs: open) {
                add(open, title: String(localized: "All tabs in \(space.name)"), id: space.id, symbol: "square.on.square")
                session.ask(String(localized: "Sum up my open tabs, grouped by what they’re about."), in: browser)
            })
        }
        if let folder = space.todayFolders.first(where: { !space.tabs(inTodayFolder: $0.id).isEmpty }) {
            let tabs = space.tabs(inTodayFolder: folder.id).filter { t in open.contains { $0.id == t.id } }
            if !tabs.isEmpty {
                out.append(Starter(id: "folder", title: String(localized: "Ask about \(folder.name)"), tabs: tabs) {
                    withAnimation(Motion.snappy) { add(tabs, title: folder.name, id: folder.id, symbol: folder.symbol ?? "folder") }
                })
            }
        }
        for skill in ChatSkills.shared.skills.prefix(1) {
            out.append(Starter(id: "skill", title: skill.name, note: String(localized: "Skill")) { session.draft = "/\(skill.name) " })
        }
        for r in (showsRecent ? ChatHistory.shared.records : []).filter({ $0.id != session.chatID }).sorted(by: { $0.updated > $1.updated }).prefix(3) {
            out.append(Starter(id: r.id.uuidString, title: r.title, note: r.updated.formatted(.relative(presentation: .named))) {
                withAnimation(Motion.snappy) { session.load(r) }
            })
        }
        return out
    }
}

/// One line to start from: words on the left, and on the right the sites it's about, or when it was.
private struct StarterRow: View {
    let title: String, note: String
    let tabs: [BrowserTab]
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title).font(.system(size: 14)).lineLimit(1)
                Spacer(minLength: 12)
                if tabs.isEmpty {
                    Text(note).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    HStack(spacing: 6) {
                        ForEach(tabs.prefix(5)) { TabIcon(tab: $0, size: 16) }
                        if tabs.count > 5 { Text("+\(tabs.count - 5)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.primary.opacity(hovering ? 1 : 0.85))
            .padding(.horizontal, 12).frame(height: 42)
            .background(.primary.opacity(hovering ? 0.07 : 0), in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

private struct NoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) { configuration.icon; configuration.title }
    }
}

/// A question ready to ask, as a full-width row.
private struct ChatSuggestionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 18)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

// MARK: - Conversation

/// From the bottom of a question's bubble down, with a bend to the left into the middle of each line under
/// it. One path, because it's see-through: two that overlap would show darker where they meet.
private struct PageThread: Shape {
    /// Lines of text, each under 7 points of space.
    let lines: Int
    static let space: CGFloat = 7

    func path(in r: CGRect) -> Path {
        let line = r.height / CGFloat(max(lines, 1)), bend = min(7, r.width)
        var p = Path()
        for i in 0..<lines {
            let y = r.minY + CGFloat(i) * line + Self.space + (line - Self.space) / 2
            p.move(to: CGPoint(x: r.maxX, y: r.minY + 2))
            p.addLine(to: CGPoint(x: r.maxX, y: y - bend))
            p.addQuadCurve(to: CGPoint(x: r.maxX - bend, y: y), control: CGPoint(x: r.maxX, y: y))
            p.addLine(to: CGPoint(x: r.minX, y: y))
        }
        // The outline of all of it, filled once.
        return p.strokedPath(StrokeStyle(lineWidth: 1.5, lineCap: .round)).normalized(eoFill: false)
    }
}

private struct ChatExchangeView: View {
    @Environment(Browser.self) private var browser
    let exchange: ChatExchange
    let isLast: Bool
    let session: ChatSession
    /// Words that arrived are still being shown.
    @State private var isWriting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(exchange.question)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.primary.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("You asked: \(exchange.question)")
                if !context.isEmpty {
                    // Hang from the question by a thread: the page and documents it was asked about. On the right,
                    // where the bubble always ends, however long any of them is.
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(Array(context.enumerated()), id: \.offset) { _, line in
                            Label { Text(line.text) } icon: {
                                if let site = line.site { FaviconView(url: site, size: 13, isPrivate: exchange.isPrivate) } else { Image(systemName: line.symbol) }
                            }
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .frame(height: 14).padding(.top, PageThread.space)
                        }
                    }
                    .padding(.trailing, 32)
                    .overlay(alignment: .trailing) {
                        PageThread(lines: context.count).fill(.tertiary)
                            .frame(width: 10).padding(.trailing, 16)
                            .accessibilityHidden(true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 32)
            .contextMenu {
                Button("Edit Question", systemImage: "pencil") { withAnimation(Motion.snappy) { session.edit(exchange.id) } }.disabled(session.isRunning)
                Button("Copy Question", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(exchange.question, forType: .string)
                }
            }

            if let steps = exchange.steps, !steps.isEmpty { ChatSteps(steps: steps, isRunning: exchange.isRunning) }

            if !words.isEmpty {
                ChatLiveAnswer(text: words, isRunning: exchange.isRunning, isWriting: $isWriting)
            } else if !exchange.isRunning, exchange.error == nil, exchange.fill.isEmpty {
                Text("Stopped").font(.callout).foregroundStyle(.secondary)
            }

            // One orb from the question to the last word: big while it thinks, then small under the words.
            if isBusy {
                HStack(spacing: 10) {
                    ThinkingOrb(isPaused: session.isPaused || session.approval != nil)
                        .scaleEffect(words.isEmpty ? 1 : 0.64, anchor: .leading)
                    if words.isEmpty {
                        Text(session.approval != nil ? String(localized: "Waiting for your answer") : session.isPaused ? String(localized: "Paused") : String(localized: "\(exchange.service.title) is thinking…"))
                            .font(.callout).foregroundStyle(.secondary)
                            .transition(.asymmetric(insertion: .opacity, removal: .identity))
                    }
                }
                .padding(.leading, words.isEmpty ? 0 : 2)
                .accessibilityElement(children: .combine)
                .transition(.opacity.combined(with: .scale(scale: 0.4, anchor: .leading)))
            }

            if !exchange.fill.isEmpty { ChatFillCard(exchange: exchange, session: session) }

            if let error = exchange.error {
                VStack(alignment: .leading, spacing: 8) {
                    Label(error.message, systemImage: "exclamationmark.triangle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if isLast { Button("Try Again") { session.retry(in: browser) } }
                        if error.isKeyProblem { Button("Open Settings") { browser.library.openSettings(pane: "agents") } }
                    }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelCard()
            } else if !isBusy {
                HStack(spacing: 4) {
                    if !exchange.answer.isEmpty {
                        PanelIconButton(symbol: "doc.on.doc", help: String(localized: "Copy Answer"), size: 11) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(exchange.fullAnswer, forType: .string)
                            browser.showToast(String(localized: "Answer copied"))
                        }
                    }
                    PanelIconButton(symbol: "pencil", help: String(localized: "Edit Question"), size: 11) { withAnimation(Motion.snappy) { session.edit(exchange.id) } }
                    if isLast {
                        PanelIconButton(symbol: "arrow.clockwise", help: String(localized: "Answer Again"), size: 11) { session.retry(in: browser) }
                    }
                    Text(exchange.modelName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, -5)
                .transition(.opacity)
            }
        }
        .animation(Motion.smooth, value: words.isEmpty)
        .animation(Motion.smooth, value: isBusy)
        // A new question comes up from the box it was typed in.
        .transition(.asymmetric(insertion: .offset(y: Motion.reduced ? 0 : 36).combined(with: .opacity), removal: .opacity))
    }

    /// Until the last word is on the screen, which is a moment after the last one arrived.
    private var isBusy: Bool { exchange.isRunning || isWriting && !words.isEmpty }

    /// What went with the question.
    private var context: [(text: String, symbol: String, site: URL?)] {
        var out: [(String, String, URL?)] = []
        if exchange.pageProblem { out.append((String(localized: "Couldn’t read this page"), "exclamationmark.triangle", nil)) }
        if let title = exchange.pageTitle { out.append((exchange.isPart ? String(localized: "Parts of \(title)") : title, "doc.text", exchange.pageSite)) }
        if let skill = exchange.skill { out.append(("Skill: \(skill)", "book", nil)) }
        return out + exchange.documentNames.map { ($0, "paperclip", nil) }
    }

    /// A form's values are shown once they're all in and checked.
    private var words: String { exchange.isRunning && exchange.form != nil ? "" : exchange.answer }
}

/// An answer's Markdown: headings, lists, code and paragraphs. Pictures are never loaded, only named.
struct ChatMarkdown: View {
    let text: String

    enum Block: Equatable {
        case paragraph(String), heading(String), item(marker: String, text: String, depth: Int), code(String), rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Compared, so while an answer comes in only the block being written is made again.
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { BlockView(block: $1).equatable() }
        }
        .font(.system(size: 13))
        .lineSpacing(2)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    struct BlockView: View, Equatable {
        let block: Block
        /// How far the writing is, in letters; nil shows all of it.
        var seen: Double?

        /// The words so far. The newest are still fading in, and the one being written has its room already, so
        /// it never starts on one line and ends on the next.
        private func inline(_ s: String) -> AttributedString {
            var out = ChatMarkdown.inline(s)
            guard let seen else { return out }
            let count = out.characters.count
            guard Int(seen) < count + Int(ChatLiveAnswer.fade) else { return out }
            var end = out.characters.index(out.startIndex, offsetBy: min(count, max(0, Int(seen))))
            while end < out.endIndex, !out.characters[end].isWhitespace { end = out.characters.index(after: end) }
            out.removeSubrange(end..<out.endIndex)
            let shown = out.characters.count, first = max(0, Int(seen - ChatLiveAnswer.fade))
            guard first < shown else { return out }
            var i = out.characters.index(out.startIndex, offsetBy: first)
            for n in first..<shown {
                let next = out.characters.index(after: i)
                out[i..<next].foregroundColor = Color.primary.opacity(min(max((seen - Double(n)) / ChatLiveAnswer.fade, 0), 1))
                i = next
            }
            return out
        }

        var body: some View {
            switch block {
            case .paragraph(let s): Text(inline(s)).fixedSize(horizontal: false, vertical: true)
            case .heading(let s):
                Text(inline(s)).fontWeight(.semibold).padding(.top, 4)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            case .item(let marker, let s, let depth):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(marker).foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 12, alignment: .trailing)
                    Text(inline(s)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(depth) * 14)
            case .code(let s):
                ScrollView(.horizontal) {
                    Text(verbatim: s).font(.system(size: 11, design: .monospaced)).padding(10)
                }
                .panelCard(cornerRadius: 8)
            case .rule: Divider()
            }
        }
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    static func blocks(_ text: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code { out.append(.code(lines.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            let depth = min(3, line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2)
            if trimmed.isEmpty {
                flush()
            } else if let m = trimmed.wholeMatch(of: /#{1,6}\s+(.+?)\s*#*/) {
                flush(); out.append(.heading(String(m.1)))
            } else if trimmed.wholeMatch(of: /(\*\s*){3,}|(-\s*){3,}|(_\s*){3,}/) != nil {
                flush(); out.append(.rule)
            } else if let m = trimmed.wholeMatch(of: /[-*+•]\s+(.+)/) {
                flush(); out.append(.item(marker: "•", text: String(m.1), depth: depth))
            } else if let m = trimmed.wholeMatch(of: /(\d{1,3})[.)]\s+(.+)/) {
                flush(); out.append(.item(marker: "\(m.1).", text: String(m.2), depth: depth))
            } else {
                paragraph.append(trimmed)
            }
        }
        flush()
        // Still being written: show the code so far.
        if let code, !code.isEmpty { out.append(.code(code.joined(separator: "\n"))) }
        return out
    }
}

/// An answer while it's written. Services send words in bursts; here they come at an even pace, each fading in, and
/// the room for a new line opens instead of jumping. An answer from the history is simply there.
struct ChatLiveAnswer: View {
    let text: String
    let isRunning: Bool
    @Binding var isWriting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Letters that are still fading in.
    static let fade = 26.0

    private struct Part: Equatable { let block: ChatMarkdown.Block, start: Int, length: Int }
    @State private var parts: [Part] = []
    @State private var seen = 0.0
    @State private var height: CGFloat?
    @State private var isLive = false
    /// More words may come. Kept here because `write` runs with the `isRunning` it started with.
    @State private var isArriving = true

    private var total: Int { parts.last.map { $0.start + $0.length } ?? 0 }

    var body: some View {
        Group {
            if isLive {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(parts.prefix { Double($0.start) <= seen }.enumerated()), id: \.offset) { _, part in
                        // Finished ones stay equal, so only the one being written is drawn again.
                        ChatMarkdown.BlockView(block: part.block, seen: min(seen - Double(part.start), Double(part.length) + Self.fade)).equatable()
                    }
                }
                .font(.system(size: 13)).lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if height == nil { height = h } else { withAnimation(.smooth(duration: 0.3)) { height = h } }
                }
                .frame(height: height, alignment: .top)
                // A new line shows as room for it opens, so it's never under the orb.
                .mask { Rectangle().padding(.horizontal, -20).padding(.bottom, -2) }
                .accessibilityElement(children: .ignore).accessibilityLabel(text)
            } else {
                ChatMarkdown(text: text)
            }
        }
        .onAppear {
            guard isRunning, !reduceMotion else { return }
            isLive = true
            isWriting = true
            take()
        }
        .onChange(of: text) { take() }
        .onChange(of: isRunning) { take() }
        .task(id: isLive) { if isLive { await write() } }
        .onDisappear { isWriting = false }
    }

    /// What has arrived, up to the last whole word, with the bold that isn't closed yet closed.
    private func take() {
        guard isLive else { return }
        isArriving = isRunning
        var s = text
        if isRunning {
            s = String(s[..<(s.lastIndex(where: \.isWhitespace) ?? s.startIndex)])
            // A line with only its marker so far ("-", "2.", "##") would show as text for a moment.
            var lines = s.components(separatedBy: "\n")
            if let last = lines.last, last.allSatisfy({ " \t-*+•#.)`0123456789".contains($0) }), !last.contains("```") { lines.removeLast() }
            if let last = lines.last, last.components(separatedBy: "**").count % 2 == 0 { lines[lines.count - 1] = last + "**" }
            s = lines.joined(separator: "\n")
        }
        var out: [Part] = [], start = 0
        for (i, block) in ChatMarkdown.blocks(s).enumerated() {
            let length = i < parts.count && parts[i].block == block ? parts[i].length : block.length
            out.append(Part(block: block, start: start, length: length))
            start += length
        }
        parts = out
    }

    /// Follows what arrived: steady when it keeps up, faster the further it is behind.
    private func write() async {
        var last = ContinuousClock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            let now = ContinuousClock.now, dt = min((now - last) / .seconds(1), 0.1)
            last = now
            let end = Double(total) + Self.fade, behind = end - seen
            if behind > 0 {
                seen = min(end, seen + max(isArriving ? 30 : 90, behind * 2.4) * dt)
            } else if !isArriving {
                // All there: hand over to the plain view, where words can be selected.
                isLive = false
                isWriting = false
                return
            }
        }
    }
}

extension ChatMarkdown.Block {
    /// How many letters it shows.
    fileprivate var length: Int {
        switch self {
        case .paragraph(let s), .heading(let s), .item(_, let s, _): ChatMarkdown.inline(s).characters.count
        case .code, .rule: 1
        }
    }
}

// MARK: - Composer

private struct ChatComposer: View {
    @Environment(Browser.self) private var browser
    @Bindable var session: ChatSession
    var isWide = false
    @FocusState private var focused: Bool
    @State private var isPicking = false

    private var settings: ChatSettings { .shared }
    /// While an answer is being made, the next question joins the queue.
    private var canSend: Bool {
        !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && session.reading == 0 && !(settings.service == .apple && AppleChat.problem != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The page on a line of its own, its name cut short rather than its close button; documents under it.
            if session.editing != nil {
                HStack(spacing: 5) {
                    Image(systemName: "pencil"); Text("Editing: what came after it goes")
                    Spacer()
                    Button("Cancel") { withAnimation(Motion.snappy) { session.cancelEdit() } }.buttonStyle(.plain).fontWeight(.medium)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            pageChip
            if !session.mentions.isEmpty {
                ScrollView(.horizontal) { HStack(spacing: 5) { ForEach(session.mentions) { mentionChip($0) } } }.scrollIndicators(.hidden)
            }
            if !picks.isEmpty { ChatPickList(picks: picks) { take($0) } }
            if !session.documents.isEmpty || session.reading > 0 {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(session.documents) { documentChip($0) }
                        if session.reading > 0 { ProgressView().controlSize(.mini).padding(.horizontal, 6).help("Reading the document") }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let problem = session.documentProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField(session.exchanges.isEmpty ? String(localized: "Ask anything…") : String(localized: "Ask a follow-up…"), text: $session.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: isWide ? 15 : 13))
                .lineLimit(isWide && session.exchanges.isEmpty ? 2...10 : 1...8)
                .padding(.horizontal, 2).padding(.vertical, 2)
                .focused($focused)
                .onSubmit { if let first = picks.first { take(first) } else { send() } }
                .accessibilityLabel("Question")
            HStack(spacing: 4) {
                ChatModelMenu(isWide: isWide)
                Spacer(minLength: 4)
                ChatPlusMenu(session: session, isWide: isWide) { isPicking = true }
                PanelIconButton(symbol: "mic", help: String(localized: "Dictate"), size: isWide ? 16 : 12, box: isWide ? 32 : 22) {
                    focused = true
                    // The Mac's own dictation, into the box.
                    DispatchQueue.main.async { NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil) }
                }
                if session.isRunning || !session.queue.isEmpty {
                    PanelIconButton(symbol: session.isPaused ? "play.fill" : "pause.fill",
                                    help: session.isPaused ? String(localized: "Go On") : String(localized: "Pause Before the Next Step"), size: isWide ? 14 : 11, box: isWide ? 32 : 22) { session.isPaused.toggle() }
                }
                sendButton
            }
            // The text box's typing cursor reached down to the buttons.
            .pointerStyle(.link)
        }
        .padding(isWide ? 14 : 10)
        .background { if isWide { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.regularMaterial).overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.background.opacity(0.5)) } } }
        .panelField(focused: focused, cornerRadius: isWide ? 20 : 18)
        .shadow(color: .black.opacity(isWide ? 0.14 : 0), radius: 18, y: 8)
        .contentShape(.rect)
        .onTapGesture { focused = true }
        .padding(10)
        .onAppear { focused = true }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: ChatDocument.types, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): session.attach(urls)
            case .failure(let error): session.documentProblem = error.localizedDescription
            }
            focused = true
        }
        // New Chat: ready to type the first question.
        .onChange(of: session.exchanges.isEmpty) { _, empty in if empty { focused = true } }
    }

    /// The page that goes with the question, and the switch to leave it out.
    @ViewBuilder private var pageChip: some View {
        if let tab = browser.currentTab, let url = tab.url, ChatSession.canRead(url) {
            let blocked = tab.isPrivate && !settings.service.staysOnMac
            let on = session.includesPage && !blocked
            Button { withAnimation(Motion.snappy) { session.includesPage.toggle() } } label: {
                HStack(spacing: 5) {
                    if on {
                        // Round, and as far from the chip's end as from its top and bottom.
                        TabIcon(tab: tab, size: 16).clipShape(.circle)
                    } else { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                    Text(blocked ? String(localized: "Private page not sent") : on ? tab.displayTitle : String(localized: "Add this page")).lineLimit(1).truncationMode(.tail)
                    if on { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }
                }
                .font(.caption)
                .foregroundStyle(on ? .primary : .secondary)
                .padding(.leading, on ? 3 : 8).padding(.trailing, 8).frame(height: 22)
                .background(.primary.opacity(0.07), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .disabled(blocked)
            .help(blocked ? String(localized: "Pages in private tabs only go to models on this Mac")
                  : on ? String(localized: "This page, and anything you select on it, goes with your question. Click to leave it out.") : String(localized: "Send this page with your question"))
            .accessibilityLabel(blocked ? String(localized: "Private page not sent") : String(localized: "Include this page"))
            .accessibilityValue(on ? String(localized: "On") : String(localized: "Off"))
        }
    }

    /// What "@" or "/" at the end of the box can still become.
    private var picks: [ChatPick] {
        guard focused, let word = session.draft.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last else { return [] }
        let rest = word.dropFirst().lowercased()
        func fits(_ s: String) -> Bool { rest.isEmpty || s.lowercased().contains(rest) }
        if word.hasPrefix("/"), session.draft == word {
            return ChatSkills.shared.skills.filter { fits($0.name) }.prefix(6).map { .skill($0.name, $0.about) }
        }
        guard word.hasPrefix("@") else { return [] }
        let space = browser.currentSpace
        let priv = settings.service.staysOnMac
        let tabs = browser.library.allTabs.filter { ChatSession.canRead($0.url) && (priv || !$0.isPrivate) }
        var out: [ChatPick] = []
        if fits(space.name), !space.isPrivate || priv {
            out.append(.mention(ChatMention(id: space.id, title: String(localized: "All tabs in \(space.name)"), symbol: "square.on.square", tabs: space.allTabs.map(\.id))))
        }
        for f in space.todayFolders + PinnedOutline.folders(space.pinnedLayout).compactMap { space.folder($0.id) } where fits(f.name) {
            let held = space.isTodayFolder(f.id) ? space.tabs(inTodayFolder: f.id).map(\.id) : Array(PinnedOutline.tabIDs(f.children))
            if !held.isEmpty { out.append(.mention(ChatMention(id: f.id, title: f.name, symbol: f.symbol ?? "folder", tabs: held))) }
        }
        for t in tabs where fits(t.displayTitle) || fits(t.url?.host() ?? "") {
            out.append(.mention(ChatMention(id: t.id, title: t.displayTitle, symbol: "globe", tabs: [t.id])))
        }
        return Array(out.prefix(7))
    }

    private func take(_ pick: ChatPick) {
        switch pick {
        case .skill(let name, _): session.draft = "/\(name) "
        case .mention(let m):
            let start = session.draft.lastIndex(where: \.isWhitespace).map { session.draft.index(after: $0) } ?? session.draft.startIndex
            session.draft.removeSubrange(start...)
            withAnimation(Motion.snappy) { session.mention(m) }
        }
        focused = true
    }

    private func mentionChip(_ m: ChatMention) -> some View {
        Button { withAnimation(Motion.snappy) { session.mentions.removeAll { $0.id == m.id } } } label: {
            HStack(spacing: 5) {
                Image(systemName: m.symbol).font(.system(size: 10, weight: .medium))
                Text(m.title).lineLimit(1).truncationMode(.tail).frame(maxWidth: 150)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.caption).fixedSize().padding(.horizontal, 8).frame(height: 22)
            .background(.primary.opacity(0.07), in: .capsule).contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(m.title)")
    }

    private func documentChip(_ d: ChatDocument) -> some View {
        Button { withAnimation(Motion.snappy) { session.detach(d.id) } } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text").font(.system(size: 10, weight: .medium))
                Text(d.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            }
            .font(.caption)
            .fixedSize()
            .padding(.horizontal, 8).frame(height: 22)
            .background(.primary.opacity(0.07), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("“\(d.name)” goes with your questions. Click to take it off.")
        .accessibilityLabel("Remove \(d.name)")
    }

    private var sendButton: some View {
        // Something typed while it answers: the button queues it instead of stopping.
        let running = session.isRunning && !canSend
        let active = running || canSend
        return Button { if running { session.stop() } else { send() } } label: {
            Image(systemName: running ? "stop.fill" : "arrow.up")
                .font(.system(size: (running ? 9 : 12) + (isWide ? 3 : 0), weight: .bold))
                .foregroundStyle(active ? Color.white : Color.secondary)
                .frame(width: isWide ? 32 : 24, height: isWide ? 32 : 24)
                .background(active ? (isWide ? SpacePalette.color(for: browser.currentSpace).mix(with: .black, by: 0.15) : Color.accentColor) : Color.primary.opacity(0.08), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!active)
        .help(running ? String(localized: "Stop") : session.isRunning ? String(localized: "Send After This Answer (Return)") : String(localized: "Send (Return)"))
        .accessibilityLabel(running ? String(localized: "Stop") : String(localized: "Send"))
    }

    private func send() {
        guard canSend else { return }
        session.ask(session.draft, in: browser)
        session.draft = ""
        focused = true
    }
}

/// Which AI answers, and the way to add more.
private struct ChatModelMenu: View {
    @Environment(Browser.self) private var browser
    var isWide = false
    private var settings: ChatSettings { .shared }

    var body: some View {
        Menu {
            Toggle(isOn: isPicked(.apple, nil)) { entry(.apple) }
            ForEach(settings.connected) { s in
                Menu {
                    ForEach(settings.models[s] ?? []) { m in Toggle(m.name, isOn: isPicked(s, m)) }
                } label: { entry(s) }
            }
            if settings.allowsServices {
                Divider()
                Button(settings.connected.isEmpty ? String(localized: "Add External Model…") : String(localized: "Manage External Models…")) {
                    browser.library.openSettings(pane: "agents")
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let logo = ChatLogos.shared.image(settings.service, size: isWide ? 18 : 14) { Image(nsImage: logo) }
                Text(title).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(isWide ? .system(size: 13, weight: .medium) : .caption.weight(.medium))
            .padding(.vertical, isWide ? 7 : 4)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .help("Choose which AI answers")
        .accessibilityLabel("AI")
        .task { await settings.refreshLocal() }
        .task(id: settings.connected) { await ChatLogos.shared.load(settings.connected) }
    }

    @ViewBuilder private func entry(_ s: ChatService) -> some View {
        if let logo = ChatLogos.shared.image(s, size: 16) {
            Label { Text(s.title) } icon: { Image(nsImage: logo) }.labelStyle(.titleAndIcon)
        } else {
            Text(s.title)
        }
    }

    private var title: String {
        settings.service == .apple ? String(localized: "Apple Intelligence") : settings.model(for: settings.service)?.name ?? settings.service.title
    }

    private func isPicked(_ s: ChatService, _ model: ChatModel?) -> Binding<Bool> {
        Binding(get: { settings.service == s && settings.model(for: s) == model },
                set: { _ in settings.pick(s, model: model?.id) })
    }
}

/// Each AI's logo at the size a menu wants, corners rounded. Siri's for Apple's own model; the others' come
/// from their sites, once.
@MainActor @Observable
final class ChatLogos {
    static let shared = ChatLogos()
    private var logos: [ChatService: NSImage] = [:]

    private init() { logos[.apple] = Bundle.main.image(forResource: "ai-siri"); logos[.omlx] = Bundle.main.image(forResource: "ai-omlx") }

    func load(_ services: [ChatService]) async {
        for s in services where logos[s] == nil {
            if let site = s.site, let image = await FaviconCache.load(site) { logos[s] = image }
        }
    }

    func image(_ service: ChatService, size: CGFloat) -> NSImage? {
        guard let logo = logos[service] else { return nil }
        // Drawn when shown, so it's sharp on any screen.
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: size * 0.23, yRadius: size * 0.23).addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            // A black shape with nothing behind it.
            if service == .llamaCpp { NSColor.white.setFill(); rect.fill() }
            logo.draw(in: rect)
            return true
        }
    }
}
