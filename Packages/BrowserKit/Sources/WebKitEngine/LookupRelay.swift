#if os(macOS)
import BrowserCore
import BrowserEngine
import Foundation
import Network
import os

/// Has the sites pages load looked up over an encrypted connection.
///
/// WebKit looks names up in a process of its own, where Browsa can't change how. So with this on, WebKit sends its
/// connections to this relay, inside Browsa, by name; the relay looks the name up with the chosen service and passes
/// the bytes along. They're the page's own encrypted ones: the relay can't read an https page.
///
/// - If the service can't be reached the page fails. It never falls back to an ordinary lookup.
/// - It listens only on this Mac, and only for WebKit: a connection needs the password made at launch.
/// - Names on your own network (`LocalNetwork`) are looked up as usual; no outside service knows them.
/// - Pages load over HTTP/2 at best: HTTP/3 doesn't go through this kind of proxy.
final class LookupRelay: Sendable {
    let service: LookupService
    let password = UUID().uuidString
    static let user = "browsa"
    /// Nil if it couldn't start.
    let port: NWEndpoint.Port?

    private let failures = OSAllocatedUnfairLock(initialState: [String: Int]())
    private let listener: NWListener?
    private let encrypted: NWParameters.PrivacyContext
    private static let ordinary = NWParameters.PrivacyContext(description: "Browsa local lookups")
    private static let mostHeaders = 16 << 10

    init(service: LookupService) {
        self.service = service
        encrypted = NWParameters.PrivacyContext(description: "Browsa lookups")
        encrypted.requireEncryptedNameResolution(true, fallbackResolver: Self.resolver(service))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        Self.sendAtOnce(parameters)
        listener = try? NWListener(using: parameters)
        guard let listener else { port = nil; return }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } else if case .failed = $0 { ready.signal() } }
        // Replaced below; a listener doesn't start without one.
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: DispatchQueue(label: "browsa.lookups"))
        // A few milliseconds. The first page needs the port.
        _ = ready.wait(timeout: .now() + 2)
        port = listener.port
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: DispatchQueue(label: "browsa.lookups.page", qos: .userInitiated))
            accept(connection, Data())
        }
    }

    func stop() { listener?.cancel() }

    /// Why the relay couldn't reach a site, as an NSURLError code, once. WebKit only knows that its proxy said no,
    /// and calls that being offline.
    func takeFailure(for host: String) -> Int? { failures.withLock { $0.removeValue(forKey: host.lowercased()) } }

    private func fail(_ host: String, _ error: NWError?) {
        let code = switch error {
        case .dns: NSURLErrorCannotFindHost
        case .posix(.ENETDOWN), .posix(.ENETUNREACH): NSURLErrorNotConnectedToInternet
        case nil, .posix(.ETIMEDOUT): NSURLErrorTimedOut
        default: NSURLErrorCannotConnectToHost
        }
        failures.withLock {
            // Ads and trackers that failed are never asked about.
            if $0.count > 200 { $0 = [:] }
            $0[host.lowercased()] = code
        }
    }

    static func resolver(_ service: LookupService) -> NWParameters.PrivacyContext.ResolverConfiguration {
        .https(service.address, serverAddresses: service.servers.map { .hostPort(host: .init($0), port: 443) })
    }

    private static func sendAtOnce(_ parameters: NWParameters) {
        (parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)?.noDelay = true
    }

    /// What a CONNECT request asks for: "example.com:443" or "[::1]:443".
    static func target(_ line: String) -> (host: String, port: UInt16)? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "CONNECT", let colon = parts[1].lastIndex(of: ":"),
              let port = UInt16(parts[1][parts[1].index(after: colon)...]), port > 0 else { return nil }
        let host = parts[1][..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host.isEmpty ? nil : (host, port)
    }

    func isAllowed(_ headers: [String]) -> Bool {
        let expected = "Basic " + Data("\(Self.user):\(password)".utf8).base64EncodedString()
        return headers.contains {
            $0.lowercased().hasPrefix("proxy-authorization:") && $0.dropFirst(20).trimmingCharacters(in: .whitespaces) == expected
        }
    }

    private func accept(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.mostHeaders) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let buffer = sofar + (data ?? Data())
            guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
                if isComplete || error != nil || buffer.count > Self.mostHeaders { connection.cancel() } else { accept(connection, buffer) }
                return
            }
            let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            // WebKit asks without the password first, then again with it on the same connection.
            guard isAllowed(lines) else {
                answer("407 Proxy Authentication Required\r\nProxy-Authenticate: Basic realm=\"Browsa\"", on: connection) { [weak self] in
                    self?.accept(connection, Data())
                }
                return
            }
            guard let target = Self.target(lines[0]) else {
                answer("400 Bad Request", on: connection) { connection.cancel() }
                return
            }
            open(target, for: connection, early: Data(buffer[end.upperBound...]))
        }
    }

    private func answer(_ status: String, on connection: NWConnection, then: @escaping @Sendable () -> Void) {
        connection.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in then() })
    }

    private func open(_ target: (host: String, port: UInt16), for page: NWConnection, early: Data) {
        let parameters = NWParameters.tcp
        Self.sendAtOnce(parameters)
        parameters.setPrivacyContext(LocalNetwork.contains(host: target.host) ? Self.ordinary : encrypted)
        let site = NWConnection(host: .init(target.host), port: .init(rawValue: target.port)!, using: parameters)
        site.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                site.stateUpdateHandler = nil
                page.send(content: Data("HTTP/1.1 200 OK\r\n\r\n".utf8), completion: .contentProcessed { _ in
                    let tunnel = Tunnel(page: page, site: site)
                    if early.isEmpty { tunnel.run() } else {
                        site.send(content: early, completion: .contentProcessed { _ in tunnel.run() })
                    }
                })
            // Waiting is for a better network. The page would rather hear that it failed.
            case .waiting(let error), .failed(let error):
                site.stateUpdateHandler = nil
                site.cancel()
                self?.fail(target.host, error)
                self?.answer("502 Bad Gateway", on: page) { page.cancel() }
            default: break
            }
        }
        let queue = page.queue ?? .global()
        site.start(queue: queue)
        // Nobody answered: the site, or the service that looks it up.
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard site.stateUpdateHandler != nil else { return }
            site.stateUpdateHandler = nil
            site.cancel()
            self?.fail(target.host, nil)
            self?.answer("504 Gateway Timeout", on: page) { page.cancel() }
        }
    }

    /// Passes bytes both ways until both sides have finished. Each piece is sent before the next is read, so a slow
    /// side holds the fast one back instead of filling memory.
    private final class Tunnel: @unchecked Sendable {
        let page: NWConnection, site: NWConnection
        // Both connections run on one serial queue.
        private var finished = 0

        init(page: NWConnection, site: NWConnection) { self.page = page; self.site = site }

        func run() { pass(page, site); pass(site, page) }

        private func pass(_ from: NWConnection, _ to: NWConnection) {
            from.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [self] data, _, isComplete, error in
                if error != nil { return close() }
                if isComplete {
                    to.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in
                        finished += 1
                        if finished == 2 { close() }
                    })
                    return
                }
                to.send(content: data, completion: .contentProcessed { [self] in if $0 == nil { pass(from, to) } else { close() } })
            }
        }

        private func close() { page.cancel(); site.cancel() }
    }
}
#endif
