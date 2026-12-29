import AppKit
import BrowserCore
import BrowserEngine
import SwiftUI

/// A conversation in a tab of its own: browsa://chat/<its id>.
enum ChatTab {
    static func isChat(_ url: URL?) -> Bool { url?.scheme == "browsa" && url?.host() == "chat" }
    static func chatID(_ url: URL?) -> UUID? { isChat(url) ? url.flatMap { UUID(uuidString: $0.lastPathComponent) } : nil }
    static func url(_ id: UUID) -> URL { URL(string: "browsa://chat/\(id.uuidString)")! }
}

extension Browser {
    /// Opens a chat in a tab, or goes to the tab it's in. Nil starts a new one.
    @discardableResult
    func openChat(_ id: UUID? = nil, beside: Bool = false) -> BrowserTab {
        if let id, let open = library.allTabs.first(where: { ChatTab.chatID($0.url) == id }) { select(open); return open }
        let chat = id ?? UUID()
        let tab = openBuiltIn(ChatTab.url(chat), title: ChatHistory.shared.records.first { $0.id == chat }?.title ?? String(localized: "New Chat"), select: !beside)
        if let running = ChatSession.running(chat) { ChatSession.move(running, to: tab) }
        if beside { putBeside(tab) }
        return tab
    }

    /// The panel's conversation goes on in a tab; the panel closes.
    func moveChatToTab() {
        let session = ChatSession.session(for: self)
        let tab = openBuiltIn(ChatTab.url(session.chatID), title: session.exchanges.first?.question ?? String(localized: "New Chat"))
        session.showsHistory = false
        ChatSession.move(session, to: tab)
        if panel == "chat" { withAnimation(Motion.dock) { panel = nil } }
    }

}

/// A chat filling its tab.
struct ChatTabView: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab

    @Environment(\.colorScheme) private var scheme
    @State private var pointer: CGPoint?
    /// The earlier chats on the left: shown or hidden for every chat tab, until you change it.
    @AppStorage("chatTabShowsHistory") private var savedShowsHistory = false
    /// What's on screen. A change to a saved setting never animates, so the list slides on this and is saved after.
    @State private var showsHistory = UserDefaults.standard.bool(forKey: "chatTabShowsHistory")
    /// The same for a narrow pane of a split, where the list lies over the chat and goes once you've picked one.
    @State private var showsOver = false
    @State private var width: CGFloat = 1000
    private static let sidebarWidth: CGFloat = 248

    private var isNarrow: Bool { width < 720 }
    private var isListOpen: Bool { isNarrow ? showsOver : showsHistory }

    var body: some View {
        let session = ChatSession.session(for: tab)
        let starting = session.exchanges.isEmpty
        HStack(spacing: 0) {
            if isListOpen, !isNarrow { sidebar(session).transition(.move(edge: .leading)) }
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    if !starting { Text(tab.title).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
                    Spacer()
                }
                // Clear of the buttons in the corner.
                .padding(.leading, isListOpen && !isNarrow ? 16 : 76).padding(.trailing, 14).frame(height: 44)
                RelatedStrip(tab: tab) { item in
                    if let t = item.tab { session.mention(ChatMention(id: t.id, title: t.displayTitle, symbol: "globe", tabs: [t.id])) }
                    else { browser.newTab(url: item.url, source: .link) }
                }
                ChatView(session: session, isWide: true, showsRecent: !(isListOpen && !isNarrow))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { horizon(session, starting: starting) }
            .onContinuousHover { phase in
                if starting, case .active(let at) = phase { pointer = at } else if pointer != nil { pointer = nil }
            }
        }
        .overlay(alignment: .leading) {
            ZStack(alignment: .leading) {
                if isListOpen, isNarrow {
                    Color.black.opacity(0.18).contentShape(.rect).onTapGesture { toggleList() }.accessibilityHidden(true)
                        .transition(.opacity)
                    sidebar(session).background(.regularMaterial).transition(.move(edge: .leading))
                }
            }
        }
        // The list's button stays in one place. New Chat sits at the list's right edge, level with its rows, and
        // slides in beside the other button when the list is hidden.
        .overlay(alignment: .topLeading) {
            HStack(spacing: 2) {
                PanelIconButton(symbol: "sidebar.leading", help: isListOpen ? String(localized: "Hide Earlier Chats") : String(localized: "Show Earlier Chats"), size: 13, box: 28, isSquare: true) { toggleList() }
                if isListOpen {
                    // Here and not in the list, so it fades where it stands rather than sliding under the button.
                    Text("Chats").font(.system(size: 13, weight: .semibold)).padding(.leading, 6)
                        .accessibilityAddTraits(.isHeader)
                        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.12)),
                                                removal: .opacity.animation(.easeOut(duration: 0.08))))
                    Spacer(minLength: 0)
                }
                if isListOpen || !starting {
                    // The chat that's here stays in its tab: that's what the tabs are for.
                    PanelIconButton(symbol: "square.and.pencil", help: String(localized: "New Chat"), size: 13, box: 28, isSquare: true) {
                        if isNarrow { withAnimation(Motion.dock) { showsOver = false } }
                        browser.openChat()
                    }
                    .disabled(starting)
                    .opacity(starting ? 0.4 : 1)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: isListOpen ? Self.sidebarWidth : nil, height: 44, alignment: .leading)
        }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background { backdrop }
        // Changed in another chat tab.
        .onChange(of: savedShowsHistory) { _, saved in if saved != showsHistory { showsHistory = saved } }
        .task(id: ChatHistory.shared.records.count) { adopt(session) }
        .onChange(of: session.exchanges.first?.question) { _, q in rename(q) }
        .onChange(of: session.chatID) { _, id in tab.url = ChatTab.url(id); if session.exchanges.isEmpty { tab.title = String(localized: "New Chat") }; browser.library.scheduleSave() }
    }

    private func toggleList() {
        withAnimation(Motion.dock) { if isNarrow { showsOver.toggle() } else { showsHistory.toggle() } }
        if !isNarrow { savedShowsHistory = showsHistory }
    }

    private func sidebar(_ session: ChatSession) -> some View {
        VStack(spacing: 0) {
            // Room for the title and buttons, which lie on top.
            Color.clear.frame(height: 44)
            ChatHistoryList(session: session, isSidebar: true) { open($0, from: session) }
        }
        .frame(width: Self.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.primary.opacity(0.035))
        .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(0.08)).frame(width: 1) }
    }

    /// Here, or in its own tab when it's already open in one or this chat is still answering.
    private func open(_ record: ChatRecord, from session: ChatSession) {
        if isNarrow { withAnimation(Motion.dock) { showsOver = false } }
        guard record.id != session.chatID else { return }
        let isElsewhere = browser.library.allTabs.contains { ChatTab.chatID($0.url) == record.id }
        if isElsewhere || session.isRunning || !session.queue.isEmpty { browser.openChat(record.id) } else { withAnimation(Motion.snappy) { session.open(record) } }
    }

    private var space: Space { browser.space(containing: tab) ?? browser.currentSpace }

    /// A breath of the Space's colour behind it all, so long answers stay easy to read.
    private var backdrop: some View {
        let tint = SpacePalette.color(for: space)
        return ZStack {
            LinearGradient(colors: [tint.opacity(scheme == .dark ? 0.16 : 0.12), tint.opacity(0.03)], startPoint: .top, endPoint: .bottom)
            SurfaceGrain(amount: SpacePalette.grain(of: space))
        }
        .accessibilityHidden(true)
    }

    /// Browsa's orb under the chat itself before the first question, warming up as you type.
    private func horizon(_ session: ChatSession, starting: Bool) -> some View {
        ZStack {
            if starting {
                GeometryReader { proxy in
                    // Rising along the bottom edge, clear of what's in the middle of the page.
                    let radius = max(proxy.size.width * 0.72, 60)
                    OrbView(center: CGPoint(x: proxy.size.width / 2, y: proxy.size.height + radius - min(proxy.size.height * 0.2, radius * 0.4)), radius: radius,
                            pointer: pointer, isAwake: !session.draft.isEmpty, colors: SpacePalette.swatch(for: space))
                }
                .overlay { SurfaceGrain(amount: SpacePalette.grain(of: space)) }
                .transition(.opacity)
            }
        }
        .clipped()
        .animation(.easeInOut(duration: Motion.reduced ? 0.15 : 0.6), value: starting)
        .accessibilityHidden(true)
    }

    /// After a restart the words come from the history, which is read a moment after launch.
    private func adopt(_ session: ChatSession) {
        guard session.exchanges.isEmpty, let r = ChatHistory.shared.records.first(where: { $0.id == session.chatID }) else { return }
        session.load(r)
        rename(r.title)
    }
    private func rename(_ q: String?) { if let q, !q.isEmpty { tab.title = String(q.replacing("\n", with: " ").prefix(80)) } }
}
