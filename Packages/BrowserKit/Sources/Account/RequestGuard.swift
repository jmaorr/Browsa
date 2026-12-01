import Foundation

/// Keeps session tokens on Browsa's own sync host.
///
/// `authorize` adds `Authorization: Bearer …` only to a request for the configured sync server (same host,
/// port and security), and `redirected` takes the header off a redirect that leaves it. Use both for every
/// request that carries a token: `GuardedHTTP` does, and the sync socket should check `allows` before it
/// connects.
public struct RequestGuard: Sendable, Equatable {
    /// A token was about to go somewhere other than the sync host. Nothing was sent.
    public struct Refused: Error, Equatable {}

    public let syncServerURL: URL

    public init(syncServerURL: URL) {
        self.syncServerURL = syncServerURL
    }

    /// True when `url` is on the sync host: the same host (ignoring case), the same port, and the same
    /// security (`https` or `wss` for an `https` server; `http` or `ws` for a local `http` one).
    public func allows(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased(),
              let allowedHost = syncServerURL.host?.lowercased(), let allowedScheme = syncServerURL.scheme?.lowercased()
        else { return false }
        let secure = allowedScheme == "https"
        let schemes: Set<String> = secure ? ["https", "wss"] : ["http", "ws"]
        guard host == allowedHost, schemes.contains(scheme) else { return false }
        return Self.port(of: url, secure: secure) == Self.port(of: syncServerURL, secure: secure)
    }

    /// The request with the token added, or `Refused` when it isn't for the sync host.
    public func authorize(_ request: URLRequest, token: String) throws -> URLRequest {
        guard allows(request.url) else { throw Refused() }
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The request a redirect is about to make, without `Authorization` unless it stays on the sync host.
    public func redirected(_ request: URLRequest) -> URLRequest {
        guard !allows(request.url) else { return request }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }

    private static func port(of url: URL, secure: Bool) -> Int {
        url.port ?? (secure ? 443 : 80)
    }
}

/// Sends one HTTP request. `GuardedHTTP` is the real one; tests use a fake.
public protocol AccountHTTP: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `AccountHTTP` on an ephemeral URLSession (no cookies, no cache) whose redirects go through a
/// `RequestGuard`, so a redirect to another host never carries the token.
public final class GuardedHTTP: AccountHTTP {
    private let session: URLSession

    public init(guard requestGuard: RequestGuard) {
        session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(requestGuard), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        let requestGuard: RequestGuard
        init(_ requestGuard: RequestGuard) { self.requestGuard = requestGuard }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            requestGuard.redirected(request)
        }
    }
}
