import AppKit
import SwiftUI

// The pieces of "connect an agent", shared by Settings › Agents, the Agents panel and Welcome:
// one Add button per agent that does the setup for you, a line saying where it's at, and the
// exact text to paste for anyone who'd rather do it by hand.

/// Where one agent's setup is at, in a line.
struct AgentSetupStatus {
    enum Tone { case plain, waiting, good, warning, bad }
    let text: String
    let tone: Tone

    @MainActor init(_ client: AgentClient, _ agents: AgentBridge) {
        let setup = agents.setup
        switch setup.state(client) {
        case .working:
            self.init(text: String(localized: "Adding…"), tone: .waiting)
        case .notInstalled:
            self.init(text: String(localized: "Browsa couldn't find the claude command. Copy the command and paste it into Terminal."), tone: .warning)
        case .failed(let why):
            self.init(text: why, tone: .bad)
        case .added, .idle:
            if agents.isConnected(client) {
                self.init(text: String(localized: "Connected"), tone: .good)
            } else {
                switch setup.found(client) {
                case .oldToken: self.init(text: String(localized: "Set up with an old token. Press Update to fix it."), tone: .warning)
                case .added: self.init(text: client.nextStep, tone: setup.state(client) == .added ? .waiting : .plain)
                case .notAdded, .unknown: self.init(text: client.addHint, tone: .plain)
                }
            }
        }
    }

    private init(text: String, tone: Tone) { self.text = text; self.tone = tone }

    var color: Color {
        switch tone {
        case .plain, .waiting: .secondary
        case .good: .green
        case .warning: .orange
        case .bad: .red
        }
    }
}

/// Add (or Update) for one agent: a capsule glass button that does the setup, then steps aside.
struct AgentAddButton: View {
    let client: AgentClient
    let agents: AgentBridge
    var size: ControlSize = .regular

    var body: some View {
        let setup = agents.setup
        let found = setup.found(client)
        let working = setup.state(client) == .working
        Group {
            if setup.state(client) == .notInstalled {
                CopyCapsule(title: String(localized: "Copy Command"), text: agents.setupText(for: client), prominent: true)
            } else if found == .added && setup.state(client) != .working {
                Label(agents.isConnected(client) ? String(localized: "Connected") : String(localized: "Added"), systemImage: "checkmark")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(agents.isConnected(client) ? Color.green : Color.secondary)
                    .padding(.horizontal, 6)
            } else {
                Button {
                    Task { await agents.add(client) }
                } label: {
                    HStack(spacing: 6) {
                        if working { ProgressView().controlSize(.small) }
                        Text(found == .oldToken ? "Update" : "Add to \(client.rawValue)")
                    }
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .disabled(working)
            }
        }
        .controlSize(size)
        .animation(Motion.snappy, value: setup.state(client))
        .animation(Motion.snappy, value: found)
    }
}

/// The exact setup for one agent, token hidden until asked, with Copy.
struct AgentManualSetup: View {
    let client: AgentClient
    let agents: AgentBridge
    @State private var revealed = false

    var body: some View {
        let text = agents.setupText(for: client)
        VStack(alignment: .leading, spacing: 8) {
            Text(client.manualHint).font(.caption).foregroundStyle(.secondary)
            Text(revealed ? text : text.replacingOccurrences(of: agents.token, with: String(repeating: "•", count: 12)))
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 7))
            HStack(spacing: 8) {
                CopyCapsule(title: String(localized: "Copy"), text: text)
                Button(revealed ? String(localized: "Hide Token") : String(localized: "Show Token")) { withAnimation(Motion.snappy) { revealed.toggle() } }
                    .buttonStyle(.glass).buttonBorderShape(.capsule)
            }
            .controlSize(.small)
        }
    }
}

/// A Copy button that says Copied for a moment: glass by default, or a native push button in Settings.
struct CopyCapsule: View {
    let title: String
    let text: String
    var prominent = false
    var systemStyle = false
    @State private var copied = false

    var body: some View {
        let button = Button(copied ? String(localized: "Copied") : title, systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            withAnimation(Motion.snappy) { copied = true }
            Task { try? await Task.sleep(for: .seconds(2)); withAnimation(Motion.snappy) { copied = false } }
        }
        .buttonBorderShape(systemStyle ? .roundedRectangle : .capsule)
        if systemStyle {
            if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
        } else if prominent {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.glass)
        }
    }
}

/// A compact client picker for surfaces too narrow for six tabs. The menu carries the same logos
/// as Settings, and the selected client's name and logo stay visible when it's closed.
struct AgentClientMenu: View {
    @Binding var selection: AgentClient
    var size: ControlSize = .regular

    var body: some View {
        Menu {
            ForEach(AgentClient.allCases) { client in
                Button { selection = client } label: {
                    HStack(spacing: 8) {
                        AgentIcon(caller: client.caller, size: 16)
                        Text(client.rawValue)
                        if client == selection {
                            Image(systemName: "checkmark").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                AgentIcon(caller: selection.caller, size: 16)
                Text(selection.rawValue).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(size == .small ? .caption.weight(.medium) : .callout.weight(.medium))
            .padding(.horizontal, 10)
            .frame(minWidth: 164)
            .frame(height: size == .small ? 28 : 34)
            .background(.primary.opacity(0.06), in: .capsule)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose agent")
        .accessibilityLabel("Choose agent")
        .accessibilityValue(selection.rawValue)
    }
}

/// Settings › Agents: one agent, its app icon, where it's at, and Add.
struct AgentSettingsRow: View {
    let client: AgentClient
    let agents: AgentBridge
    @State private var showManual = false

    var body: some View {
        let status = AgentSetupStatus(client, agents)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AgentIcon(caller: client.caller, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(client.rawValue)
                    HStack(spacing: 4) {
                        if status.tone == .good { Image(systemName: "checkmark.circle.fill") }
                        Text(status.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.caption).foregroundStyle(status.color)
                    .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                AgentAddButton(client: client, agents: agents)
                Menu {
                    Button(showManual ? String(localized: "Hide Setup") : String(localized: "Set Up by Hand…")) { withAnimation(Motion.snappy) { showManual.toggle() } }
                    Button("Copy Setup") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(agents.setupText(for: client), forType: .string)
                    }
                    if agents.setup.found(client) == .added || agents.setup.found(client) == .oldToken {
                        Divider()
                        Button(String(localized: "Update")) { Task { await agents.add(client) } }
                        Button("Remove from \(client.rawValue)") { Task { await agents.remove(client) } }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        // Glass adds 4 pt per side; a 16 pt square label matches the adjacent 24 pt Add button.
                        .frame(width: 16, height: 16)
                        .contentShape(.circle)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .fixedSize()
                .help("More")
            }
            if showManual {
                AgentManualSetup(client: client, agents: agents)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 2)
    }
}

/// "Something tried to connect with an old token", when it did.
struct AgentRejectedNote: View {
    let at: Date

    var body: some View {
        Label {
            Text("An agent tried to connect at \(at.formatted(date: .omitted, time: .shortened)) with an old or missing token. Press Update next to it below, or copy its setup again.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.caption)
        .foregroundStyle(.orange)
    }
}
