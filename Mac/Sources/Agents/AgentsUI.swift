import SwiftUI
import AppKit
import BrowserCore
import Extensibility

// MARK: - Colour

/// An agent acting live: the live dot, the bar, the cursor of an agent whose own colour we don't know. The
/// orange of the app icon, like the light over the page (`AgentGlow.metal`); redder than the yellow of notes.
enum AgentLive {
    static let color = Color(red: 0.96, green: 0.40, blue: 0.08)
    /// The same, for small text on dark glass.
    static let bright = Color(red: 1.0, green: 0.70, blue: 0.34)
}

// MARK: - Words

/// Agent calls in plain words: "Typed ‘Ada Lovelace’ into Name on card", not "page_type text: …".
enum AgentWords {
    /// "key: value, key: value" (how `AgentToolbox` summarises arguments) back into fields.
    static func fields(_ summary: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in summary.components(separatedBy: ", ") {
            guard let colon = part.firstIndex(of: ":") else { continue }
            out[String(part[..<colon])] = part[part.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    static func fields(_ args: JSONValue) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in args.object ?? [:] { out[k] = v.string ?? v.double.map { String(Int($0)) } ?? "" }
        return out
    }

    static func sentence(tool: String, fields f: [String: String], tabTitle: String? = nil) -> String {
        let page = tabTitle.map { "‘\($0)’" } ?? String(localized: "the page")
        let target = f["label"].map { "‘\($0)’" } ?? f["selector"].map(readable) ?? f["ref"].map { String(localized: "item \($0)") } ?? "it"
        switch tool {
        case "tabs_list": return String(localized: "Looked at your open tabs")
        case "tab_open": return String(localized: "Opened \(f["url"].map(shortURL) ?? String(localized: "a page"))")
        case "page_navigate":
            if let a = f["action"], !a.isEmpty { return a == "back" ? String(localized: "Went back") : a == "forward" ? String(localized: "Went forward") : String(localized: "Reloaded \(page)") }
            return String(localized: "Went to \(f["url"].map(shortURL) ?? String(localized: "a page"))")
        case "page_read": return String(localized: "Read \(page)")
        case "page_screenshot": return String(localized: "Took a screenshot of \(page)")
        case "page_click": return String(localized: "Clicked \(target)")
        case "page_type" where f["control"] == "select": return String(localized: "Chose ‘\(f["text"] ?? "")’ in \(target)")
        case "page_type": return String(localized: "Typed ‘\(f["text"] ?? "")’ into \(target)")
        case "page_do": return String(localized: "Worked on \(page)")
        case "page_press": return String(localized: "Pressed \(f["label"] ?? String(localized: "a key"))")
        case "page_scroll": return String(localized: "Scrolled \(page)")
        case "page_hover": return String(localized: "Pointed at \(target)")
        case "page_wait": return String(localized: "Waited for \(target)")
        case "page_handoff": return String(localized: "Handed \(page) to you")
        case "tab_close": return String(localized: "Closed a tab")
        case "page_eval": return String(localized: "Ran a script on \(page)")
        case "notes_list": return String(localized: "Read your notes")
        case "notes_add": return String(localized: "Left a note: “\(f["body"]?.prefix(60) ?? "")”")
        case "notes_reply": return String(localized: "Replied to a note")
        case "notes_resolve": return String(localized: "Resolved a note")
        default: return tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// Present-tense, for the caption on the page while it happens.
    static func caption(_ sentence: String) -> String {
        let pairs = [(String(localized: "Clicked"), String(localized: "Clicking")), (String(localized: "Typed"), String(localized: "Typing")), (String(localized: "Chose"), String(localized: "Choosing")), (String(localized: "Read"), String(localized: "Reading")), (String(localized: "Took a screenshot"), String(localized: "Taking a screenshot")),
                     (String(localized: "Opened"), String(localized: "Opening")), (String(localized: "Went to"), String(localized: "Going to")), (String(localized: "Ran"), String(localized: "Running")), (String(localized: "Left a note"), String(localized: "Leaving a note")),
                     (String(localized: "Replied"), String(localized: "Replying")), (String(localized: "Resolved"), String(localized: "Resolving")), (String(localized: "Looked at"), String(localized: "Looking at")),
                     (String(localized: "Worked on"), String(localized: "Working on")), (String(localized: "Pressed"), String(localized: "Pressing")), (String(localized: "Scrolled"), String(localized: "Scrolling")), (String(localized: "Pointed"), String(localized: "Pointing")),
                     (String(localized: "Waited"), String(localized: "Waiting")), (String(localized: "Closed"), String(localized: "Closing")), (String(localized: "Reloaded"), String(localized: "Reloading")), (String(localized: "Went"), String(localized: "Going"))]
        for (past, now) in pairs where sentence.hasPrefix(past) { return now + sentence.dropFirst(past.count) }
        return sentence
    }

    private static func shortURL(_ s: String) -> String {
        guard let u = URL(string: s), let host = u.host() else { return s }
        let path = u.path()
        return path.isEmpty || path == "/" ? host : host + path
    }

    /// "#email" → "email", "button.pay" → "pay button".
    private static func readable(_ selector: String) -> String {
        let last = selector.components(separatedBy: CharacterSet(charactersIn: " >")).last(where: { !$0.isEmpty }) ?? selector
        if last.hasPrefix("#") { return String(last.dropFirst()).replacingOccurrences(of: "-", with: " ") }
        return last
    }
}

// MARK: - Driving pill

/// Above Radar at the bottom of the sidebar while an agent is acting: who, what, Watch and Stop.
/// Your window never switches to the Agent space by itself.
struct AgentDrivingPill: View {
    @Environment(Browser.self) private var browser
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        if agents.isEnabled, agents.isActing || !agents.requests.isEmpty, let step = agents.currentStep ?? agents.requests.first.map({
            AgentBridge.Step(caller: $0.caller, tabID: nil, text: String(localized: "Waiting for you"), at: $0.at)
        }) {
            let watching = browser.currentTab.map { tab in step.tabID == tab.id } ?? false
            // The same glass, corners and setting as the Radar card right under it.
            let glass = browser.liquidGlass(for: .radar)
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            HStack(spacing: 10) {
                AgentIcon(caller: step.caller, size: 20)
                    .overlay(alignment: .bottomTrailing) { AgentLiveDot() }
                VStack(alignment: .leading, spacing: 1) {
                    Text(AgentIdentity.displayName(step.caller)).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(agents.requests.isEmpty ? step.text : String(localized: "Waiting for you to allow"))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        .contentTransition(.opacity)
                }
                .accessibilityElement(children: .combine)
                .help("\(AgentIdentity.displayName(step.caller)) is driving: \(step.text)")
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if !watching {
                        AgentCardButton(symbol: "eye", help: String(localized: "Watch: show the agent's tab")) {
                            withAnimation(Motion.snappy) { agents.watch(in: browser) }
                        }
                    }
                    AgentCardButton(symbol: "stop.fill", help: String(localized: "Stop all agents"), stops: true) {
                        withAnimation(Motion.snappy) { agents.stopAll() }
                    }
                }
            }
            .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 8)
            .background { if !glass { shape.fill(.primary.opacity(0.06)) } }
            .liquidGlass(glass, in: shape)
            .animation(Motion.snappy, value: step.text)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The live light on an agent's icon.
struct AgentLiveDot: View {
    var body: some View {
        Circle().fill(AgentLive.color).frame(width: 7, height: 7)
            .overlay(Circle().strokeBorder(.white, lineWidth: 1))
            .offset(x: 2, y: 2)
            .accessibilityHidden(true)
    }
}

/// A round button on the agent card. A plain fill, as glass isn't put on glass. Stop is a softened red
/// that fills in under the pointer; its symbol is white, so it reads on a Space of any colour.
struct AgentCardButton: View {
    let symbol: String
    let help: String
    var stops = false
    var size: CGFloat = 26
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(role: stops ? .destructive : nil, action: action) {
            Image(systemName: symbol)
                .font(.system(size: (stops ? 10 : 12) * size / 26, weight: .semibold))
                .foregroundStyle(stops ? Color.white : Color.primary)
                .frame(width: size, height: size)
                .background(stops ? Color.red.opacity(hovering ? 1 : 0.7) : Color.primary.opacity(hovering ? 0.18 : 0.1), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - On the page

/// Over the page: an ask from an agent, for this tab or your tab list. (What an agent does in a page is
/// shown by `AgentPresenceView`.)
struct AgentPageOverlay: View {
    @Environment(Browser.self) private var browser
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(agents.requests) { AgentAskBar(request: $0) }
        }
        .padding(.top, 10)
        .padding(.horizontal, 16)
        .animation(Motion.snappy, value: agents.requests.map(\.id))
    }
}

/// An ask, as a bar on the page you're on. The same ask shows in the Agents panel too; answering
/// either answers both.
struct AgentAskBar: View {
    @Environment(Browser.self) private var browser
    let request: AgentRequest
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        let elsewhere: Bool = {
            if case .yourTab(let id, _) = request.grant { return id != browser.currentTab?.id }
            return false
        }()
        HStack(spacing: 10) {
            AgentIcon(caller: request.caller, size: 18)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "hand.raised.circle.fill").font(.system(size: 9)).foregroundStyle(.white, .orange).offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(AgentAsk.headline(request, here: !elsewhere)).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Text(AgentAsk.detail(request)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            if elsewhere, case .yourTab(let id, _) = request.grant {
                Button("Show Tab") { AgentAsk.show(id, in: browser) }.controlSize(.small)
            }
            Button("Don't Allow") { withAnimation(Motion.snappy) { agents.answer(request.id, allow: false) } }
                .controlSize(.small)
            Button("Allow") { withAnimation(Motion.snappy) { agents.answer(request.id, allow: true) } }
                .buttonStyle(.glassProminent).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 640)
        // Solid: what you're allowing has to read over any page.
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.orange.opacity(0.35)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

enum AgentAsk {
    /// A tool's title as it reads after "wants to", in Browsa's language. The title itself stays
    /// English, because agents read it.
    static func phrase(_ action: String) -> String {
        switch action {
        case "Close a tab": String(localized: "close a tab")
        case "Navigate": String(localized: "navigate")
        case "Carry on": String(localized: "carry on")
        case "Read the page": String(localized: "read the page")
        case "Screenshot": String(localized: "take a screenshot")
        case "Click": String(localized: "click")
        case "Type": String(localized: "type")
        case "Do several things": String(localized: "do several things")
        case "Hand over to the user": String(localized: "hand over to you")
        case "Run JavaScript": String(localized: "run JavaScript")
        default: action.lowercased()
        }
    }

    static func headline(_ r: AgentRequest, here: Bool) -> String {
        let who = AgentIdentity.displayName(r.caller)
        return switch r.grant {
        case .yourTab: here ? String(localized: "\(who) wants to \(phrase(r.action)) in this tab")
                            : String(localized: "\(who) wants to \(phrase(r.action)) in “\(r.tabTitle ?? String(localized: "one of your tabs"))”")
        case .yourTabs: String(localized: "\(who) wants to see your open tabs")
        }
    }

    static func detail(_ r: AgentRequest) -> String {
        switch r.grant {
        case .yourTab(_, let host) where host.isEmpty: String(localized: "It sees what you see here, signed in as you. Allowed for this tab until you quit.")
        case .yourTab(_, let host): String(localized: "It sees what you see here, signed in as you. Allowed on \(host) in this tab until you quit.")
        case .yourTabs: String(localized: "Titles and addresses of tabs that aren't private. It still asks before using one.")
        }
    }

    @MainActor static func show(_ id: UUID, in browser: Browser) {
        guard let tab = browser.library.tab(id: id) else { return }
        if let space = browser.space(containing: tab) { browser.selectSpace(space) }
        browser.select(tab)
    }
}
