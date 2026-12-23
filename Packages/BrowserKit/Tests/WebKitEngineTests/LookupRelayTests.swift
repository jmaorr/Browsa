#if os(macOS)
import BrowserEngine
import Foundation
import Network
import Testing
@testable import WebKitEngine

@Suite struct LookupRelayTests {
    @Test func readsWhatAPageAsksFor() {
        #expect(LookupRelay.target("CONNECT example.com:443 HTTP/1.1")?.host == "example.com")
        #expect(LookupRelay.target("CONNECT [2001:db8::1]:8443 HTTP/1.1").map { "\($0.host) \($0.port)" } == "2001:db8::1 8443")
        for bad in ["GET http://example.com/ HTTP/1.1", "CONNECT example.com HTTP/1.1", "CONNECT :443 HTTP/1.1", "CONNECT a:0 HTTP/1.1", "CONNECT a:99999 HTTP/1.1", ""] {
            #expect(LookupRelay.target(bad) == nil, "\(bad)")
        }
    }

    /// Any app on this Mac can connect to the relay's port.
    @Test func turnsAwayAnyoneWithoutThePassword() throws {
        let relay = LookupRelay(service: .quad9)
        defer { relay.stop() }
        #expect(relay.port != nil)
        #expect(!relay.isAllowed(["CONNECT a:443 HTTP/1.1"]))
        #expect(!relay.isAllowed(["Proxy-Authorization: Basic " + Data("browsa:guess".utf8).base64EncodedString()]))
        #expect(relay.isAllowed(["Proxy-Authorization: Basic " + Data("browsa:\(relay.password)".utf8).base64EncodedString()]))
    }

    /// A small site on this Mac, through the relay and back: names on your own network aren't sent to the service.
    @Test func passesALocalPageThrough() async throws {
        let site = try NWListener(using: .tcp, on: .any)
        site.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 4, maximumLength: 100) { d, _, _, _ in
                c.send(content: Data("got ".utf8) + (d ?? Data()), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        let port = await withCheckedContinuation { k in
            site.stateUpdateHandler = { [weak site] in if case .ready = $0 { site?.stateUpdateHandler = nil; k.resume(returning: site!.port!) } }
            site.start(queue: .global())
        }
        defer { site.cancel() }
        let relay = LookupRelay(service: .quad9)
        defer { relay.stop() }
        let c = NWConnection(host: "127.0.0.1", port: try #require(relay.port), using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        let key = Data("browsa:\(relay.password)".utf8).base64EncodedString()
        c.send(content: Data("CONNECT localhost:\(port) HTTP/1.1\r\nProxy-Authorization: Basic \(key)\r\n\r\nping".utf8), completion: .contentProcessed { _ in })
        var all = Data()
        while true {
            let (d, done): (Data?, Bool) = await withCheckedContinuation { k in
                c.receive(minimumIncompleteLength: 1, maximumLength: 1000) { d, _, done, e in k.resume(returning: (d, done || e != nil)) }
            }
            all += d ?? Data()
            if done { break }
        }
        #expect(String(decoding: all, as: UTF8.self) == "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\ngot ping" || String(decoding: all, as: UTF8.self) == "HTTP/1.1 200 OK\r\n\r\ngot ping")
    }
}
#endif
