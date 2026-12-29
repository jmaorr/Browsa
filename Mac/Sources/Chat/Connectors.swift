import BrowserCore
import ChatKit
import Extensibility
import Network
import SwiftUI

/// An app Chat can use for the user, over MCP.
struct Connector: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var address: URL
    var symbol = "app.connected.to.app.below.fill"
    var isOn = true
    var tools: [ConnectorTool] = []
    /// Tools the user said always yes to.
    var allowed: Set<String> = []
    var needsSignIn = false
}

/// The apps Browsa knows, and how each lets a browser in.
struct ConnectorOffer: Identifiable {
    enum Way {
        /// The app takes any browser: sign in on its own page and that's it.
        case signIn
        /// A key the user makes there.
        case token(String, URL)
        /// Only takes apps it has registered. Until Browsa is one, the user can bring their own.
        case ownApp(URL)
    }
    let id: String, name: String, address: URL, site: URL, way: Way

    private init(_ id: String, _ name: String, _ address: String, _ site: String, _ way: Way) {
        self.id = id; self.name = name; self.address = URL(string: address)!; self.site = URL(string: site)!; self.way = way
    }

    private static let google = Way.ownApp(URL(string: "https://console.cloud.google.com/auth/clients")!)
    static let all: [ConnectorOffer] = [
        .init("notion", "Notion", "https://mcp.notion.com/mcp", "https://www.notion.com", .signIn),
        .init("linear", "Linear", "https://mcp.linear.app/mcp", "https://linear.app", .signIn),
        .init("atlassian", "Jira & Confluence", "https://mcp.atlassian.com/v1/mcp", "https://www.atlassian.com", .signIn),
        .init("figma", "Figma", "https://mcp.figma.com/mcp", "https://www.figma.com", .signIn),
        .init("gitlab", "GitLab", "https://gitlab.com/api/v4/mcp", "https://gitlab.com", .signIn),
        .init("granola", "Granola", "https://mcp.granola.ai/mcp", "https://www.granola.ai", .signIn),
        .init("netlify", "Netlify", "https://mcp.netlify.com/mcp", "https://www.netlify.com", .signIn),
        .init("github", "GitHub", "https://api.githubcopilot.com/mcp/", "https://github.com",
              .token(String(localized: "Personal access token"), URL(string: "https://github.com/settings/personal-access-tokens")!)),
        .init("gmail", "Gmail", "https://gmailmcp.googleapis.com/mcp/v1", "https://mail.google.com", google),
        .init("calendar", "Google Calendar", "https://calendarmcp.googleapis.com/mcp/v1", "https://calendar.google.com", google),
        .init("drive", "Google Drive", "https://drivemcp.googleapis.com/mcp/v1", "https://drive.google.com", google),
        .init("slack", "Slack", "https://mcp.slack.com/mcp", "https://slack.com", .ownApp(URL(string: "https://api.slack.com/apps")!)),
        .init("asana", "Asana", "https://mcp.asana.com/v2/mcp", "https://asana.com", .ownApp(URL(string: "https://app.asana.com/0/my-apps")!)),
        .init("zoom", "Zoom", "https://mcp-us.zoom.us/mcp/zoom/streamable", "https://zoom.us", .ownApp(URL(string: "https://marketplace.zoom.us/")!)),
        // Mail, calendar, files and chats through one address (Microsoft calls it Work IQ). Work and school accounts only.
        .init("microsoft365", "Microsoft 365", "https://workiq.svc.cloud.microsoft/mcp", "https://m365.cloud.microsoft",
              .ownApp(URL(string: "https://entra.microsoft.com/")!)),
        .init("teams", "Microsoft Teams", "https://agent365.svc.cloud.microsoft/agents/servers/mcp_TeamsServer", "https://teams.microsoft.com",
              .ownApp(URL(string: "https://entra.microsoft.com/")!)),
    ]
}

@MainActor @Observable
final class Connectors {
    static let shared = Connectors()
    private(set) var list: [Connector] = [] { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "chatConnectors") } }
    /// The one whose sign-in page is open.
    private(set) var signingIn: String?
    @ObservationIgnored private var clients: [UUID: ConnectorClient] = [:]
    @ObservationIgnored private var keys: [UUID: ConnectorCredentials] = [:]
    @ObservationIgnored private var door: SignInDoor?

    /// No cookies and nothing kept: only the key each app gave.
    private static let web: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieAcceptPolicy = .never
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 90
        return URLSession(configuration: c)
    }()

    private init() {
        if let d = UserDefaults.standard.data(forKey: "chatConnectors") { list = (try? JSONDecoder().decode([Connector].self, from: d)) ?? [] }
    }

    func has(_ offer: ConnectorOffer) -> Connector? { list.first { $0.address == offer.address } }

    private func change(_ id: UUID, _ f: (inout Connector) -> Void) { if let i = list.firstIndex(where: { $0.id == id }) { f(&list[i]) } }
    func setOn(_ id: UUID, _ on: Bool) { change(id) { $0.isOn = on } }
    func allow(_ tool: String, in id: UUID) { change(id) { $0.allowed.insert(tool) } }
    func forgetAllowed(_ id: UUID) { change(id) { $0.allowed = [] } }
    func isAllowed(_ tool: String, in id: UUID) -> Bool { list.first { $0.id == id }?.allowed.contains(tool) == true }

    func remove(_ id: UUID) {
        guard ChatKeychain.remove(account: Self.account(id)) else { return }
        list.removeAll { $0.id == id }
        clients[id] = nil; keys[id] = nil
    }

    // MARK: Adding

    /// Adds an app, or signs in to it again. Its own sign-in page opens in a tab when it needs one.
    func connect(name: String, address: URL, token: String? = nil, own: ConnectorSignIn.Client? = nil, in browser: Browser) async throws {
        guard address.scheme == "https" || (address.scheme == "http" && LocalServer.isThisMac(address)) else {
            throw ConnectorError(String(localized: "The address has to start with https."))
        }
        guard signingIn == nil else { throw ConnectorError(String(localized: "Finish signing in to \(signingIn ?? String(localized: "the other app")) first.")) }
        signingIn = name
        defer { signingIn = nil }
        var key = token.map { ConnectorCredentials(token: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        var client = ConnectorClient(server: address, session: Self.web, token: key?.accessToken)
        let tools: [ConnectorTool]
        do { tools = try await client.tools() } catch let e as ConnectorError where e.kind == .signIn {
            if token != nil { throw ConnectorError(String(localized: "\(name) didn’t accept that key."), kind: .signIn) }
            key = try await signIn(address, challenge: e.challenge, own: own, in: browser)
            client = ConnectorClient(server: address, session: Self.web, token: key?.accessToken)
            tools = try await client.tools()
        }
        var c = list.first { $0.address == address } ?? Connector(name: name, address: address)
        c.tools = tools
        c.needsSignIn = false
        if let key { try Self.save(key, c) }
        if let i = list.firstIndex(where: { $0.id == c.id }) { list[i] = c } else { list.append(c) }
        clients[c.id] = client
        keys[c.id] = key
    }

    func cancelSignIn() { door?.close() }

    private func signIn(_ address: URL, challenge: String?, own: ConnectorSignIn.Client?, in browser: Browser) async throws -> ConnectorCredentials {
        let flow = ConnectorSignIn(session: Self.web)
        let door = SignInDoor()
        self.door = door
        defer { door.close(); self.door = nil }
        try await door.open()
        let pending = try await flow.start(server: address, challenge: challenge, redirect: SignInDoor.address, client: own,
                                           isKnown: ConnectorOffer.all.contains { $0.address == address })
        door.state = URLComponents(url: pending.page, resolvingAgainstBaseURL: false)?.queryItems?.last { $0.name == "state" }?.value
        let tab = browser.newTab(url: pending.page, source: .link)
        let back = try await door.wait()
        let key = try await flow.finish(pending, returned: back)
        browser.close(tab)
        browser.nsWindow?.makeKeyAndOrderFront(nil)
        return key
    }

    // MARK: Using

    func call(_ tool: String, _ args: JSONValue, in id: UUID) async throws -> AgentTool.Result {
        guard let c = list.first(where: { $0.id == id }) else { throw ConnectorError(String(localized: "That app isn’t connected any more.")) }
        let client = try await client(for: c)
        do { return try await client.call(tool, args) } catch let e as ConnectorError where e.kind == .signIn {
            // The key ran out early: a new one, once.
            guard let old = keys[id], old.refreshToken != nil, let new = try? await ConnectorSignIn(session: Self.web).renew(old) else {
                change(id) { $0.needsSignIn = true }
                throw ConnectorError(String(localized: "\(c.name) needs you to sign in again, on Chat’s page in the Library."), kind: .signIn)
            }
            try keep(new, c)
            await client.use(token: new.accessToken)
            return try await client.call(tool, args)
        }
    }

    /// The key of an app from the list, for Browsa's own use of that same company's service.
    func token(for offerID: String) async -> String? {
        guard let offer = ConnectorOffer.all.first(where: { $0.id == offerID }), let c = has(offer), c.isOn else { return nil }
        _ = try? await client(for: c)
        return keys[c.id]?.accessToken
    }

    private func client(for c: Connector) async throws -> ConnectorClient {
        if keys[c.id] == nil {
            let account = Self.account(c.id)
            keys[c.id] = await Task.detached { ChatKeychain.read(account) }.value.flatMap { try? JSONDecoder().decode(ConnectorCredentials.self, from: Data($0.utf8)) }
        }
        if let key = keys[c.id], key.isStale(), key.refreshToken != nil {
            if let new = try? await ConnectorSignIn(session: Self.web).renew(key) {
                try keep(new, c)
                await clients[c.id]?.use(token: new.accessToken)
            }
        }
        if let client = clients[c.id] { return client }
        let client = ConnectorClient(server: c.address, session: Self.web, token: keys[c.id]?.accessToken)
        clients[c.id] = client
        return client
    }

    private func keep(_ key: ConnectorCredentials, _ c: Connector) throws { keys[c.id] = key; try Self.save(key, c) }
    private static func account(_ id: UUID) -> String { "connector." + id.uuidString }
    private static func save(_ key: ConnectorCredentials, _ c: Connector) throws {
        try ChatKeychain.save(String(decoding: JSONEncoder().encode(key), as: UTF8.self), account: account(c.id), label: c.name)
    }
}

/// Where a sign-in page sends the user back to: a door on this Mac only, open just while signing in.
@MainActor
private final class SignInDoor {
    static let port: UInt16 = 47_853
    static let address = "http://127.0.0.1:\(port)/callback"
    private var listener: NWListener?
    private var waiting: CheckedContinuation<URL, Error>?
    private var early: Result<URL, Error>?
    /// The secret this sign-in was started with. Any page can open the door's address; without this, that would have
    /// ended the sign-in.
    var state: String?

    func open() async throws {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        p.allowLocalEndpointReuse = true
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] c in MainActor.assumeIsolated { self?.accept(c) } }
        listener = l
        l.start(queue: .main)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            self?.end(.failure(ConnectorError(String(localized: "Signing in took too long. Try again."), kind: .signIn)))
        }
    }

    func wait() async throws -> URL {
        if let early { return try early.get() }
        return try await withCheckedThrowingContinuation { waiting = $0 }
    }

    func close() {
        end(.failure(ConnectorError(String(localized: "You stopped signing in."), kind: .signIn)))
        listener?.cancel()
        listener = nil
    }

    private func end(_ r: Result<URL, Error>) {
        guard early == nil else { return }
        early = r
        waiting?.resume(with: r)
        waiting = nil
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        c.receive(minimumIncompleteLength: 1, maximumLength: 32_000) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first?.split(separator: " ") ?? []
                let back = line.count > 1 && line[0] == "GET" && line[1].hasPrefix("/callback?") ? URL(string: "http://127.0.0.1:\(Self.port)" + line[1]) : nil
                let given = back.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value }
                let ok = given != nil && given == self?.state
                let page = "<!doctype html><meta charset=utf-8><title>Browsa</title><body style='font:16px -apple-system;display:grid;place-items:center;height:90vh'>\(ok ? String(localized: "You’re signed in. You can close this tab.") : String(localized: "Not found"))"
                let head = "HTTP/1.1 \(ok ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                c.send(content: Data((head + page).utf8), completion: .contentProcessed { _ in c.cancel() })
                if ok, let back { self?.end(.success(back)) }
            }
        }
    }
}
