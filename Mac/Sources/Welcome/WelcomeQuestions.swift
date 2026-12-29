import AppKit
import SwiftUI

// The one question an add-on may ask in the welcome page's Library card, right under the switch that turned it on.
// Everything has a good answer already, so none of them has to be touched.

struct AddOnQuestion: View {
    let id: String
    @Environment(Browser.self) private var browser

    /// Only these have something to ask.
    static func has(_ id: String) -> Bool {
        switch id {
        case "agents": true
        // Chat
        // Easels
        case "easels": true
        // Meetings
        default: false
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            switch id {
            case "agents": AgentQuestion(agents: browser.library.agents)
            // Chat
            // Easels
            case "easels": EaselsQuestion(browser: browser)
            // Meetings
            default: EmptyView()
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .controlSize(.small)
        .padding(.leading, 38)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }
}

/// Which agent to let in, and one button that sets it up.
private struct AgentQuestion: View {
    let agents: AgentBridge
    @State private var agent = AgentClient.claudeCode

    var body: some View {
        AgentClientMenu(selection: $agent, size: .small)
            .task { await agents.refreshSetup() }
        Spacer(minLength: 4)
        AgentAddButton(client: agent, agents: agents, size: .small)
    }
}
