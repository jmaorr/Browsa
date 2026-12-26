import ChatKit
import BrowserCore
import SwiftUI

/// The user's skills: one SKILL.md in a folder each, the way Claude Code and others keep them.
@MainActor @Observable
final class ChatSkills {
    static let shared = ChatSkills()
    private(set) var skills: [ChatSkill] = []
    private static var folder: URL { AppFolders.support.appending(path: "Skills", directoryHint: .isDirectory) }

    private init() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        skills = folders.compactMap { f in
            (try? String(contentsOf: f.appending(path: "SKILL.md"), encoding: .utf8)).flatMap { ChatSkill(markdown: $0, fallbackName: f.lastPathComponent) }
        }.sorted { $0.name < $1.name }
    }

    func called(in text: String) -> (skill: ChatSkill, rest: String)? { ChatSkill.called(in: text, from: skills) }

    /// For the AI: which there are, so it can pick one itself.
    var list: String {
        skills.isEmpty ? "" : "\nThe user's skills, to read with skill_read when a task fits:\n" + skills.map { "- \($0.name): \($0.about)" }.joined(separator: "\n")
    }

    func save(_ s: ChatSkill, replacing old: String? = nil) throws {
        if let old, old != s.name { remove(old) }
        let folder = Self.folder.appending(path: s.name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(s.markdown.utf8).write(to: folder.appending(path: "SKILL.md"), options: .atomic)
        skills.removeAll { $0.name == s.name }
        skills = (skills + [s]).sorted { $0.name < $1.name }
    }

    func add(_ file: URL) throws {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        guard let s = ChatSkill(markdown: try String(contentsOf: file, encoding: .utf8), fallbackName: file.deletingLastPathComponent().lastPathComponent)
        else { throw ChatError(String(localized: "That file isn’t a skill. A skill is a SKILL.md with a name and instructions.")) }
        try save(s)
    }

    func remove(_ name: String) {
        skills.removeAll { $0.name == name }
        try? FileManager.default.trashItem(at: Self.folder.appending(path: name, directoryHint: .isDirectory), resultingItemURL: nil)
    }
}
