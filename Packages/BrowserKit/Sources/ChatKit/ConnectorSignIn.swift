import CryptoKit
import Foundation
import Extensibility

/// What went wrong with a connected app, in words for the person using it.
public struct ConnectorError: LocalizedError, Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case signIn, needsRegistration, other }
    public let message: String
    public let kind: Kind
    /// What a refused call said is needed (`WWW-Authenticate`), for signing in.
    public var challenge: String?
    public init(_ message: String, kind: Kind = .other, challenge: String? = nil) {
        self.message = message; self.kind = kind; self.challenge = challenge
    }
    public var errorDescription: String? { message }
}

/// Everything needed to call a connected app again. Kept in the keychain, whole.
public struct ConnectorCredentials: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expires: Date?
    public var clientID: String?
    public var clientSecret: String?
    public var tokenEndpoint: URL?
    public var resource: String?

    /// A token the person made themselves, such as a GitHub one.
    public init(token: String) { accessToken = token }
    init(accessToken: String, refreshToken: String?, expires: Date?, clientID: String?, clientSecret: String?, tokenEndpoint: URL?, resource: String?) {
        self.accessToken = accessToken; self.refreshToken = refreshToken; self.expires = expires
        self.clientID = clientID; self.clientSecret = clientSecret; self.tokenEndpoint = tokenEndpoint; self.resource = resource
    }
    public func isStale(at now: Date = .now) -> Bool { expires.map { $0.timeIntervalSince(now) < 60 } ?? false }
}

/// Signing in to a connected app the way MCP describes it (OAuth 2.1): find who handles sign-ins for the
/// server, make Browsa known there, send the person to its page, and swap the code that comes back for a token.
public struct ConnectorSignIn: Sendable {
    /// Browsa's own details at a company, for those that don't let an app introduce itself.
    public struct Client: Sendable, Codable, Equatable {
        public var id: String
        public var secret: String?
        public init(id: String, secret: String? = nil) { self.id = id; self.secret = secret }
    }

    struct Handler: Sendable, Equatable {
        var issuer: String
        var authorize: URL, token: URL
        var register: URL?
        var scopes: [String]?
        /// Which app the token is for. Nil where the scopes already say so.
        var resource: String?
        var authMethods: [String]
    }

    /// A sign-in that's under way: the page to show, and what's needed to finish.
    public struct Pending: Sendable {
        public let page: URL
        let state: String, verifier: String, redirect: String
        let handler: Handler, client: Client
    }

    let session: URLSession
    public init(session: URLSession) { self.session = session }

    // MARK: Start

    /// `isKnown`: an address from Browsa's own list, not one the user typed.
    public func start(server: URL, challenge: String?, redirect: String, client given: Client?, isKnown: Bool = false) async throws -> Pending {
        let handler = try await find(server: server, challenge: challenge, isKnown: isKnown)
        let client: Client
        if let given { client = given }
        else if let register = handler.register { client = try await introduce(at: register, redirect: redirect) }
        else { throw ConnectorError(String(localized: "This app only accepts browsers it has registered."), kind: .needsRegistration) }
        let verifier = Self.random(), state = Self.random()
        guard var c = URLComponents(url: handler.authorize, resolvingAgainstBaseURL: false) else { throw Self.odd }
        var q = c.queryItems ?? []
        q += [.init(name: "response_type", value: "code"), .init(name: "client_id", value: client.id),
              .init(name: "redirect_uri", value: redirect), .init(name: "state", value: state),
              .init(name: "code_challenge", value: Self.challenge(verifier)), .init(name: "code_challenge_method", value: "S256")]
        if let r = handler.resource { q.append(.init(name: "resource", value: r)) }
        if let s = handler.scopes, !s.isEmpty { q.append(.init(name: "scope", value: s.joined(separator: " "))) }
        // Google only gives a token that can be renewed when asked like this.
        if handler.authorize.host() == "accounts.google.com" {
            q += [.init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent")]
        }
        c.queryItems = q
        // URLComponents leaves "+" alone, which servers read as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let page = c.url else { throw Self.odd }
        return Pending(page: page, state: state, verifier: verifier, redirect: redirect, handler: handler, client: client)
    }

    // MARK: Finish

    /// `returned` is the address the company sent the person back to.
    public func finish(_ p: Pending, returned: URL) async throws -> ConnectorCredentials {
        let q = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { q.first { $0.name == name }?.value }
        guard value("state") == p.state else { throw ConnectorError(String(localized: "That sign-in didn’t come from here, so Browsa ignored it."), kind: .signIn) }
        if let iss = value("iss"), iss != p.handler.issuer { throw ConnectorError(String(localized: "That sign-in came back from somewhere else, so Browsa ignored it."), kind: .signIn) }
        guard let code = value("code") else {
            throw ConnectorError(value("error") == "access_denied" ? String(localized: "You didn’t allow access.") : String(localized: "The sign-in didn’t finish."), kind: .signIn)
        }
        return try await token(["grant_type": "authorization_code", "code": code, "redirect_uri": p.redirect, "code_verifier": p.verifier],
                               client: p.client, endpoint: p.handler.token, resource: p.handler.resource,
                               methods: p.handler.authMethods, previous: nil)
    }

    public func renew(_ c: ConnectorCredentials) async throws -> ConnectorCredentials {
        guard let refresh = c.refreshToken, let id = c.clientID, let endpoint = c.tokenEndpoint else {
            throw ConnectorError(String(localized: "Sign in again to keep using this app."), kind: .signIn)
        }
        return try await token(["grant_type": "refresh_token", "refresh_token": refresh], client: Client(id: id, secret: c.clientSecret),
                               endpoint: endpoint, resource: c.resource, methods: [], previous: c)
    }

    private func token(_ fields: [String: String], client: Client, endpoint: URL, resource: String?, methods: [String],
                       previous: ConnectorCredentials?) async throws -> ConnectorCredentials {
        var fields = fields
        fields["client_id"] = client.id
        fields["resource"] = resource
        var r = URLRequest(url: endpoint)
        r.httpMethod = "POST"
        if let secret = client.secret {
            if methods.contains("client_secret_basic"), !methods.contains("client_secret_post") {
                r.setValue("Basic " + Data("\(Self.form(client.id)):\(Self.form(secret))".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            } else { fields["client_secret"] = secret }
        }
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = Data(fields.sorted { $0.key < $1.key }.map { "\(Self.form($0.key))=\(Self.form($0.value))" }.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: r, delegate: StaysPut())
        let o = try? JSONValue(data: data)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let access = o?["access_token"]?.string, !access.isEmpty else {
            throw ConnectorError(String(localized: "The app didn’t accept the sign-in. Try again."), kind: .signIn)
        }
        return ConnectorCredentials(accessToken: access, refreshToken: o?["refresh_token"]?.string ?? previous?.refreshToken,
                                    expires: o?["expires_in"]?.double.map { Date.now.addingTimeInterval($0) },
                                    clientID: client.id, clientSecret: client.secret, tokenEndpoint: endpoint, resource: resource)
    }

    // MARK: Finding who handles sign-ins

    func find(server: URL, challenge: String?, isKnown: Bool = false) async throws -> Handler {
        var places: [URL] = []
        if let s = challenge.flatMap({ Self.field("resource_metadata", in: $0) }), let u = URL(string: s) { places.append(u) }
        places += Self.wellKnown("oauth-protected-resource", for: server)
        if !server.path.isEmpty, server.path != "/", let root = URL(string: "/", relativeTo: server)?.absoluteURL {
            places += Self.wellKnown("oauth-protected-resource", for: root)
        }
        let about = await firstJSON(places)
        // The page has to be about this app. One that names another (your mail, say) would have you sign in there and
        // hand that key to this one. Zoom, in Browsa's list, really does name a neighbouring address of its own.
        if !isKnown, let named = about?["resource"]?.string, !StaysPut.isSameServer(server, URL(string: named)) {
            throw ConnectorError(String(localized: "This app asked for a sign-in to something else, so Browsa stopped."), kind: .signIn)
        }
        // Older servers have no such page and handle their own sign-ins.
        let issuer = about?["authorization_servers"]?.array?.first?.string ?? Self.origin(server)
        guard let issuerURL = URL(string: issuer) else { throw Self.odd }
        var pages = Self.wellKnown("oauth-authorization-server", for: issuerURL) + Self.wellKnown("openid-configuration", for: issuerURL)
        if issuerURL.path.count > 1, let u = URL(string: issuer.trimmingCharacters(in: ["/"]) + "/.well-known/openid-configuration") { pages.append(u) }
        guard let o = await firstJSON(pages), let authorize = Self.secure(o["authorization_endpoint"]), let token = Self.secure(o["token_endpoint"]) else {
            throw ConnectorError(String(localized: "Browsa couldn’t find out how to sign in to this app."), kind: .signIn)
        }
        // Microsoft's sign-in (Microsoft 365, Teams) differs from what MCP describes. It checks the proof below but doesn't
        // say so on its page, refuses "resource" beside scopes that already name the app, and only gives a token that can
        // be renewed when asked for "offline_access".
        let isMicrosoft = authorize.host() == "login.microsoftonline.com" && token.host() == "login.microsoftonline.com"
        // Without this proof, a stolen code could be used by someone else. MCP says to stop here.
        guard isMicrosoft || o["code_challenge_methods_supported"]?.array?.contains("S256") == true else {
            throw ConnectorError(String(localized: "This app’s sign-in isn’t safe enough to use from a browser app."), kind: .signIn)
        }
        let asked = challenge.flatMap { Self.field("scope", in: $0) }?.split(separator: " ").map(String.init)
        var scopes = asked ?? about?["scopes_supported"]?.array?.compactMap(\.string)
        if isMicrosoft, let s = scopes, !s.contains("offline_access") { scopes = s + ["offline_access"] }
        return Handler(issuer: o["issuer"]?.string ?? issuer, authorize: authorize, token: token, register: Self.secure(o["registration_endpoint"]),
                       scopes: scopes,
                       resource: isMicrosoft ? nil : about?["resource"]?.string ?? server.absoluteString,
                       authMethods: o["token_endpoint_auth_methods_supported"]?.array?.compactMap(\.string) ?? [])
    }

    private func introduce(at url: URL, redirect: String) async throws -> Client {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONValue.object([
            "client_name": "Browsa", "client_uri": "https://browsa.app", "redirect_uris": [.string(redirect)],
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"], "token_endpoint_auth_method": "none",
        ]).data()
        let (data, response) = try await session.data(for: r)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              let o = try? JSONValue(data: data), let id = o["client_id"]?.string else {
            throw ConnectorError(String(localized: "This app only accepts browsers it has registered."), kind: .needsRegistration)
        }
        return Client(id: id, secret: o["client_secret"]?.string)
    }

    private func firstJSON(_ urls: [URL]) async -> JSONValue? {
        for u in urls {
            guard let (data, response) = try? await session.data(from: u), (response as? HTTPURLResponse)?.statusCode == 200,
                  let o = try? JSONValue(data: data), o.object != nil else { continue }
            return o
        }
        return nil
    }

    // MARK: Small parts

    static let odd = ConnectorError(String(localized: "The app sent something Browsa doesn’t understand."))

    /// `/.well-known/name` goes between the host and the path.
    static func wellKnown(_ name: String, for url: URL) -> [URL] {
        let path = url.path == "/" ? "" : url.path
        return URL(string: origin(url) + "/.well-known/" + name + path).map { [$0] } ?? []
    }

    static func origin(_ url: URL) -> String { "\(url.scheme ?? "https")://\(url.host() ?? "")" + (url.port.map { ":\($0)" } ?? "") }

    /// Sign-in pages have to be https, except on this computer.
    private static func secure(_ v: JSONValue?) -> URL? {
        guard let u = v?.string.flatMap(URL.init(string:)) else { return nil }
        return u.scheme == "https" || (u.scheme == "http" && LocalServer.isThisMac(u)) ? u : nil
    }

    static func field(_ name: String, in header: String) -> String? {
        guard let r = header.range(of: "(^|[ ,])" + name + #"\s*=\s*("[^"]*"|[^\s,]+)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return header[r].split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }
    }

    static func form(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? s
    }

    static func random() -> String {
        var g = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
