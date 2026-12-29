import Foundation
import Testing
import BrowserEngine
@testable import WebKitEngine

@Suite struct CertificateChainTests {
    @Test func mainSiteMatchingIgnoresCaseAndDefaultPort() {
        let url = URL(string: "https://example.com/account")!
        #expect(WebKitPage.isMainSite(host: "EXAMPLE.COM", port: 443, url: url))
        #expect(WebKitPage.isMainSite(host: "example.com", port: 0, url: url))
    }

    @Test func mainSiteMatchingRejectsSubresourcesAndOtherPorts() {
        let url = URL(string: "https://example.com:8443/")!
        #expect(WebKitPage.isMainSite(host: "example.com", port: 8443, url: url))
        #expect(!WebKitPage.isMainSite(host: "example.com", port: 443, url: url))
        #expect(!WebKitPage.isMainSite(host: "ads.example.com", port: 8443, url: url))
        #expect(!WebKitPage.isMainSite(host: "example.com", port: 8443, url: URL(string: "http://example.com:8443/")))
        #expect(!WebKitPage.isMainSite(host: "example.com", port: 443, url: nil))
    }

    @Test func chainKeepsDEROrderAndNormalisesItsSite() {
        let leaf = Data([0x01, 0x02])
        let issuer = Data([0x03, 0x04])
        let chain = CertificateChain(host: "EXAMPLE.COM", port: 443,
                                     certificates: [leaf, issuer], fingerprint: "abc123")
        #expect(chain.host == "example.com")
        #expect(chain.site == "example.com:443")
        #expect(chain.certificates == [leaf, issuer])
        #expect(chain.fingerprint == "abc123")
    }

    @Test func cancelledAndInterruptedNavigationsAreNotFailures() {
        #expect(WebKitPage.isIgnorable(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        #expect(WebKitPage.isIgnorable(NSError(domain: "WebKitErrorDomain", code: 102)))
        #expect(WebKitPage.isIgnorable(NSError(domain: "WebKitErrorDomain", code: 204)))
        #expect(!WebKitPage.isIgnorable(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)))
        #expect(!WebKitPage.isIgnorable(NSError(domain: "WebKitErrorDomain", code: 103)))
    }
}
