import Foundation
import SwiftUI

/// What in Browsa uses AI, each with its own switch in Settings › AI, under one that turns off the lot.
@MainActor
enum AIFeature: String, @MainActor CaseIterable, @MainActor Identifiable {
    case chat, services, agents
    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: String(localized: "Chat")
        case .services: String(localized: "Your own chat services")
        case .agents: String(localized: "Coding agents")
        }
    }

    var symbol: String {
        switch self {
        case .chat: "sparkles"
        case .services: "key"
        case .agents: AgentIdentity.symbol
        }
    }

    var detail: String {
        switch self {
        case .chat: String(localized: "Ask about the page you’re on, in the side panel.")
        case .services: String(localized: "Claude, ChatGPT, Gemini or Mistral in Chat. Off, Chat only uses Apple Intelligence on this Mac.")
        case .agents: String(localized: "Claude Code, Codex and others can open pages in Browsa.")
        }
    }

    func isOn(in library: Library) -> Bool {
        switch self {
        case .chat: library.workbench.isEnabled("chat")
        case .services: ChatSettings.shared.allowsServices && library.workbench.isEnabled("chat")
        case .agents: library.agents.isEnabled
        }
    }

    func set(_ on: Bool, in library: Library) {
        switch self {
        case .services:
            ChatSettings.shared.allowsServices = on
        case .chat:
            library.workbench.setEnabled("chat", on)
            if !on { ChatSession.stopAll() }
        case .agents:
            library.workbench.setEnabled("agents", on)
            library.agents.isEnabled = on
        }
        if !on, self != .services {
            for window in library.windows where window.panel == rawValue { window.panel = nil }
        }
    }

    private static let beforeKey = "aiFeaturesBeforeOff"

    static func anyOn(in library: Library) -> Bool { AIFeature.chat.isOn(in: library) || AIFeature.agents.isOn(in: library) }

    /// Off remembers which were on, so turning it on again brings back just those.
    static func setAll(_ on: Bool, in library: Library) {
        let defaults = UserDefaults.standard
        if on {
            let before = defaults.stringArray(forKey: beforeKey)?.compactMap(AIFeature.init) ?? []
            for feature in before.isEmpty ? [.chat] : before { feature.set(true, in: library) }
        } else {
            let main: [AIFeature] = [.chat, .agents]
            defaults.set(main.filter { $0.isOn(in: library) }.map(\.rawValue), forKey: beforeKey)
            // Both, whatever they say: the Agents panel can still be showing with its connection off.
            for feature in main { feature.set(false, in: library) }
        }
    }
}
