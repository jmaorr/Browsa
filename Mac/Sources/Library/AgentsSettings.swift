import SwiftUI

/// Agents' page in the Library, under its switch: an Add button for each coding agent, what any other
/// agent needs to connect, and what you've allowed until you quit.
struct AgentsSettings: View {
    let isOn: Bool
    @Environment(Browser.self) private var browser
    @State private var revealToken = false
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            group(String(localized: "Connect your agent"),
                  detail: String(localized: "Add sets up the agent, token included. Connected ticks on its first session.")) {
                if isOn, let at = agents.lastRejected { AgentRejectedNote(at: at) }
                card {
                    ForEach(Array(AgentClient.allCases.enumerated()), id: \.element) { i, client in
                        if i > 0 { Divider().padding(.leading, 50) }
                        AgentSettingsRow(client: client, agents: agents)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                    }
                }
            }
            .disabled(!isOn)
            .opacity(isOn ? 1 : 0.5)
            if isOn {
                group(String(localized: "Any other agent"), detail: nil) {
                    card {
                        row(String(localized: "Status")) { Text(status).foregroundStyle(.secondary).textSelection(.enabled) }
                        Divider().padding(.leading, 14)
                        row(String(localized: "URL")) {
                            Text(agents.endpoint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            CopyCapsule(title: String(localized: "Copy"), text: agents.endpoint).controlSize(.small)
                        }
                        Divider().padding(.leading, 14)
                        row(String(localized: "Header")) { header }
                    }
                    HStack(spacing: 4) {
                        Text("Anything that speaks MCP over HTTP works, from this Mac only.")
                        Link("Help connecting", destination: URL(string: "https://browsa.app/mac/developers/#connect")!)
                            .foregroundStyle(.tint)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                group(String(localized: "Allowed until you quit"),
                      detail: String(localized: "The Agent space is the agent's own and never asks. Your own tabs ask first, in the Agents panel.")) {
                    card {
                        row(allowed) {
                            if !agents.grants.isEmpty {
                                Button("Forget All") { agents.forgetGrants() }
                                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
        // What each agent has: added, with which token. Again when agents are turned on.
        .task(id: isOn) { if isOn { await agents.refreshSetup() } }
    }

    private var status: String {
        agents.problemDescription ?? (agents.isRunning ? String(localized: "Ready on port \(String(AgentBridge.port))") : String(localized: "Starting…"))
    }

    private var allowed: String {
        let tabs = switch agents.allowedTabCount {
        case 0: String(localized: "None of your tabs")
        case 1: String(localized: "1 of your tabs")
        default: String(localized: "\(agents.allowedTabCount) of your tabs")
        }
        return agents.grants.contains(.yourTabs) ? tabs + "\n" + String(localized: "The list of your open tabs") : tabs
    }

    @ViewBuilder private var header: some View {
        // Shown, it takes as many lines as it needs: a token cut short is no use to read or select.
        Text("Authorization: Bearer " + (revealToken ? agents.token : String(repeating: "•", count: 8)))
            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        Button(revealToken ? String(localized: "Hide") : String(localized: "Show")) { revealToken.toggle() }
            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small).fixedSize()
        CopyCapsule(title: String(localized: "Copy"), text: "Authorization: Bearer \(agents.token)").controlSize(.small).fixedSize()
    }

    // MARK: Pieces

    private func row(_ title: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 12)
            value()
        }
        .font(.system(size: 13))
        .frame(minHeight: 24)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func group(_ title: String, detail: String?, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            content()
        }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
    }
}
