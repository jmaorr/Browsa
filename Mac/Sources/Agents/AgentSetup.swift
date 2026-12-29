import AppKit
import Foundation
import Observation

/// The coding agents Browsa can add itself to in one click, and where each keeps its MCP settings.
/// Grok Build keeps the `cursor` case, caller and configuration path for compatibility with Cursor setups.
enum AgentClient: String, CaseIterable, Identifiable, Sendable {
    case claudeCode = "Claude Code", codex = "Codex", cursor = "Grok Build", vsCode = "VS Code"
    case mistralVibe = "Mistral Vibe", openCode = "OpenCode"

    var id: String { rawValue }

    /// The name it connects as, for its app icon.
    var caller: String {
        switch self {
        case .claudeCode: "claude-code"
        case .codex: "codex"
        case .cursor: "cursor"
        case .vsCode: "vscode"
        case .mistralVibe: "mistral-vibe"
        case .openCode: "opencode"
        }
    }

    /// Whether a connected agent's name ("claude-code", "codex-mcp-client", "Visual Studio Code") is this one.
    func matches(_ name: String) -> Bool {
        let n = name.lowercased()
        switch self {
        case .claudeCode: return n.contains("claude")
        case .codex: return n.contains("codex")
        case .cursor: return n.contains("cursor") || n.contains("grok")
        case .vsCode: return n.contains("visual studio") || n.contains("vscode") || n.contains("copilot")
        case .mistralVibe: return n.contains("mistral") || n.contains("vibe")
        case .openCode: return n.contains("opencode") || n.contains("open code")
        }
    }

    /// The file Browsa writes, for the ones it sets up by file. Claude Code goes through its own `claude` command.
    func configFile(in home: URL) -> URL? {
        let fm = FileManager.default
        switch self {
        case .claudeCode: return nil
        case .codex: return home.appending(path: ".codex/config.toml")
        case .cursor: return home.appending(path: ".cursor/mcp.json")
        case .vsCode: return home.appending(path: "Library/Application Support/Code/User/mcp.json")
        case .mistralVibe: return home.appending(path: ".vibe/config.toml")
        case .openCode:
            let directory = home.appending(path: ".config/opencode")
            let json = directory.appending(path: "opencode.json")
            let jsonc = directory.appending(path: "opencode.jsonc")
            // OpenCode loads .jsonc after .json, so jsonc wins on conflicting keys. Prefer the
            // existing .jsonc; fall back to .json, then create .json when neither exists.
            return fm.fileExists(atPath: jsonc.path) ? jsonc : json
        }
    }

    /// Shown under the Add button, before it's pressed.
    var addHint: String {
        switch self {
        case .claudeCode: String(localized: "Adds Browsa for every project, using the claude command.")
        case .codex: String(localized: "Adds Browsa to ~/.codex/config.toml.")
        case .cursor: String(localized: "Adds Browsa to ~/.cursor/mcp.json.")
        case .vsCode: String(localized: "Adds Browsa to VS Code's mcp.json, for Copilot's agent mode.")
        case .mistralVibe: String(localized: "Adds Browsa to ~/.vibe/config.toml.")
        case .openCode: String(localized: "Adds Browsa to ~/.config/opencode/opencode.json (or opencode.jsonc).")
        }
    }

    /// What to do once it's added, until the agent calls.
    var nextStep: String {
        switch self {
        case .claudeCode: String(localized: "Start a new Claude Code session. It connects on its first call.")
        case .codex: String(localized: "Restart Codex. It connects on its first call.")
        case .cursor: String(localized: "Restart Grok Build if it's open. It connects on its first call.")
        case .vsCode: String(localized: "Open Copilot Chat in Agent mode. Browsa is listed under MCP Servers.")
        case .mistralVibe: String(localized: "Restart Vibe or start a new session. It connects on its first call.")
        case .openCode: String(localized: "Restart OpenCode. It connects on its first call.")
        }
    }

    /// Where to paste the setup by hand.
    var manualHint: String {
        switch self {
        case .claudeCode: String(localized: "Or paste this into Terminal:")
        case .codex: String(localized: "Or add this to ~/.codex/config.toml:")
        case .cursor: String(localized: "Or add this to ~/.cursor/mcp.json, inside \"mcpServers\":")
        case .vsCode: String(localized: "Or add this to VS Code's mcp.json, inside \"servers\":")
        case .mistralVibe: String(localized: "Or add this to ~/.vibe/config.toml:")
        case .openCode: String(localized: "Or add this to ~/.config/opencode/opencode.json, inside \"mcp.servers\":")
        }
    }

    /// The exact setup text, token included.
    func setupText(name: String, url: String, token: String) -> String {
        switch self {
        case .claudeCode:
            // User scope: Browsa is there in every project, not just the folder it was added from.
            return "claude mcp add --scope user --transport http \(name) \(url) --header \"Authorization: Bearer \(token)\""
        case .codex:
            return """
                [mcp_servers.\(name)]
                url = "\(url)"
                http_headers = { Authorization = "Bearer \(token)" }
                """
        case .cursor:
            return """
                "\(name)": {
                  "url": "\(url)",
                  "headers": { "Authorization": "Bearer \(token)" }
                }
                """
        case .vsCode:
            return """
                "\(name)": {
                  "type": "http",
                  "url": "\(url)",
                  "headers": { "Authorization": "Bearer \(token)" }
                }
                """
        case .mistralVibe:
            return """
                [[mcp_servers]]
                name = "\(name)"
                transport = "streamable-http"
                url = "\(url)"

                [mcp_servers.auth]
                type = "static"
                headers = { Authorization = "Bearer \(token)" }
                """
        case .openCode:
            return """
                "\(name)": {
                  "type": "remote",
                  "url": "\(url)",
                  "oauth": false,
                  "headers": { "Authorization": "Bearer \(token)" }
                }
                """
        }
    }
}

/// One-click setup for each agent, and whether each already has Browsa (and with which token).
///
/// Claude Code is added with its own `claude mcp add` (at user scope). The other clients keep
/// their MCP servers in a file, so Browsa adds its entry there and leaves the rest as it was.
/// Needs Browsa outside the App Sandbox, which the Mac app is (Developer ID).
@MainActor @Observable
final class AgentSetup {
    enum State: Equatable {
        case idle
        case working
        /// Added (or updated). The agent picks it up in its next session.
        case added
        case notInstalled
        case failed(String)
    }

    /// What's in the agent's settings now.
    enum Found: Equatable {
        case unknown
        case notAdded
        case added
        /// Added, but with a token Browsa no longer accepts (reset since, or copied from another Mac).
        case oldToken
    }

    private(set) var state: [AgentClient: State] = [:]
    private(set) var found: [AgentClient: Found] = [:]
    /// Whether each agent looks installed on this Mac.
    private(set) var installed: [AgentClient: Bool] = [:]
    /// Injectable so setup can be exercised against a temporary home, never a person's real configs.
    private let home: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    func state(_ client: AgentClient) -> State { state[client] ?? .idle }
    func found(_ client: AgentClient) -> Found { found[client] ?? .unknown }

    /// Adds Browsa to an agent, or updates the entry it has (an old port or token, say).
    func add(_ client: AgentClient, name: String, url: String, token: String) async {
        state[client] = .working
        let result: State
        switch client {
        case .claudeCode:
            result = await Self.addToClaudeCode(name: name, url: url, token: token)
        case .codex:
            result = write(client) { Self.codexConfig(replacing: $0, name: name, url: url, token: token) }.0
        case .cursor:
            result = write(client) { try Self.jsonConfig(replacing: $0, key: "mcpServers", name: name,
                                                          entry: ["url": url, "headers": ["Authorization": "Bearer \(token)"]]) }.0
        case .vsCode:
            result = write(client) { try Self.jsonConfig(replacing: $0, key: "servers", name: name,
                                                          entry: ["type": "http", "url": url, "headers": ["Authorization": "Bearer \(token)"]]) }.0
        case .mistralVibe:
            result = write(client) { try Self.vibeConfig(replacing: $0, name: name, url: url, token: token) }.0
        case .openCode:
            result = write(client) { try Self.jsonConfig(replacing: $0, key: "servers", name: name,
                                                          entry: ["type": "remote", "url": url, "oauth": false,
                                                                  "headers": ["Authorization": "Bearer \(token)"]], parent: "mcp") }.0
        }
        state[client] = result
        if result == .added { found[client] = .added; installed[client] = true }
    }

    /// Takes Browsa out of an agent again. Returns false when nothing was removed.
    @discardableResult
    func remove(_ client: AgentClient, name: String) async -> Bool {
        let ok: Bool
        switch client {
        case .claudeCode:
            guard let claude = await Self.findClaude() else { state[client] = .notInstalled; return false }
            ok = await Self.run(claude, ["mcp", "remove", "--scope", "user", name]).status == 0
        case .codex:
            let (result, changed) = write(client) { Self.codexConfig(replacing: $0, name: name, url: nil, token: nil) }
            ok = result == .added && changed
        case .cursor:
            let (result, changed) = write(client) { try Self.jsonConfig(replacing: $0, key: "mcpServers", name: name, entry: nil) }
            ok = result == .added && changed
        case .vsCode:
            let (result, changed) = write(client) { try Self.jsonConfig(replacing: $0, key: "servers", name: name, entry: nil) }
            ok = result == .added && changed
        case .mistralVibe:
            let (result, changed) = write(client) { try Self.vibeConfig(replacing: $0, name: name, url: nil, token: nil) }
            ok = result == .added && changed
        case .openCode:
            let (result, changed) = write(client) { try Self.jsonConfig(replacing: $0, key: "servers", name: name, entry: nil, parent: "mcp") }
            ok = result == .added && changed
        }
        if ok { state[client] = .idle; found[client] = .notAdded }
        return ok
    }

    func reset(_ client: AgentClient) { state[client] = .idle }

    /// Looks at each agent's settings: installed, added, and whether its token is the current one.
    func refresh(name: String, token: String) async {
        let claude = await Self.findClaude()
        for client in AgentClient.allCases {
            installed[client] = client == .claudeCode ? claude != nil : Self.looksInstalled(client, home: home)
            found[client] = await lookUp(client, name: name, token: token)
        }
    }

    /// After Reset Token: every agent that has Browsa gets the new one.
    /// Returns the agents it updated.
    func updateAll(name: String, url: String, oldToken: String, token: String) async -> [AgentClient] {
        var updated: [AgentClient] = []
        for client in AgentClient.allCases {
            let had = await lookUp(client, name: name, token: oldToken)
            guard had == .added || had == .oldToken else { continue }
            await add(client, name: name, url: url, token: token)
            if state(client) == .added { updated.append(client) }
        }
        return updated
    }

    // MARK: Claude Code

    private static func addToClaudeCode(name: String, url: String, token: String) async -> State {
        guard let claude = await findClaude() else { return .notInstalled }
        // Replacing: `mcp add` refuses a name that exists.
        _ = await run(claude, ["mcp", "remove", "--scope", "user", name])
        let result = await run(claude, ["mcp", "add", "--scope", "user", "--transport", "http", name, url,
                                        "--header", "Authorization: Bearer \(token)"])
        if result.status == 0 { return .added }
        let why = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(why.isEmpty ? String(localized: "Claude Code couldn't add Browsa (exit \(String(result.status))).") : String(why.prefix(240)))
    }

    /// Apps don't get your shell's PATH, so look where the installers put it, then ask your shell
    /// the way Terminal starts it (interactive and login, so ~/.zshrc and nvm count too).
    nonisolated static func findClaude() async -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude",
                          "/usr/local/bin/claude", "\(home)/.npm-global/bin/claude", "\(home)/.bun/bin/claude",
                          "\(home)/.volta/bin/claude", "\(home)/.asdf/shims/claude", "\(home)/.local/share/mise/shims/claude",
                          "\(home)/Library/pnpm/claude", "\(home)/.yarn/bin/claude"]
        // nvm: one folder per Node version, newest first.
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvm) {
            candidates += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin/claude" }
        }
        if let found = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) { return found }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        for flags in ["-lc", "-ilc"] {
            let r = await run(shell, [flags, "command -v claude"], timeout: 8)
            let path = r.output.split(separator: "\n").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if r.status == 0, path.hasPrefix("/"), fm.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    // MARK: Looking

    private nonisolated static func looksInstalled(_ client: AgentClient, home: URL) -> Bool {
        let fm = FileManager.default
        let homePath = home.path
        let apps: [String]
        let paths: [String]
        switch client {
        case .claudeCode: return false
        case .codex: apps = ["com.openai.codex"]; paths = ["\(homePath)/.codex"]
        case .cursor: apps = ["com.todesktop.230313mzl4w4u92"]; paths = ["\(homePath)/.cursor"]
        case .vsCode: apps = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]; paths = ["\(homePath)/Library/Application Support/Code/User"]
        case .mistralVibe:
            apps = ["ai.mistral.lechat.desktop"]
            paths = ["\(homePath)/.vibe", "/opt/homebrew/bin/vibe", "/usr/local/bin/vibe", "\(homePath)/.local/bin/vibe"]
        case .openCode:
            apps = []
            paths = ["\(homePath)/.config/opencode", "\(homePath)/.opencode", "/opt/homebrew/bin/opencode",
                     "/usr/local/bin/opencode", "\(homePath)/.local/bin/opencode"]
        }
        return apps.contains { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            || paths.contains { fm.fileExists(atPath: $0) }
    }

    /// Whether the agent has Browsa, and with which token. Only reads.
    private func lookUp(_ client: AgentClient, name: String, token: String) async -> Found {
        let header = "Bearer \(token)"
        func compare(_ auth: String?) -> Found { auth == nil ? .notAdded : auth == header ? .added : .oldToken }
        switch client {
        case .claudeCode:
            // User-scope servers live at the top of ~/.claude.json.
            let file = home.appending(path: ".claude.json")
            guard let root = Self.readJSON(file) else { return .unknown }
            guard let entry = (root["mcpServers"] as? [String: Any])?[name] as? [String: Any] else { return .notAdded }
            return compare((entry["headers"] as? [String: Any])?["Authorization"] as? String ?? "")
        case .codex:
            guard let file = client.configFile(in: home) else { return .unknown }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .notAdded }
            guard let block = Self.codexBlock(in: text, name: name) else { return .notAdded }
            return block.contains(header) ? .added : .oldToken
        case .cursor, .vsCode:
            guard let file = client.configFile(in: home) else { return .unknown }
            guard let root = Self.readJSON(file, lenient: true) else { return .notAdded }
            let key = client == .cursor ? "mcpServers" : "servers"
            guard let entry = (root[key] as? [String: Any])?[name] as? [String: Any] else { return .notAdded }
            return compare((entry["headers"] as? [String: Any])?["Authorization"] as? String ?? "")
        case .mistralVibe:
            guard let file = client.configFile(in: home) else { return .unknown }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return .notAdded }
            guard let block = Self.vibeBlock(in: text, name: name) else { return .notAdded }
            return block.contains(header) ? .added : .oldToken
        case .openCode:
            guard let file = client.configFile(in: home) else { return .unknown }
            guard let root = Self.readJSON(file, lenient: true) else { return .notAdded }
            guard let mcp = root["mcp"] as? [String: Any], let servers = mcp["servers"] as? [String: Any],
                  let entry = servers[name] as? [String: Any] else { return .notAdded }
            return compare((entry["headers"] as? [String: Any])?["Authorization"] as? String ?? "")
        }
    }

    private nonisolated static func readJSON(_ file: URL, lenient: Bool = false) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: lenient ? [.json5Allowed] : [])) as? [String: Any]
    }

    // MARK: Writing

    struct Unreadable: Error {}

    /// Reads the agent's file (or nothing, when there isn't one), changes it, and writes it back in one go.
    /// Returns the resulting state and whether the file's text actually changed.
    private func write(_ client: AgentClient, _ change: (String) throws -> String) -> (State, changed: Bool) {
        guard let file = client.configFile(in: home) else { return (.failed(String(localized: "Nothing to write for \(client.rawValue).")), false) }
        let fm = FileManager.default
        do {
            // A file that's there but can't be read isn't an empty one: writing would lose what's in it.
            var old = ""
            if fm.fileExists(atPath: file.path) {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw Unreadable() }
                old = text
            }
            let new = try change(old)
            if new == old { return (.added, false) }
            let isNew = !fm.fileExists(atPath: file.path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A copy of what was there, once, in case anyone wants it back.
            if !old.isEmpty {
                let backup = file.appendingPathExtension("before-browsa")
                // Copied, not written again, so it's as private as the file it's a copy of.
                if !fm.fileExists(atPath: backup.path) { try? fm.copyItem(at: file.resolvingSymlinksInPath(), to: backup) }
            }
            // Through a link (settings kept in a dotfiles folder) to the file itself: writing in one go would
            // otherwise put a plain file in the link's place.
            try new.write(to: file.resolvingSymlinksInPath(), atomically: true, encoding: .utf8)
            // It holds the token, so only you can read it.
            if isNew { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            return (.added, true)
        } catch is Unreadable {
            return (.failed(String(localized: "\(file.path.replacingOccurrences(of: home.path, with: "~")) has comments or something else Browsa won't rewrite. Copy the setup below and paste it in yourself.")), false)
        } catch {
            return (.failed(error.localizedDescription), false)
        }
    }

    /// A JSON settings file with Browsa's entry set (or taken out, when `entry` is nil). Everything else stays.
    /// `parent` nests the server map for OpenCode's `mcp.servers`; the existing top-level users omit it.
    nonisolated static func jsonConfig(replacing text: String, key: String, name: String, entry: [String: Any]?,
                                       parent: String? = nil) throws -> String {
        var root: [String: Any] = [:]
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Strict JSON only: rewriting a file with comments would lose them.
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { throw Unreadable() }
            root = parsed
        }
        var container = parent.map { root[$0] as? [String: Any] ?? [:] } ?? root
        var servers = container[key] as? [String: Any] ?? [:]
        if servers[name] == nil, entry == nil { return text }
        servers[name] = entry
        container[key] = servers
        if let parent { root[parent] = container } else { root = container }
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// Codex's config.toml with Browsa's table set (or taken out, when `url` is nil). Other lines stay as they were.
    nonisolated static func codexConfig(replacing text: String, name: String, url: String?, token: String?) -> String {
        let table = "mcp_servers.\(name)"
        var kept: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("[") {
                let header = t.prefix { $0 != "]" }.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                skipping = header == table || header.hasPrefix(table + ".")
            }
            if !skipping { kept.append(line) }
        }
        while kept.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { kept.removeLast() }
        var out = kept.joined(separator: "\n")
        if let url, let token {
            if !out.isEmpty { out += "\n\n" }
            out += AgentClient.codex.setupText(name: name, url: url, token: token)
        }
        return out.isEmpty ? out : out + "\n"
    }

    /// Browsa's table in a config.toml, if it has one.
    private nonisolated static func codexBlock(in text: String, name: String) -> String? {
        let table = "mcp_servers.\(name)"
        var lines: [String] = []
        var inside = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("[") {
                let header = t.prefix { $0 != "]" }.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                inside = header == table || header.hasPrefix(table + ".")
            }
            if inside { lines.append(line) }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// One TOML table and the lines up to the next table header.
    private struct TOMLBlock {
        let header: String
        let arrayTable: Bool
        var lines: [String]
    }

    /// Whether a TOML table header is a plausible key: dot-separated bare segments
    /// ([A-Za-z0-9_-]+) or quoted segments. Anything else is likely a multiline value
    /// fragment (an array or string continuation line), not a real table header.
    private nonisolated static func isValidTOMLKey(_ header: String) -> Bool {
        let bareKeyChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        for segment in header.split(separator: ".", omittingEmptySubsequences: false) {
            let s = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { return false }
            if (s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2) ||
               (s.hasPrefix("'") && s.hasSuffix("'") && s.count >= 2) { continue }
            if s.rangeOfCharacter(from: bareKeyChars.inverted) != nil { return false }
        }
        return true
    }

    /// Splits TOML text into table blocks. Throws Unreadable when a line that starts with
    /// `[` is not a clean table header (content other than a comment after the closing
    /// bracket, or an implausible key): treating a multiline array/string fragment as a
    /// header would split a block and corrupt the file on rewrite.
    private nonisolated static func tomlBlocks(_ text: String) throws -> [TOMLBlock] {
        var blocks: [TOMLBlock] = []
        var current: TOMLBlock?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[[") {
                guard let close = trimmed.range(of: "]]" ) else { throw Unreadable() }
                let rest = trimmed[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard rest.isEmpty || rest.hasPrefix("#") else { throw Unreadable() }
                let header = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<close.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValidTOMLKey(header) else { throw Unreadable() }
                if let current { blocks.append(current) }
                current = TOMLBlock(header: header, arrayTable: true, lines: [line])
                continue
            }
            if trimmed.hasPrefix("[") {
                guard let close = trimmed.range(of: "]") else { throw Unreadable() }
                let rest = trimmed[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard rest.isEmpty || rest.hasPrefix("#") else { throw Unreadable() }
                let header = trimmed[trimmed.index(after: trimmed.startIndex)..<close.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValidTOMLKey(header) else { throw Unreadable() }
                if let current { blocks.append(current) }
                current = TOMLBlock(header: header, arrayTable: false, lines: [line])
                continue
            }
            if current == nil { current = TOMLBlock(header: "", arrayTable: false, lines: []) }
            current?.lines.append(line)
        }
        if let current { blocks.append(current) }
        return blocks
    }

    /// A Vibe [[mcp_servers]] entry and the [mcp_servers.*] child blocks that belong to it.
    /// In TOML a [mcp_servers.*] table always refers to the most recent [[mcp_servers]]
    /// element, even when unrelated tables intervene, so ownership is tracked by position.
    private struct VibeServerEntry {
        let blockIndex: Int
        let name: String?
        var childBlockIndices: [Int] = []
    }

    /// The name value from a [[mcp_servers]] block's lines, handling both quote styles
    /// and any whitespace before an optional trailing comment. Nil when absent or unparsable.
    private nonisolated static func vibeServerName(in block: TOMLBlock) -> String? {
        for line in block.lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let equals = trimmed.firstIndex(of: "=") else { continue }
            guard trimmed[..<equals].trimmingCharacters(in: .whitespacesAndNewlines) == "name" else { continue }
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespacesAndNewlines)
            for quote: Character in ["\"", "'"] {
                guard value.hasPrefix(String(quote)) else { continue }
                let afterOpen = value.index(after: value.startIndex)
                guard let close = value[afterOpen...].firstIndex(of: quote) else { return nil }
                let rest = value[value.index(after: close)...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard rest.isEmpty || rest.hasPrefix("#") else { return nil }
                return String(value[afterOpen..<close])
            }
            return nil
        }
        return nil
    }

    /// Identifies every [[mcp_servers]] entry and its owned [mcp_servers.*] child blocks.
    /// Throws Unreadable when a non-array [mcp_servers] table or an orphan [mcp_servers.*]
    /// block exists, because appending [[mcp_servers]] would then produce invalid TOML.
    private nonisolated static func vibeServerEntries(in blocks: [TOMLBlock]) throws -> [VibeServerEntry] {
        var entries: [VibeServerEntry] = []
        var currentEntryIndex: Int?
        for (index, block) in blocks.enumerated() {
            if block.arrayTable && block.header == "mcp_servers" {
                entries.append(VibeServerEntry(blockIndex: index, name: vibeServerName(in: block)))
                currentEntryIndex = entries.count - 1
            } else if !block.arrayTable && block.header == "mcp_servers" {
                throw Unreadable()
            } else if !block.arrayTable && block.header.hasPrefix("mcp_servers.") {
                guard let entryIndex = currentEntryIndex else { throw Unreadable() }
                entries[entryIndex].childBlockIndices.append(index)
            }
        }
        return entries
    }

    /// Vibe's config.toml with Browsa's array entry set (or taken out, when `url` is nil).
    /// Other servers and their comments stay as they were. Inline server arrays, non-array
    /// [mcp_servers] tables, and unparsable fragments need a manual edit.
    nonisolated static func vibeConfig(replacing text: String, name: String, url: String?, token: String?) throws -> String {
        let blocks = try tomlBlocks(text)
        for block in blocks where block.header.isEmpty {
            for line in block.lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.range(of: #"^mcp_servers\s*="#, options: .regularExpression) != nil { throw Unreadable() }
            }
        }
        let entries = try vibeServerEntries(in: blocks)
        var removedBlockIndices = Set<Int>()
        var found = false
        for entry in entries where entry.name == name {
            found = true
            removedBlockIndices.insert(entry.blockIndex)
            removedBlockIndices.formUnion(entry.childBlockIndices)
        }
        if url == nil, token == nil, !found { return text }
        let kept = blocks.enumerated().filter { !removedBlockIndices.contains($0.offset) }.map { $0.element }
        var lines = kept.flatMap(\.lines)
        while lines.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { lines.removeLast() }
        var out = lines.joined(separator: "\n")
        if let url, let token {
            if !out.isEmpty { out += "\n\n" }
            out += AgentClient.mistralVibe.setupText(name: name, url: url, token: token)
        }
        return out.isEmpty ? out : out + "\n"
    }

    /// Browsa's Vibe server entry and its auth table, if present. Nil when the file
    /// cannot be parsed safely or the entry is absent.
    nonisolated static func vibeBlock(in text: String, name: String) -> String? {
        guard let blocks = try? tomlBlocks(text),
              let entries = try? vibeServerEntries(in: blocks) else { return nil }
        for entry in entries where entry.name == name {
            let indices = ([entry.blockIndex] + entry.childBlockIndices).sorted()
            return indices.flatMap { blocks[$0].lines }.joined(separator: "\n")
        }
        return nil
    }

    // MARK: Running

    struct Result: Sendable { let status: Int32; let output: String }

    nonisolated static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 30) async -> Result {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            p.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: Result(status: proc.terminationStatus, output: String(decoding: data, as: UTF8.self)))
            }
            do { try p.run() } catch {
                cont.resume(returning: Result(status: -1, output: error.localizedDescription))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
}
