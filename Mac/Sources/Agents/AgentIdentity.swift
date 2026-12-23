import AppKit
import SwiftUI

/// Which agent is calling, as a picture. Agents say who they are when they connect ("claude-code",
/// "codex", "Cursor"). That name is the agent's own claim, fine for an icon, never for permissions.
///
/// Supported clients use bundled brand assets, so their logos don't depend on an app being installed.
/// Other known agents use their installed app's icon; anything unrecognized gets the fallback.
@MainActor
enum AgentIdentity {
    /// Agents and the Agent space, when there's no app to show.
    static let symbol = "pointer.arrow.ipad.rays"

    /// Name fragments and the bundled image for each supported client, best first.
    private static let bundled: [(match: [String], resource: String)] = [
        (["claude"], "agent-claude-code"),
        (["codex"], "agent-codex"),
        (["cursor", "grok"], "agent-cursor"),
        (["mistral-vibe", "mistral vibe", "vibe"], "agent-mistral-vibe"),
        (["opencode", "open code"], "agent-open-code"),
        (["copilot", "vscode", "visual studio code"], "agent-vs-code"),
    ]

    /// Name fragments, and the apps whose icon stands for them, best first.
    private static let apps: [(match: [String], bundleIDs: [String])] = [
        (["claude"], ["com.anthropic.claudefordesktop"]),
        (["codex", "openai", "chatgpt"], ["com.openai.codex", "com.openai.chat"]),
        (["cursor"], ["com.todesktop.230313mzl4w4u92"]),
        (["windsurf", "codeium"], ["com.exafunction.windsurf"]),
        (["zed"], ["dev.zed.Zed"]),
        (["copilot", "vscode", "visual studio code"], ["com.microsoft.VSCode"]),
    ]

    /// How to show an agent's name: "claude-code" reads as "Claude Code".
    nonisolated static func displayName(_ caller: String) -> String {
        let known = ["claude-code": "Claude Code", "claude code": "Claude Code", "codex": "Codex", "codex-mcp-client": "Codex",
                     "cursor": "Grok Build", "cursor-vscode": "Grok Build", "grok": "Grok Build", "grok-build": "Grok Build", "grok build": "Grok Build", "windsurf": "Windsurf", "zed": "Zed",
                     "mistral-vibe": "Mistral Vibe", "vibe": "Mistral Vibe", "opencode": "OpenCode", "open code": "OpenCode"]
        if let name = known[caller.lowercased()] { return name }
        guard caller.contains("-") || caller == caller.lowercased() else { return caller }
        return caller.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The agent's own colour, from its logo, for its cursor. Ones without a colour (or that we don't know)
    /// get Browsa's orange, or a grey dark enough to see on a white page.
    static func color(for caller: String) -> Color {
        let key = caller.lowercased()
        let known: [(match: [String], color: Color)] = [
            (["claude"], Color(red: 0.85, green: 0.44, blue: 0.31)),
            (["codex", "openai", "chatgpt"], Color(red: 0.36, green: 0.40, blue: 0.98)),
            (["mistral", "vibe"], Color(red: 0.98, green: 0.40, blue: 0.05)),
            (["copilot", "vscode", "visual studio code"], Color(red: 0.03, green: 0.50, blue: 0.95)),
            (["gemini"], Color(red: 0.26, green: 0.52, blue: 0.96)),
            (["cursor", "grok", "opencode", "open code"], Color(red: 0.36, green: 0.37, blue: 0.41)),
        ]
        return known.first { $0.match.contains { key.contains($0) } }?.color ?? AgentLive.color
    }

    private static var cache: [String: NSImage?] = [:]

    /// The bundled client logo, then the installed app's icon, or nil.
    static func icon(for caller: String) -> NSImage? {
        let key = caller.lowercased()
        if let hit = cache[key] { return hit }
        let bundledImage = bundled.first { $0.match.contains { key.contains($0) } }
            .flatMap { Bundle.main.image(forResource: $0.resource) }
        let image = bundledImage ?? apps.first { $0.match.contains { key.contains($0) } }?.bundleIDs.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[key] = image
        return image
    }
}

/// An agent's bundled logo or installed app icon, or the Agent space's sparkle pointer.
struct AgentIcon: View {
    let caller: String
    var size: CGFloat = 14

    var body: some View {
        // Supported clients: their bundled logo. Other known agents: the installed app's icon.
        // Browsa's own demo, and agents we don't recognise: the Agent space's sparkle pointer.
        if let image = AgentIdentity.icon(for: caller) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: AgentIdentity.symbol).font(.system(size: size * 0.8)).frame(width: size, height: size)
        }
    }
}
