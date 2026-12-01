import Foundation

/// An open sync socket. Text frames only (sync/PROTOCOL.md, section 3).
public protocol SyncSocket: Sendable {
    func send(_ text: String) async throws
    /// The next text frame. Throws `SyncSocketClosed` when the socket closes.
    func receive() async throws -> String
    func close(code: Int)
}

/// The socket closed, with the server's close code if there was one (4001, 4003, 4400, 1011...).
public struct SyncSocketClosed: Error, Equatable, Sendable {
    public var code: Int
    public var reason: String
    public init(code: Int, reason: String = "") {
        self.code = code
        self.reason = reason
    }
}

/// The handshake failed with an HTTP status (401, 403, 410, 503...) or the network.
public enum SyncConnectError: Error, Equatable, Sendable {
    case http(status: Int)
    case network(String)
}

/// Opens sockets. Tests use an in-memory one; the apps use `URLSessionSyncTransport`.
public protocol SyncTransport: Sendable {
    /// Opens the socket at `url` with these request headers (the token goes only in `Authorization`).
    func connect(url: URL, headers: [String: String]) async throws -> any SyncSocket
}

/// The real transport, over `URLSessionWebSocketTask`. Redirects are refused, so the token in the
/// `Authorization` header can never be carried to another host.
public final class URLSessionSyncTransport: SyncTransport {
    private let session: URLSession
    private let probeSession: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        session = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
        probeSession = URLSession(configuration: configuration, delegate: RedirectRefuser(), delegateQueue: nil)
    }

    public func connect(url: URL, headers: [String: String]) async throws -> any SyncSocket {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 8 * 1024 * 1024
        task.resume()
        return URLSessionSyncSocket(task: task, request: request, probeSession: probeSession)
    }
}

/// Refuses every redirect (the request then fails rather than following it).
final class RedirectRefuser: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

final class URLSessionSyncSocket: SyncSocket, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    let request: URLRequest
    let probeSession: URLSession
    private let lock = NSLock()
    private var opened = false

    init(task: URLSessionWebSocketTask, request: URLRequest, probeSession: URLSession) {
        self.task = task
        self.request = request
        self.probeSession = probeSession
    }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw await translate(error) }
    }

    func receive() async throws -> String {
        do {
            let message = try await task.receive()
            lock.withLock { opened = true }
            switch message {
            case .string(let s): return s
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            throw await translate(error)
        }
    }

    func close(code: Int) {
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: nil)
    }

    /// A failed handshake shows up as an error with the HTTP response on the task; a close as a close code. When
    /// a handshake failed and the system didn't keep the status (so 403 and 410 can't be told from a network
    /// fault), the same request is made once more as plain HTTP to read it.
    private func translate(_ error: any Error) async -> any Error {
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return SyncConnectError.http(status: http.statusCode)
        }
        if task.closeCode != .invalid {
            return SyncSocketClosed(code: task.closeCode.rawValue,
                                    reason: task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        if !lock.withLock({ opened }), let status = await probe() { return SyncConnectError.http(status: status) }
        return SyncConnectError.network((error as NSError).localizedDescription)
    }

    /// The handshake's HTTP status, read with an ordinary request carrying the same headers. Nil if that fails
    /// too, or if the server would have upgraded (then the fault was the network's).
    func probe() async -> Int? {
        var plain = request
        if var c = URLComponents(url: request.url!, resolvingAgainstBaseURL: false) {
            c.scheme = c.scheme == "wss" ? "https" : (c.scheme == "ws" ? "http" : c.scheme)
            plain.url = c.url
        }
        plain.setValue("websocket", forHTTPHeaderField: "Upgrade")
        guard let (_, response) = try? await probeSession.data(for: plain), let http = response as? HTTPURLResponse,
              [401, 403, 410, 503].contains(http.statusCode) else { return nil }
        return http.statusCode
    }
}
