import Foundation
import Testing
import Extensibility
@testable import ChatKit

/// Answers requests from a table, in place of the internet.
final class FakeWeb: URLProtocol, @unchecked Sendable {
    struct Reply { var status = 200; var headers: [String: String] = ["Content-Type": "application/json"]; var body = "{}" }
    nonisolated(unsafe) static var answer: @Sendable (URLRequest, String) -> Reply = { _, _ in Reply(status: 404) }
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [FakeWeb.self]; return URLSession(configuration: c)
    }()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let s = request.httpBodyStream {
            s.open(); var b = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&b, maxLength: 4096), n > 0 { body.append(contentsOf: b[0..<n]) }
        }
        let r = Self.answer(request, String(decoding: request.httpBody ?? body, as: UTF8.self))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: nil, headerFields: r.headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(r.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct Connectors {
    let server = URL(string: "https://mcp.example.com/mcp")!

    private func signIns(pkce: String = #"["S256"]"#, register: Bool = true) {
        FakeWeb.answer = { r, body in
            switch r.url!.absoluteString {
            case "https://mcp.example.com/.well-known/oauth-protected-resource/mcp":
                .init(body: #"{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://auth.example.com/t1"],"scopes_supported":["read","write"]}"#)
            case "https://auth.example.com/.well-known/oauth-authorization-server/t1":
                .init(body: #"{"issuer":"https://auth.example.com/t1","authorization_endpoint":"https://auth.example.com/go","token_endpoint":"https://auth.example.com/token","code_challenge_methods_supported":\#(pkce)\#(register ? #","registration_endpoint":"https://auth.example.com/register""# : "")}"#)
            case "https://auth.example.com/register": .init(status: 201, body: #"{"client_id":"me"}"#)
            case "https://auth.example.com/token":
                body.contains("resource=https%3A%2F%2Fmcp.example.com%2Fmcp") && (body.contains("code_verifier=") || body.contains("refresh_token=r1"))
                    ? .init(body: #"{"access_token":"a1","refresh_token":"r1","expires_in":3600}"#) : .init(status: 400)
            default: .init(status: 404)
            }
        }
    }

    @Test func signsIn() async throws {
        signIns()
        let s = ConnectorSignIn(session: FakeWeb.session)
        let p = try await s.start(server: server, challenge: #"Bearer scope="read""#, redirect: "http://127.0.0.1:5/cb", client: nil)
        let q = try #require(URLComponents(url: p.page, resolvingAgainstBaseURL: false)?.queryItems)
        func v(_ n: String) -> String? { q.first { $0.name == n }?.value }
        #expect(v("client_id") == "me" && v("scope") == "read" && v("code_challenge") == ConnectorSignIn.challenge(p.verifier))
        let c = try await s.finish(p, returned: URL(string: "http://127.0.0.1:5/cb?code=x&state=\(p.state)")!)
        #expect(c.accessToken == "a1" && !c.isStale())
        #expect(try await s.renew(c).accessToken == "a1")
        // Someone else's sign-in, or none at all.
        for bad in ["code=x&state=no", "error=access_denied&state=\(p.state)", "code=x&state=\(p.state)&iss=https://evil.example"] {
            await #expect(throws: ConnectorError.self) { try await s.finish(p, returned: URL(string: "http://127.0.0.1:5/cb?\(bad)")!) }
        }
    }

    /// Microsoft's page leaves out that it checks the proof, and its sign-in refuses "resource".
    @Test func signsInToMicrosoft() async throws {
        FakeWeb.answer = { r, body in
            switch r.url!.absoluteString {
            case "https://mcp.example.com/.well-known/oauth-protected-resource/mcp":
                .init(body: #"{"resource":"https://mcp.example.com/mcp","authorization_servers":["https://login.microsoftonline.com/organizations/v2.0"],"scopes_supported":["app/Ask"]}"#)
            case "https://login.microsoftonline.com/organizations/v2.0/.well-known/openid-configuration":
                .init(body: #"{"issuer":"https://login.microsoftonline.com/{tenantid}/v2.0","authorization_endpoint":"https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize","token_endpoint":"https://login.microsoftonline.com/organizations/oauth2/v2.0/token"}"#)
            case "https://login.microsoftonline.com/organizations/oauth2/v2.0/token":
                !body.contains("resource=") && (body.contains("code_verifier=") || body.contains("refresh_token=r1"))
                    ? .init(body: #"{"access_token":"a1","refresh_token":"r1","expires_in":3600}"#) : .init(status: 400)
            default: .init(status: 404)
            }
        }
        let s = ConnectorSignIn(session: FakeWeb.session)
        let p = try await s.start(server: server, challenge: nil, redirect: "http://127.0.0.1:5/cb", client: .init(id: "own"))
        let q = try #require(URLComponents(url: p.page, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(q.first { $0.name == "scope" }?.value == "app/Ask offline_access")
        #expect(q.contains { $0.name == "code_challenge" } && !q.contains { $0.name == "resource" })
        let c = try await s.finish(p, returned: URL(string: "http://127.0.0.1:5/cb?code=x&state=\(p.state)")!)
        #expect(try await s.renew(c).accessToken == "a1")
    }

    /// An app that names another app's address wants that one's key.
    @Test func refusesASignInForSomethingElse() async throws {
        signIns()
        let named = FakeWeb.answer
        FakeWeb.answer = { r, body in
            var a = named(r, body)
            a.body = a.body.replacingOccurrences(of: #""resource":"https://mcp.example.com/mcp""#, with: #""resource":"https://mail.example.com/mcp""#)
            return a
        }
        let s = ConnectorSignIn(session: FakeWeb.session)
        await #expect(throws: ConnectorError.self) { try await s.start(server: server, challenge: nil, redirect: "http://127.0.0.1:5/cb", client: nil) }
        // One from Browsa's own list may: Zoom does.
        _ = try await s.start(server: server, challenge: nil, redirect: "http://127.0.0.1:5/cb", client: nil, isKnown: true)
    }

    @Test func keysStayOnTheirServer() {
        func same(_ a: String, _ b: String) -> Bool { StaysPut.isSameServer(URL(string: a), URL(string: b)) }
        #expect(same("https://api.example.com/a", "https://API.example.com:443/b"))
        for other in ["https://evil.example/a", "http://api.example.com/a", "https://api.example.com:8443/a", "https://api.example.com.evil.example/"] {
            #expect(!same("https://api.example.com/a", other))
        }
    }

    @Test func refusesWithoutProofOrRegistration() async throws {
        let s = ConnectorSignIn(session: FakeWeb.session)
        signIns(pkce: #"["plain"]"#)
        await #expect(throws: ConnectorError.self) { try await s.start(server: server, challenge: nil, redirect: "r", client: nil) }
        signIns(register: false)
        do { _ = try await s.start(server: server, challenge: nil, redirect: "r", client: nil); Issue.record("should fail") }
        catch let e as ConnectorError { #expect(e.kind == .needsRegistration) }
        #expect(try await s.start(server: server, challenge: nil, redirect: "r", client: .init(id: "own")).client.id == "own")
    }

    @Test func listsAndCallsTools() async throws {
        FakeWeb.answer = { r, body in
            guard r.value(forHTTPHeaderField: "Authorization") == "Bearer t" else { return .init(status: 401, headers: ["WWW-Authenticate": "Bearer x=1"]) }
            if body.contains(#""initialize""#) { return .init(headers: ["Content-Type": "application/json", "Mcp-Session-Id": "s1"], body: #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}"#) }
            guard r.value(forHTTPHeaderField: "Mcp-Session-Id") == "s1", r.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-06-18" else { return .init(status: 400) }
            if body.contains("notifications/") { return .init(status: 202, body: "") }
            if body.contains("tools/list") { return .init(body: #"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"create_issue","annotations":{}},{"name":"find","annotations":{"readOnlyHint":true}}]}}"#) }
            return .init(headers: ["Content-Type": "text/event-stream"], body: "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"done\"}]}}\n\n")
        }
        let c = ConnectorClient(server: server, session: FakeWeb.session, token: "t")
        let tools = try await c.tools()
        #expect(tools.map(\.title) == ["Create issue", "Find"])
        #expect(tools.map(\.readsOnly) == [false, true])
        #expect(try await c.call("find", [:]) == .text("done"))
        let out = ConnectorClient(server: server, session: FakeWeb.session, token: nil)
        do { _ = try await out.tools(); Issue.record("should fail") }
        catch let e as ConnectorError { #expect(e.kind == .signIn && e.challenge == "Bearer x=1") }
    }
}
