import CryptoKit
import Foundation
import Network

/// What you give someone to let them in: which board, and the key to it. browsa://easel/join/<board>/<key>
public struct LiveInvite: Equatable, Sendable {
    public let board: UUID
    /// 128 random bits. Whoever has it can read and change the board while it's being shared, and no one else can.
    public let key: Data

    public init(board: UUID) {
        self.board = board
        key = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    }

    public init?(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "browsa", url.host() == "easel" else { return nil }
        let p = url.pathComponents
        guard p.count == 4, p[1] == "join", let board = UUID(uuidString: p[2]), p[3].count == 32 else { return nil }
        var key = Data(), rest = Substring(p[3])
        while !rest.isEmpty {
            guard let byte = UInt8(rest.prefix(2), radix: 16) else { return nil }
            key.append(byte); rest = rest.dropFirst(2)
        }
        self.board = board; self.key = key
    }

    public var text: String { "browsa://easel/join/\(board.uuidString)/" + key.map { String(format: "%02x", $0) }.joined() }

    private func derived(_ what: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(what.utf8), using: SymmetricKey(data: key))) }
    /// The name it's found by on the network. Says nothing about whose it is or what's on it.
    var name: String { derived("browsa easel name").prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// Encrypted, with the key as proof on both sides: without it the connection never opens.
    var parameters: NWParameters {
        let tls = NWProtocolTLS.Options(), o = tls.securityProtocolOptions
        let secret = derived("browsa easel tls").withUnsafeBytes { DispatchData(bytes: $0) }, id = Data("browsa-easel".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(o, secret as __DispatchData, id as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(o, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true; tcp.keepaliveIdle = 5; tcp.noDelay = true
        let p = NWParameters(tls: tls, tcp: tcp)
        // Two Macs side by side find each other without a shared Wi-Fi too.
        p.includePeerToPeer = true
        return p
    }
}

/// The connection between the Macs working on one board, straight from one to the other. The one who shares it is in
/// the middle and passes on what the others send. No server.
@MainActor
public final class LiveRoom {
    public enum State: Equatable, Sendable { case looking, open, failed }
    public static let service = "_browsa-easel._tcp"
    /// A picture is the largest thing that's sent.
    public nonisolated static let largest = 24 << 20
    private static let most = 12
    /// Kinds only the one who shares may send. From anyone else they go nowhere: one guest could otherwise end it for all.
    public var hostOnly: Set<UInt8> = []

    public let invite: LiveInvite
    public let isHost: Bool
    public private(set) var state = State.looking { didSet { if state != oldValue { onState?(state) } } }
    public var onState: ((State) -> Void)?
    /// Someone came in. Their number is only for `send`.
    public var onJoin: ((Int) -> Void)?
    public var onLeave: ((Int) -> Void)?
    /// What was sent, its kind, and who by.
    public var onMessage: ((UInt8, Data, Int) -> Void)?

    private var listener: NWListener?
    var port: NWEndpoint.Port? { listener?.port }
    private var browser: NWBrowser?
    private var links: [Int: NWConnection] = [:]
    private var opening: [Int: NWConnection] = [:]
    private var number = 0
    private var place: NWEndpoint?
    private var isClosed = false

    public init(_ invite: LiveInvite, isHost: Bool) { self.invite = invite; self.isHost = isHost }

    public func start() { if isHost { listen() } else { look() } }

    public func close() {
        isClosed = true
        listener?.cancel(); browser?.cancel()
        for c in links.values { c.cancel() }
        for c in opening.values { c.cancel() }
        listener = nil; browser = nil; links = [:]; opening = [:]
    }

    public func send(_ kind: UInt8, _ data: Data, to one: Int? = nil, except: Int? = nil) {
        guard data.count < Self.largest else { return }
        var frame = withUnsafeBytes(of: UInt32(data.count + 1).bigEndian) { Data($0) }
        frame.append(kind); frame.append(data)
        for (n, c) in links where (one == nil || n == one) && n != except { c.send(content: frame, completion: .contentProcessed { _ in }) }
    }

    private func listen() {
        do {
            let l = try NWListener(using: invite.parameters)
            l.service = .init(name: invite.name, type: Self.service)
            l.stateUpdateHandler = { [weak self] s in MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                switch s {
                case .ready: self.state = .open
                // Waiting is what it does when it may not use the local network.
                case .failed, .waiting: self.state = .failed
                default: break
                }
            } }
            l.newConnectionHandler = { [weak self] c in MainActor.assumeIsolated {
                guard let self, !self.isClosed, self.links.count + self.opening.count < Self.most else { c.cancel(); return }
                self.open(c)
            } }
            l.start(queue: .main)
            listener = l
        } catch { state = .failed }
    }

    private func look() {
        let p = NWParameters(); p.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: p)
        b.browseResultsChangedHandler = { [weak self] found, _ in MainActor.assumeIsolated {
            guard let self, !self.isClosed else { return }
            self.place = found.map(\.endpoint).first { if case .service(let name, _, _, _) = $0 { name == self.invite.name } else { false } }
            self.connect()
        } }
        b.stateUpdateHandler = { [weak self] s in MainActor.assumeIsolated {
            guard let self else { return }
            switch s {
            case .failed, .waiting: self.state = .failed
            case .ready: if self.state == .failed { self.state = .looking }
            default: break
            }
        } }
        b.start(queue: .main)
        browser = b
    }

    private func connect() {
        guard !isHost, !isClosed, links.isEmpty, opening.isEmpty, let place else { return }
        open(NWConnection(to: place, using: invite.parameters))
    }

    private func open(_ c: NWConnection) {
        number += 1
        let n = number
        opening[n] = c
        c.stateUpdateHandler = { [weak self] s in MainActor.assumeIsolated {
            guard let self, !self.isClosed else { return }
            switch s {
            case .ready:
                guard self.opening.removeValue(forKey: n) != nil else { return }
                self.links[n] = c
                if !self.isHost { self.state = .open }
                self.onJoin?(n)
                self.read(c, n)
            case .failed, .cancelled: self.drop(n)
            // Refused, or a wrong key: it would wait for ever.
            case .waiting: c.cancel()
            default: break
            }
        } }
        c.start(queue: .main)
        // Someone who knocks and says nothing doesn't keep a place.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.opening[n]?.cancel()
        }
    }

    private func drop(_ n: Int) {
        opening.removeValue(forKey: n)
        if let c = links.removeValue(forKey: n) { c.cancel(); onLeave?(n) }
        guard !isHost, !isClosed else { return }
        state = .looking
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.connect()
        }
    }

    private func read(_ c: NWConnection, _ n: Int) {
        c.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                guard error == nil, let head, head.count == 4 else { self.drop(n); return }
                let size = head.reduce(0) { $0 << 8 | Int($1) }
                guard size > 0, size <= Self.largest else { self.drop(n); return }
                c.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] body, _, _, error in
                    MainActor.assumeIsolated {
                        guard let self, !self.isClosed else { return }
                        guard error == nil, let body, body.count == size, let kind = body.first else { self.drop(n); return }
                        let data = Data(body.dropFirst())
                        if !self.isHost || !self.hostOnly.contains(kind) {
                            if self.isHost { self.send(kind, data, except: n) }
                            self.onMessage?(kind, data, n)
                        }
                        self.read(c, n)
                    }
                }
            }
        }
    }
}
