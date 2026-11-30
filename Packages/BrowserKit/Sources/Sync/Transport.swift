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

/// The real transport, over `URLSessionWebSocketTask`.
public final class URLSessionSyncTransport: SyncTransport {
    private let session: URLSession

    public init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    public func connect(url: URL, headers: [String: String]) async throws -> any SyncSocket {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 8 * 1024 * 1024
        task.resume()
        return URLSessionSyncSocket(task: task)
    }
}

final class URLSessionSyncSocket: SyncSocket, @unchecked Sendable {
    let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) { self.task = task }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw translate(error) }
    }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let s): return s
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            throw translate(error)
        }
    }

    func close(code: Int) {
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: nil)
    }

    /// A failed handshake shows up as an error with the HTTP response on the task; a close as a close code.
    private func translate(_ error: any Error) -> any Error {
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return SyncConnectError.http(status: http.statusCode)
        }
        if task.closeCode != .invalid {
            return SyncSocketClosed(code: task.closeCode.rawValue,
                                    reason: task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        return SyncConnectError.network((error as NSError).localizedDescription)
    }
}
