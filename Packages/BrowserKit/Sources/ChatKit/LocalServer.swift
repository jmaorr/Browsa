import Foundation
import Extensibility

/// The apps that run AI models on your own computer and answer the way OpenAI does.
public enum LocalServer: String, Codable, CaseIterable, Sendable, Identifiable {
    case omlx, lmStudio, llamaCpp, ollama, other
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .omlx: "oMLX"
        case .lmStudio: "LM Studio"
        case .llamaCpp: "llama.cpp"
        case .ollama: "Ollama"
        case .other: String(localized: "Other Local Server")
        }
    }

    /// Where each listens unless it was changed.
    public var defaultAddress: String {
        switch self {
        case .omlx: "http://127.0.0.1:8000/v1"
        case .lmStudio: "http://127.0.0.1:1234/v1"
        case .llamaCpp: "http://127.0.0.1:8080/v1"
        case .ollama: "http://127.0.0.1:11434/v1"
        case .other: "http://127.0.0.1:8000/v1"
        }
    }

    /// A typed address, tidied: "localhost:1234" and "http://localhost:1234/v1/" both work.
    public static func address(_ typed: String) -> URL? {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), ["http", "https"].contains(c.scheme?.lowercased() ?? ""),
              c.host?.isEmpty == false, c.user == nil, c.query == nil, c.fragment == nil else { return nil }
        if c.path.isEmpty { c.path = "/v1" }
        return c.url
    }

    /// Only an address on this computer itself. Text from private tabs may go there and nowhere else.
    public static func isThisMac(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased().trimmingCharacters(in: ["[", "]"])
        if host == "localhost" || host == "::1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return parts.count == 4 && parts[0] == 127 && !parts.contains(nil)
    }

    /// The models a server lists. Ones that can't chat are left out when it says so or the name does.
    public static func models(_ data: Data) -> [String] {
        let list = (try? JSONValue(data: data))?["data"]?.array ?? []
        let other = ["embed", "rerank", "whisper", "tts", "ocr"]
        return list.compactMap { m in
            guard let id = m["id"]?.string, !other.contains(where: id.lowercased().contains) else { return nil }
            if let type = m["type"]?.string, ["embeddings", "embedding", "reranker", "audio"].contains(type) { return nil }
            return id
        }
    }
}
