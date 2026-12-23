import BrowserEngine
import Foundation
import Security
import Testing
@testable import BrowserCore

/// "Visit Anyway" on the Mac and iOS: which certificates are trusted, and what a failure carries.
@Suite struct CertificateTrustTests {
    let router = ServerCertificate(host: "192.168.1.1", port: 8443, fingerprint: "ab12")
    let shop = ServerCertificate(host: "shop.example.com", port: 443, fingerprint: "cd34")

    @Test func nothingIsTrustedUntilTheUserSaysSo() {
        #expect(!BrowserSettings().trusts(router))
        #expect(!BrowserSettings().trusts(shop))
    }

    @Test func anExceptionIsForThatCertificateAndPortOnly() {
        var s = BrowserSettings()
        s.certificateExceptions[shop.site] = shop.fingerprint
        #expect(s.trusts(shop))
        #expect(!s.trusts(ServerCertificate(host: "shop.example.com", port: 443, fingerprint: "other")))
        #expect(!s.trusts(ServerCertificate(host: "shop.example.com", port: 8443, fingerprint: "cd34")))
        #expect(!s.trusts(ServerCertificate(host: "example.com", port: 443, fingerprint: "cd34")))
    }

    @Test func theLocalSettingCoversTheHomeNetworkOnly() {
        var s = BrowserSettings()
        s.allowLocalCertificateErrors = true
        #expect(s.trusts(router))
        #expect(!s.trusts(shop))
    }

    @Test func privateAnswersCountOnlyWhenPassedIn() {
        let answers = [shop.site: shop.fingerprint]
        #expect(BrowserSettings().trusts(shop, privateExceptions: answers))
        #expect(!BrowserSettings().trusts(shop))
    }

    @Test func fingerprintIsTheSitesOwnCertificate() throws {
        let der = try #require(Data(base64Encoded: "MIIBgTCCASegAwIBAgIUe8j2ilzhrcUT9v+ZmIfZH6bpQBswCgYIKoZIzj0EAwIwFTETMBEGA1UEAwwKaG9tZS5sb2NhbDAgFw0yNjEyMjMwMzQ5MTRaGA8yMTI2MTEyOTAzNDkxNFowFTETMBEGA1UEAwwKaG9tZS5sb2NhbDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABO0vYROuaxu2thUN7+/5kG+aU3zfWoMwJIvb+SHuRU1O3swCm1eyGhcH6Ygi/cSA2vGBoB+lSWqkCDvqjYAwwIOjUzBRMB0GA1UdDgQWBBRM/VI0cMGhPrQXrxFMiK5RBTp1FjAfBgNVHSMEGDAWgBRM/VI0cMGhPrQXrxFMiK5RBTp1FjAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIHije5YV9IekEt5CesX6ZdwWT6EYyTQDpzSPQyqLMZvcAiEA6mlDsqD1tZrXSNVVcgoBmNq4o/97gefzO4JrWyzAi3M="))
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData))
        var trust: SecTrust?
        SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust)
        #expect(ServerCertificate.fingerprint(of: try #require(trust))
            == "57a3f9150728358cd4d7f54c004cb2d616177af81cc9d352c850b26974ebe9c9")
    }

    @Test func aCertificateFailureCarriesTheRefusedCertificate() {
        let url = URL(string: "https://192.168.1.1:8443/admin")!
        let seen = [router.site: router.fingerprint]
        func failure(_ code: Int) -> LoadError {
            let error = NSError(domain: NSURLErrorDomain, code: code, userInfo: [NSURLErrorFailingURLErrorKey: url])
            return LoadError(url: url, error: ServerCertificate.adding(seen, to: error, url: nil))
        }
        #expect(failure(NSURLErrorServerCertificateUntrusted).canVisitAnyway)
        #expect(failure(NSURLErrorServerCertificateUntrusted).certificateFingerprint == "ab12")
        #expect(!failure(NSURLErrorTimedOut).canVisitAnyway)
        // A certificate that was never seen can't be offered.
        let other = NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted,
                            userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://other.example.com")!])
        #expect(!LoadError(url: nil, error: ServerCertificate.adding(seen, to: other, url: nil)).canVisitAnyway)
    }
}
