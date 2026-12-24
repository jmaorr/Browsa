import BrowserEngine
import Foundation
import Testing
@testable import BrowserCore

/// An address typed as "localhost:3000" is tried over https, and over http if the device has no https.
@Suite struct LocalAddressTests {
    private func failure(_ code: Int, _ address: String, certificate: String? = nil) -> NSError {
        var info: [String: Any] = [NSURLErrorFailingURLErrorKey: URL(string: address)!]
        info[ServerCertificate.errorUserInfoKey] = certificate
        return NSError(domain: NSURLErrorDomain, code: code, userInfo: info)
    }

    private func http(_ code: Int, _ address: String, guessed: String? = nil, certificate: String? = nil,
                      settings: BrowserSettings = BrowserSettings(), privateExceptions: [String: String] = [:]) -> String? {
        LocalAddress.httpURL(after: failure(code, address, certificate: certificate),
                             guessed: URL(string: guessed ?? address), in: settings,
                             privateExceptions: privateExceptions)?.absoluteString
    }

    /// A dev server answers https with something that isn't https. A device often has nothing there at all.
    @Test func aLocalServerWithoutHTTPSOpensOverHTTP() {
        #expect(http(NSURLErrorSecureConnectionFailed, "https://localhost:3000/a?b=1") == "http://localhost:3000/a?b=1")
        #expect(http(NSURLErrorCannotConnectToHost, "https://192.168.1.1/") == "http://192.168.1.1/")
        #expect(http(NSURLErrorSecureConnectionFailed, "https://homeassistant:8123/") == "http://homeassistant:8123/")
    }

    /// It showed a certificate, so it does have https: that's the warning page's job, with Visit Anyway.
    @Test func aRefusedCertificateStillGetsTheWarning() {
        #expect(http(NSURLErrorServerCertificateUntrusted, "https://192.168.1.1:8443/", certificate: "ab12") == nil)
        #expect(http(NSURLErrorSecureConnectionFailed, "https://192.168.1.1:8443/", certificate: "ab12") == nil)
    }

    /// Its https worked before, so something else answering without it isn't to be trusted quietly.
    @Test func aDeviceWhoseCertificateWasTrustedNeverDropsToHTTP() {
        var settings = BrowserSettings()
        settings.certificateExceptions["192.168.1.1:8443"] = "ab12"
        #expect(http(NSURLErrorCannotConnectToHost, "https://192.168.1.1:8443/", settings: settings) == nil)
        #expect(http(NSURLErrorCannotConnectToHost, "https://192.168.1.1/", settings: settings) == "http://192.168.1.1/")
        #expect(http(NSURLErrorCannotConnectToHost, "https://192.168.1.1/", privateExceptions: ["192.168.1.1:443": "cd"]) == nil)
    }

    @Test func aPublicSiteNeverDropsToHTTP() {
        #expect(http(NSURLErrorSecureConnectionFailed, "https://example.com/") == nil)
        #expect(http(NSURLErrorCannotConnectToHost, "https://8.8.8.8/") == nil)
    }

    /// Nothing guessed (a link, or https:// typed in full), or the failure is of somewhere it redirected to.
    @Test func onlyTheAddressThatWasGuessed() {
        let error = failure(NSURLErrorSecureConnectionFailed, "https://localhost:3000/")
        #expect(LocalAddress.httpURL(after: error, guessed: nil, in: BrowserSettings()) == nil)
        #expect(http(NSURLErrorSecureConnectionFailed, "https://nas.local/", guessed: "https://192.168.1.1/") == nil)
        #expect(http(NSURLErrorSecureConnectionFailed, "https://localhost:4000/", guessed: "https://localhost:3000/") == nil)
    }

    /// http wouldn't help, and trying it would only delay the error page.
    @Test func otherFailuresAreShown() {
        for code in [NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorNotConnectedToInternet, NSURLErrorCancelled] {
            #expect(http(code, "https://localhost:3000/") == nil)
        }
        #expect(http(NSURLErrorCannotConnectToHost, "http://localhost:3000/") == nil)
    }
}
