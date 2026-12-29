import Foundation

/// A skill: instructions for a kind of task, in a SKILL.md file with a name and a description at the top. The
/// same files Claude Code and others use, so one made there works here.
public struct ChatSkill: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var about: String
    public var instructions: String
    public init(name: String, about: String, instructions: String) { self.name = name; self.about = about; self.instructions = instructions }

    /// Reads a SKILL.md. Nil without a name or without instructions.
    public init?(markdown: String, fallbackName: String? = nil) {
        var lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var fields: [String: String] = [:]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            var key: String?
            for line in lines[1..<end] {
                if let c = line.firstIndex(of: ":"), line.first?.isWhitespace == false {
                    let k = line[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
                    // "|" and ">" start text on the lines after.
                    fields[k] = ["|", ">", "|-", ">-"].contains(v) ? "" : v.trimmingCharacters(in: ["\"", "'"])
                    key = k
                } else if let key {
                    fields[key] = ((fields[key] ?? "") + " " + line.trimmingCharacters(in: .whitespaces)).trimmingCharacters(in: .whitespaces)
                }
            }
            lines.removeSubrange(0...end)
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = Self.slug(fields["name"] ?? fallbackName ?? "")
        guard !name.isEmpty, !body.isEmpty else { return nil }
        self.init(name: name, about: fields["description"] ?? "", instructions: body)
    }

    public var markdown: String {
        let about = about.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\"", with: "'")
        return "---\nname: \(name)\ndescription: \"\(about)\"\n---\n\n\(instructions)\n"
    }

    /// Typed after "/", so: small letters, digits and dashes.
    public static func slug(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil).split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    }

    /// "/name the rest" → the skill and the rest.
    public static func called(in text: String, from skills: [ChatSkill]) -> (skill: ChatSkill, rest: String)? {
        guard text.hasPrefix("/") else { return nil }
        let parts = text.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let name = parts.first, let s = skills.first(where: { $0.name == name.lowercased() }) else { return nil }
        return (s, parts.count > 1 ? String(parts[1]) : "")
    }
}
