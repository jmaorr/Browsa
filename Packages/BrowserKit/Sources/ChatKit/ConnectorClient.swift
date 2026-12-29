import Foundation
import Extensibility

/// One thing a connected app can do.
public struct ConnectorTool: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let title: String
    public let description: String
    public let schema: JSONValue
    /// The app says it only looks things up. A hint from the app itself, so it only decides whether Browsa
    /// asks by default.
    public let readsOnly: Bool
}

/// Talks to one connected app over MCP's Streamable HTTP. One request at a time.
public actor ConnectorClient {
    public static let version = "2025-11-25"
    /// The most of one answer that goes on to the AI.
    static let limit = 40_000

    let server: URL
    private let http: URLSession
    private var token: String?
    private var sessionID: String?
    private var version = ConnectorClient.version
    private var isReady = false
    private var nextID = 1

    public init(server: URL, session: URLSession, token: String?) { self.server = server; http = session; self.token = token }

    public func use(token: String?) { self.token = token }

    public func tools() async throws -> [ConnectorTool] {
        try await ready()
        var out: [ConnectorTool] = []
        var cursor: String?
        for _ in 0..<20 {
            let r = try await request("tools/list", cursor.map { ["cursor": .string($0)] } ?? [:])
            for t in r["tools"]?.array ?? [] {
                guard let name = t["name"]?.string else { continue }
                out.append(ConnectorTool(name: name, title: t["title"]?.string ?? t["annotations"]?["title"]?.string ?? Self.words(name),
                                         description: t["description"]?.string ?? "", schema: t["inputSchema"] ?? ["type": "object", "properties": [:]],
                                         readsOnly: t["annotations"]?["readOnlyHint"]?.bool ?? false))
            }
            cursor = r["nextCursor"]?.string
            if cursor == nil { break }
        }
        return out
    }

    public func call(_ tool: String, _ arguments: JSONValue) async throws -> AgentTool.Result {
        try await ready()
        let r = try await request("tools/call", ["name": .string(tool), "arguments": arguments])
        var content: [AgentTool.Content] = []
        var room = Self.limit
        for c in r["content"]?.array ?? [] {
            switch c["type"]?.string {
            case "image": if let d = c["data"]?.string, let m = c["mimeType"]?.string { content.append(.image(base64: d, mimeType: m)) }
            default:
                guard room > 0, let s = c["text"]?.string ?? c["resource"]?["text"]?.string ?? c["uri"]?.string else { continue }
                content.append(.text(s.count > room ? s.prefix(room) + String(localized: "\n(There was more, which was left out.)") : s))
                room -= s.count
            }
        }
        if content.isEmpty, let s = r["structuredContent"], let d = try? s.data() { content = [.text(String(decoding: d.prefix(Self.limit), as: UTF8.self))] }
        return AgentTool.Result(content, isError: r["isError"]?.bool ?? false)
    }

    /// "create_issue" → "Create issue"
    static func words(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "[_-]+", with: " ", options: .regularExpression)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private func ready() async throws {
        guard !isReady else { return }
        sessionID = nil
        version = Self.version
        let r = try await send("initialize", ["protocolVersion": .string(Self.version), "capabilities": [:],
                                              "clientInfo": ["name": "Browsa", "version": "1"]])
        version = r["protocolVersion"]?.string ?? Self.version
        _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"], id: nil)
        isReady = true
    }

    private func request(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        do { return try await send(method, params) } catch is SessionEnded {
            // The app forgot the session: start another, once.
            isReady = false
            try await ready()
            do { return try await send(method, params) } catch is SessionEnded { throw ConnectorSignIn.odd }
        }
    }

    private struct SessionEnded: Error {}

    private func send(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        let id = nextID; nextID += 1
        let o = try await post(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params], id: id)
        if let e = o?["error"] { throw ConnectorError(e["message"]?.string ?? String(localized: "The app had a problem.")) }
        guard let r = o?["result"] else { throw ConnectorSignIn.odd }
        return r
    }

    private func post(_ message: JSONValue, id: Int?) async throws -> JSONValue? {
        var r = URLRequest(url: server)
        r.httpMethod = "POST"
        r.httpBody = try message.data()
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if message["method"]?.string != "initialize" { r.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version") }
        if let sessionID { r.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let token { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        // The token must not follow a redirect to another site.
        let (bytes, response) = try await http.bytes(for: r, delegate: StaysPut())
        guard let h = response as? HTTPURLResponse else { throw ConnectorSignIn.odd }
        switch h.statusCode {
        case 200..<300: break
        case 401: throw ConnectorError("Sign in to use this app.", kind: .signIn, challenge: h.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
        case 403: throw ConnectorError(String(localized: "This app didn’t allow that. You may need to sign in again and give it more access."), kind: .signIn,
                                       challenge: h.value(forHTTPHeaderField: "WWW-Authenticate"))
        case 404 where sessionID != nil: throw SessionEnded()
        default: throw ConnectorError(String(localized: "The app couldn’t answer (error \(String(h.statusCode)))."))
        }
        if let s = h.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = s }
        guard let id else { return nil }
        if h.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true {
            // Each event is one line here; ones that aren't our answer (progress, logs) are passed over.
            for try await line in bytes.lines where line.hasPrefix("data:") {
                if let o = try? JSONValue(data: Data(line.dropFirst(5).utf8)), o["id"]?.int == id { return o }
            }
            throw ConnectorError(String(localized: "The app stopped before it answered."))
        }
        var data = Data()
        for try await b in bytes { data.append(b); if data.count > 8_000_000 { throw ConnectorError(String(localized: "The app’s answer was too long.")) } }
        return try JSONValue(data: data)
    }

}
