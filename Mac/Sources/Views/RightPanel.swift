import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine
import Extensibility

/// The slim panel on the right. It shows one tool from the workbench at a time and sits beside the
/// page, narrowing it, so nothing on the page is ever hidden behind it. It has no container of its own: like the
/// sidebar on the other side, it's laid straight on the window, and the page is the one card between them.
///
/// The panel only knows tools by their `Tool` entry: a plugin's panel arrives here the same way Notes does.
struct RightPanel: View {
    @Environment(Browser.self) private var browser
    let toolID: String

    /// From the window's edge and from the page, as in the sidebar.
    static let edge: CGFloat = 10

    private var workbench: Workbench { browser.library.workbench }
    private var tool: Tool? { workbench.tool(toolID) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if let view = tool?.panel { view() } else {
                    PanelEmptyState(title: String(localized: "Not Available"), symbol: "puzzlepiece.extension",
                                    message: String(localized: "This tool was removed or turned off."))
                }
            }
            .id(toolID)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            PanelToolBar(toolID: toolID)
        }
        // Horizontal two-finger swipes move through the visible tools. The screen's outer edge
        // keeps its existing open/close gesture in PanelEdgeSwipe.
        .background { SpaceSwipeArea(excludedScreenRightEdge: PanelEdgeSwipe.edgeZone) { browser.selectAdjacentPanelTool($0) } }
        .touchSwipe { browser.selectAdjacentPanelTool($0) }
        .clipped()
        .spaceContrast()
    }

    /// The open tool's name and Close. The way to the other tools is at the foot, as Spaces are in the sidebar.
    private var header: some View {
        HStack(spacing: 6) {
            Text(tool?.title ?? String(localized: "Tools")).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                .padding(.leading, 2)
                .accessibilityAddTraits(.isHeader)
            if tool?.stage == .preview { PreviewBadge() }
            Spacer(minLength: 0)
            SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Close Panel"), .panel)) { browser.togglePanel() }
        }
        .padding(.horizontal, Self.edge)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: 40)
        // In line with the row of buttons at the top of the sidebar.
        .padding(.top, 1)
    }
}

/// Every tool, in a capsule across the panel's foot like the sidebar's Spaces. Its name shows above it as soon as
/// you point at it. Only with more than fit (plugins add their own) is there a grid of all of them beside it.
private struct PanelToolBar: View {
    /// The capsule is as tall as the sidebar's Spaces and as far from the window's bottom, so the two line up.
    static let height: CGFloat = 30, bottom: CGFloat = 8, gap = RightPanel.edge

    @Environment(Browser.self) private var browser
    let toolID: String
    @State private var showingAll = false
    @State private var hovered: String?

    /// The room there is, so what doesn't fit goes behind All Tools instead of past the edge.
    @State private var width: CGFloat = 0
    /// How many fit, each wide enough to click.
    private var most: Int {
        let room = (width > 0 ? width : browser.panelWidth) - 2 * (Self.gap + 3)
        return tools.count <= Int(room / 25) ? tools.count : max(3, Int((room - 36) / 25))
    }

    private var tools: [Tool] { browser.library.workbench.panelTools }

    var body: some View {
        let most = most, fits = tools.count <= most
        // The open tool is always there: in the last place when it isn't one of the first.
        let first = Array(tools.prefix(most)), open = tools.first { t in t.id == toolID && !first.contains { $0.id == t.id } }
        let shown = open.map { first.dropLast() + [$0] } ?? first
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(shown) { t in
                    PanelToolButton(tool: t, isOpen: t.id == toolID, asks: asks(t), isHovered: hovered == t.id) { browser.showPanel(t.id) }
                        .onHover { h in withAnimation(Motion.snappy) { if h { hovered = t.id } else if hovered == t.id { hovered = nil } } }
                        .contextMenu { Button("Choose Tools", systemImage: "slider.horizontal.3") { browser.openLibrary() } }
                }
            }
            .padding(3)
            // The glass goes behind, as in the sidebar: around the buttons it re-tints what's lit.
            .background {
                if browser.liquidGlass(for: .spaceSwitcher) { Color.clear.liquidGlass(true, in: .capsule) } else { Capsule().fill(.primary.opacity(0.06)) }
            }
            .overlayPreferenceValue(ToolPlace.self) { places in
                GeometryReader { geo in
                    if let id = hovered, let place = places[id], let t = tools.first(where: { $0.id == id }) {
                        let x = geo[place].midX
                        Text(t.title).font(.system(size: 11, weight: .medium)).fixedSize()
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(.regularMaterial, in: .capsule)
                            .overlay { Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                            // Centred on its tool, but never past the panel's sides.
                            .modifier(Within(x: x, width: geo.size.width))
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
            }
            if !fits {
                SidebarIconButton(symbol: "square.grid.2x2", help: String(localized: "All Tools")) { showingAll.toggle() }
                    .popover(isPresented: $showingAll, arrowEdge: .top) { all }
            }
        }
        .padding(.horizontal, Self.gap)
        .frame(minWidth: 0, maxWidth: .infinity).frame(height: Self.height).padding(.top, 6).padding(.bottom, Self.bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .zIndex(1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tools"))
    }

    private var all: some View {
        VStack(spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(88), spacing: 4), count: 3), spacing: 4) {
                ForEach(tools) { t in
                    PanelToolTile(tool: t, isOpen: t.id == toolID, asks: asks(t)) { showingAll = false; browser.showPanel(t.id) }
                }
            }
            Divider()
            Button("Choose Tools") { showingAll = false; browser.openLibrary() }
                .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(10)
        .fixedSize()
    }

    private func asks(_ t: Tool) -> Int { t.id == "agents" && toolID != "agents" ? browser.library.agents.requests.count : 0 }
}

/// Where each tool's button is, for its name.
private struct ToolPlace: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) { value.merge(nextValue()) { $1 } }
}

/// Puts a label above the bar, centred on `x` as far as its width allows.
private struct Within: ViewModifier {
    let x: CGFloat, width: CGFloat
    @State private var own: CGFloat = 0
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { own = $0 }
            .position(x: min(max(x, own / 2), max(own / 2, width - own / 2)), y: -15)
    }
}

private struct PanelToolButton: View {
    let tool: Tool
    let isOpen: Bool
    let asks: Int
    let isHovered: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: tool.symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOpen || isHovered ? .primary : .secondary)
                .frame(minWidth: 24, maxWidth: .infinity).frame(height: 24)
                .background(Color.primary.opacity(isOpen ? 0.18 : isHovered ? 0.12 : 0), in: .capsule)
                .overlay(alignment: .topTrailing) { if asks > 0 { Circle().fill(.orange).frame(width: 7, height: 7).offset(x: -4, y: 2) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .anchorPreference(key: ToolPlace.self, value: .bounds) { [tool.id: $0] }
        .accessibilityLabel(asks > 0 ? String(localized: "\(tool.title), \(asks) waiting") : tool.title)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

private struct PanelToolTile: View {
    let tool: Tool
    let isOpen: Bool
    let asks: Int
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(spacing: 6) {
                Image(systemName: tool.symbol).font(.system(size: 17, weight: .medium)).frame(height: 22)
                    .overlay(alignment: .topTrailing) { if asks > 0 { Circle().fill(.orange).frame(width: 7, height: 7).offset(x: 6, y: -2) } }
                Text(tool.title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
            .frame(width: 88, height: 62)
            .background(Color.primary.opacity(isOpen ? 0.14 : hovering ? 0.08 : 0), in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .accessibilityLabel(asks > 0 ? String(localized: "\(tool.title), \(asks) waiting") : tool.title)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

// MARK: - Shared pieces

/// A heading above a group in a panel. Every panel uses this one, so they read as one place, and
/// VoiceOver can jump between groups.
struct PanelSectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// The one card every panel groups things in: a light lift over the panel's own material, so the
    /// space's colour still comes through.
    /// Buttons in the panel's title row, just above this view and beside Close. The panel keeps
    /// them, with their state, and the row is no taller for having them.
    func panelTitleButtons(@ViewBuilder _ buttons: () -> some View) -> some View {
        overlay(alignment: .topTrailing) {
            HStack(spacing: 2, content: buttons).frame(height: 22).padding(.trailing, RightPanel.edge + 30).offset(y: -31)
        }
    }

    func panelCard(cornerRadius: CGFloat = 10) -> some View {
        background(.primary.opacity(0.06), in: .rect(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The box behind something you type in, the same in every panel. See-through, so it takes the Space's
    /// colour, and lit rather than ringed while you type.
    func panelField(focused: Bool, cornerRadius: CGFloat = 14) -> some View {
        background(.primary.opacity(focused ? 0.1 : 0.06), in: .rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(focused ? 0.24 : 0.1), lineWidth: 1)
            }
            .animation(Motion.snappy, value: focused)
    }
}

/// A small icon-only button in a panel (close, cancel, show in Finder). The glyph is small but the button
/// isn't: 22 points, with a fill under the pointer.
struct PanelIconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 10
    /// The button itself, and what a click can hit.
    var box: CGFloat = 22
    /// Red under the pointer.
    var isDestructive = false
    /// Rounded corners like the rows of a list beside it, in place of a circle, and a lighter icon.
    var isSquare = false
    let action: () -> Void
    @State private var hovering = false
    private var shape: AnyShape { isSquare ? AnyShape(.rect(cornerRadius: 8, style: .continuous)) : AnyShape(.circle) }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: isSquare ? .medium : .semibold))
                // The pencil sticks out on one side, which leaves its square off centre.
                .offset(x: symbol == "square.and.pencil" ? 0.5 : 0, y: symbol == "square.and.pencil" ? -0.5 : 0)
                .frame(width: box, height: box)
                .background(isDestructive ? Color.red.opacity(hovering ? 0.16 : 0) : Color.primary.opacity(hovering ? 0.1 : 0), in: shape)
                .contentShape(shape)
                .touchTarget(x: 4, y: 6)
        }
        .buttonStyle(.plain)
        .touchRoom(x: 4, y: 6)
        .foregroundStyle(isDestructive && hovering ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// What a panel shows when it has nothing yet: centred in the space it has, with an icon, a line
/// on what will appear here, and at most one thing to do about it.
struct PanelEmptyState<Actions: View>: View {
    let title: String
    let symbol: String
    let message: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .background(.primary.opacity(0.06), in: .circle)
            VStack(spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions()
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .padding(.top, 2)
        }
        .frame(maxWidth: 260)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension PanelEmptyState where Actions == EmptyView {
    init(title: String, symbol: String, message: String) {
        self.init(title: title, symbol: symbol, message: message) { EmptyView() }
    }
}

/// Marks UI that's shown with sample data while it's being designed.
struct PreviewBadge: View {
    var body: some View {
        Text("Preview")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary, in: .capsule)
            .help("Sample data, for designing. Not wired up yet.")
    }
}

// Notes (the Margin panel) lives in NotesPanel.swift.

// MARK: - Agents

/// Who's connected, what they're doing, asks waiting for you, and Stop.
struct AgentsPanel: View {
    @Environment(Browser.self) private var browser
    @State private var connecting = false
    @State private var confirmingReset = false
    @AppStorage("agentPromptDismissed") private var promptDismissed = false
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        if !agents.isEnabled {
            PanelEmptyState(title: String(localized: "Let Agents Use Browsa"), symbol: AgentIdentity.symbol,
                            message: String(localized: "Claude Code, Codex, Grok Build and other MCP agents can read pages, test your localhost in an Agent space you can watch, and work through your notes.")) {
                VStack(spacing: 8) {
                    Button("Turn On Agents") { withAnimation(Motion.snappy) { LibraryActions.set("agents", on: true, in: browser, announce: false); connecting = true } }
                    Button("Watch a Demo") { agents.demo.start(bridge: agents, in: browser) }
                        .buttonStyle(.link)
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    status
                    if connecting || agents.connectedAgents.allSatisfy({ $0 == AgentDemo.agentName }) {
                        ConnectAgentCard { withAnimation(Motion.snappy) { connecting = false } }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    } else if !promptDismissed {
                        TryItCard { withAnimation(Motion.snappy) { promptDismissed = true } }
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if !agents.requests.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(agents.requests) { AgentRequestCard(request: $0) }
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if !agents.activity.isEmpty {
                        PanelSectionTitle(String(localized: "Activity"))
                            .padding(.top, 4)
                        ForEach(Array(AgentRun.runs(agents.activity).enumerated()), id: \.element.id) { i, run in
                            AgentRunView(run: run, startsOpen: i == 0)
                        }
                    }
                }
                .padding(12)
                .animation(Motion.snappy, value: agents.requests.map(\.id))
            }
            .confirmationDialog("Reset Browsa's agent token?", isPresented: $confirmingReset) {
                Button("Reset Token", role: .destructive) {
                    Task {
                        let updated = await agents.resetToken()
                        browser.showToast(updated.isEmpty ? String(localized: "New token. Agents set up by hand need the new one.")
                                          : String(localized: "New token. Updated \(updated.map(\.rawValue).formatted(.list(type: .and)))."))
                    }
                }
            } message: {
                Text("Agents using the old token stop working at once. The agents Browsa can set up are updated for you if they have it; anything you set up by hand needs the new token pasted in.")
            }
        }
    }

    /// "Driving" only while calls are coming in; agents that went quiet a while ago grey out.
    private var status: some View {
        HStack(spacing: 10) {
            Circle().fill(agents.isPaused ? .gray : !agents.isRunning ? .red : agents.isActing ? AgentLive.color : .green)
                .frame(width: 8, height: 8)
                // The words beside it say the same.
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if let problem = agents.problemDescription, !agents.isRunning {
                    Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text(agents.isPaused ? String(localized: "Stopped") : !agents.isRunning ? String(localized: "Not running")
                     : agents.isActing ? String(localized: "Driving") : agents.connectedAgents.isEmpty ? String(localized: "Ready to connect") : String(localized: "Connected · idle"))
                    .font(.callout.weight(.semibold))
                    .contentTransition(.opacity)
                if !agents.connectedAgents.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(agents.connectedAgents, id: \.self) { name in
                            Label { Text(AgentIdentity.displayName(name)) } icon: { AgentIcon(caller: name, size: 12) }
                                .opacity(agents.isIdle(name) ? 0.45 : 1)
                                .help(agents.isIdle(name) ? String(localized: "\(name) hasn't called in a while") : name)
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu {
                Button("Connect an Agent…") { withAnimation(Motion.snappy) { connecting = true } }
                Button("Watch a Demo") { agents.demo.start(bridge: agents, in: browser) }
                Button("Show the Demo Prompt") { withAnimation(Motion.snappy) { promptDismissed = false } }
                Button("Clear Activity") { agents.clearActivity() }
                Divider()
                Menu("Remove From") {
                    ForEach(AgentClient.allCases) { client in
                        Button(client.rawValue) {
                            Task {
                                let ok = await agents.remove(client)
                                browser.showToast(ok ? String(localized: "Removed Browsa from \(client.rawValue)") : String(localized: "\(client.rawValue) didn't have Browsa"))
                            }
                        }
                    }
                }
                Button("Reset Token…") { confirmingReset = true }
                Divider()
                Button("Agent Settings…") { browser.openLibrary("agents") }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 22).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(.secondary).fixedSize()
            .help("More")
            .accessibilityLabel("More")
            Button(agents.isPaused ? String(localized: "Resume") : String(localized: "Stop")) {
                withAnimation(Motion.snappy) { agents.isPaused ? agents.resume() : agents.stopAll() }
            }
            .buttonStyle(.glassProminent)
            .tint(agents.isPaused ? .accentColor : .red)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
}

/// Set up where you'll use it: pick the agent, press Add, and the card waits until it connects.
/// The exact text to paste is underneath, for anyone who'd rather do it by hand.
private struct ConnectAgentCard: View {
    @Environment(Browser.self) private var browser
    let done: () -> Void
    @State private var client = AgentClient.claudeCode
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        let status = AgentSetupStatus(client, agents)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Connect an Agent").font(.system(size: 13, weight: .semibold))
                Spacer()
                PanelIconButton(symbol: "xmark", help: String(localized: "Close"), action: done)
            }
            AgentClientMenu(selection: $client, size: .small)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let at = agents.lastRejected { AgentRejectedNote(at: at) }
            HStack(spacing: 8) {
                AgentAddButton(client: client, agents: agents)
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if status.tone == .waiting { ProgressView().controlSize(.mini) }
                if status.tone == .good { Image(systemName: "checkmark.circle.fill") }
                Text(status.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .font(.caption).foregroundStyle(status.color)
            DisclosureGroup("Set Up by Hand") { AgentManualSetup(client: client, agents: agents).padding(.top, 6) }
                .disclosureGroupStyle(.row)
                .font(.caption).foregroundStyle(.secondary)
            Divider().opacity(0.5)
            HStack(spacing: 6) {
                Text("No agent handy?").foregroundStyle(.secondary)
                Button("Watch a Demo") { agents.demo.start(bridge: agents, in: browser) }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                    .disabled(agents.demo.isRunning)
            }
            .font(.caption)
        }
        .animation(Motion.snappy, value: agents.isConnected(client))
        .padding(12)
        .panelCard()
        .task { await agents.refreshSetup() }
    }
}

/// just waits until you answer (or press Stop).
private struct AgentRequestCard: View {
    @Environment(Browser.self) private var browser
    let request: AgentRequest
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AgentIcon(caller: request.caller, size: 16)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "hand.raised.circle.fill").font(.system(size: 9)).foregroundStyle(.white, .orange).offset(x: 3, y: 3)
                    }
                Text(headline).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            if case .yourTab(let id, let host) = request.grant {
                Button { showTab(id) } label: {
                    HStack(spacing: 6) {
                        Text("“\(request.tabTitle ?? String(localized: "Untitled"))”").lineLimit(1)
                        if !host.isEmpty { Text(host).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    .font(.caption)
                }
                .buttonStyle(.plain)
                .help("Show this tab")
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Don’t Allow") { withAnimation(Motion.snappy) { agents.answer(request.id, allow: false) } }
                Button("Allow") { withAnimation(Motion.snappy) { agents.answer(request.id, allow: true) } }
                    .buttonStyle(.glassProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.08), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.25)))
    }

    private var headline: String {
        switch request.grant {
        case .yourTab: String(localized: "\(AgentIdentity.displayName(request.caller)) wants to \(AgentAsk.phrase(request.action)) in your tab")
        case .yourTabs: String(localized: "\(AgentIdentity.displayName(request.caller)) wants to see your open tabs")
        }
    }

    private var detail: String {
        switch request.grant {
        case .yourTab: AgentAsk.detail(request)
        case .yourTabs: String(localized: "Titles and addresses of tabs that aren't private. It still asks before using one.")
        }
    }

    private func showTab(_ id: UUID) {
        guard let tab = browser.library.tab(id: id) else { return }
        if let space = browser.space(containing: tab) { browser.selectSpace(space) }
        browser.select(tab)
    }
}

/// Once a real agent is connected: a task to give it, on Supper, to see it work in Browsa.
private struct TryItCard: View {
    let dismiss: () -> Void
    @State private var copied = false
    /// browsa.app/demo/ once it's live; the bundled copy before that.
    @State private var prompt = AgentDemo.prompt

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Try It", systemImage: "sparkles").font(.system(size: 13, weight: .semibold))
                Spacer()
                PanelIconButton(symbol: "xmark", help: String(localized: "Hide"), action: dismiss)
            }
            Text("Give your agent this, then watch it plan a dinner party in the Agent space.")
                .font(.caption).foregroundStyle(.secondary)
            Text(prompt)
                .font(.system(size: 12))
                .italic()
                .textSelection(.enabled)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AgentLive.color.opacity(0.12), in: .rect(cornerRadius: 8))
            Button(copied ? String(localized: "Copied") : String(localized: "Copy Prompt")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(prompt, forType: .string)
                withAnimation(Motion.snappy) { copied = true }
            }
            .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.small)
        }
        .padding(12)
        .panelCard()
        .task { await AgentDemo.refresh(); prompt = AgentDemo.prompt }
    }
}

/// An agent's calls, grouped into runs: one agent, close together in time.
struct AgentRun: Identifiable {
    /// Its first call's, so a run stays the same one (open or closed, as you left it) as calls are added.
    let id: UUID
    let caller: String
    let entries: [AgentActivity]
    var at: Date { entries.first?.at ?? .now }

    /// Newest first, like `activity`. A run breaks when the agent changes or after a 2-minute gap.
    static func runs(_ activity: [AgentActivity]) -> [AgentRun] {
        var runs: [AgentRun] = []
        var current: [AgentActivity] = []
        for e in activity {
            if let last = current.last, last.caller != e.caller || last.at.timeIntervalSince(e.at) > 120 {
                runs.append(AgentRun(id: current[current.count - 1].id, caller: current[0].caller, entries: current))
                current = []
            }
            current.append(e)
        }
        if !current.isEmpty { runs.append(AgentRun(id: current[current.count - 1].id, caller: current[0].caller, entries: current)) }
        return runs
    }
}

private struct AgentRunView: View {
    @Environment(Browser.self) private var browser
    let run: AgentRun
    private var texts: [UUID: String] { browser.library.agents.activityText }
    let startsOpen: Bool
    @State private var open: Bool?
    @State private var showCalls = false
    private var isOpen: Bool { open ?? startsOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(Motion.snappy) { open = !isOpen } } label: {
                HStack(spacing: 7) {
                    AgentIcon(caller: run.caller, size: 14)
                    Text(AgentIdentity.displayName(run.caller)).font(.system(size: 12, weight: .semibold))
                    Text(run.at, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if !isOpen {
                        Text(run.entries.count == 1 ? String(localized: "1 step") : String(localized: "\(run.entries.count) steps")).font(.caption2).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.forward").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    // Oldest first inside a run, so it reads as a story.
                    ForEach(run.entries.reversed()) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            outcome(e).frame(width: 12)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(texts[e.id] ?? AgentWords.sentence(tool: e.tool, fields: AgentWords.fields(e.summary)))
                                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                                if let steps = browser.library.agents.activitySteps[e.id] {
                                    ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                                        Text(step).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                if case .failed(let why) = e.outcome { Text(why).font(.caption).foregroundStyle(.red).lineLimit(2) }
                                if showCalls {
                                    Text("\(e.tool)  \(e.summary)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                    Button(showCalls ? String(localized: "Hide Calls") : String(localized: "Show Calls")) { withAnimation(Motion.snappy) { showCalls.toggle() } }
                        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                }
                .transition(.opacity)
            }
        }
        .padding(10)
        .panelCard()
    }

    @ViewBuilder private func outcome(_ e: AgentActivity) -> some View {
        switch e.outcome {
        case .running: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(.orange)
        case .denied: Image(systemName: "hand.raised.fill").font(.system(size: 9)).foregroundStyle(.secondary)
        case .stopped: Image(systemName: "stop.circle.fill").font(.system(size: 9)).foregroundStyle(.red)
        }
    }
}

// MARK: - Extension side panels

/// An extension's `side_panel` (Chrome) or `sidebar_action` (Firefox) page.
struct ExtensionPanelView: View {
    @Environment(Browser.self) private var browser
    let extensionID: String
    @State private var page: (any EnginePage)?

    private var panelURL: URL? {
        browser.library.extensionPanelPages[extensionID]
            ?? browser.library.extensions.first(where: { $0.id == extensionID })?.panelURL
    }

    var body: some View {
        Group {
            if let page {
                PageHost(view: page.view, focusesPage: false)
            } else {
                ProgressView()
            }
        }
        .task(id: panelURL) {
            page?.close()
            guard let url = panelURL else { page = nil; browser.library.shownExtensionPanels[extensionID] = nil; return }
            browser.library.shownExtensionPanels[extensionID] = url
            page = browser.engine.makePage(options: PageOptions(url: url), delegate: PanelPageDelegate.shared)
            page?.load(url)
        }
        .onDisappear { page?.close(); page = nil; browser.library.shownExtensionPanels[extensionID] = nil }
    }
}

/// Links an extension panel opens go to a new tab.
@MainActor
final class PanelPageDelegate: EnginePageDelegate {
    static let shared = PanelPageDelegate()

    /// window.open from a panel (Raindrop's Sign in): the page goes in a new tab. Blocking it, the
    /// default, left the button doing nothing.
    func page(_ page: any EnginePage, openedPopup popup: any EnginePage, url: URL?) -> (any EnginePageDelegate)? {
        (NSApp.delegate as? AppDelegate)?.browser?.library.openPanelPopup(page: popup, url: url)
    }

    func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
        guard request.isMainFrame, request.kind == .link, request.url.scheme == "https" || request.url.scheme == "http",
              let browser = (NSApp.delegate as? AppDelegate)?.browser else { return .allow }
        browser.newTab(url: request.url)
        return .cancel
    }
}
