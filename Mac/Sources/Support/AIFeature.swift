import Foundation
import SwiftUI

/// What in Browsa uses AI, each with its own switch in the Library.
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
}
