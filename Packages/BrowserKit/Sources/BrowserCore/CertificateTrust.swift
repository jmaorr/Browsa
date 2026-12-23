import BrowserEngine
import CryptoKit
import Foundation
import Security

// "Visit Anyway", shared by the Mac and iOS: which certificates the user has chosen to trust, and what the
// error page needs to offer it. The system checks every certificate first; these only decide about ones it
// refuses.

extension BrowserSettings {
    /// Whether the user has said to trust this certificate: this exact one with "Visit Anyway", or any on
    /// the home network with "Allow local certificate errors". `privateExceptions` are a private tab's own
    /// answers, which are never saved.
    public func trusts(_ certificate: ServerCertificate, privateExceptions: [String: String] = [:]) -> Bool {
        if allowLocalCertificateErrors, LocalNetwork.contains(host: certificate.host) { return true }
        return certificateExceptions[certificate.site] == certificate.fingerprint
            || privateExceptions[certificate.site] == certificate.fingerprint
    }
}

extension ServerCertificate {
    /// The certificate a site is showing, from the question WebKit asks on each secure connection.
    public init?(_ space: URLProtectionSpace) {
        guard let trust = space.serverTrust, let fingerprint = Self.fingerprint(of: trust) else { return nil }
        self.init(host: space.host, port: space.port, fingerprint: fingerprint)
    }

    /// SHA-256 of the site's own certificate, the first in the chain.
    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    private static let failures: Set<Int> = [
        NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
        NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
    ]

    /// Puts the refused certificate's fingerprint on a certificate failure, for "Visit Anyway". `seen` is
    /// what each site ("host:port") last showed. Other errors come back unchanged.
    public static func adding(_ seen: [String: String], to error: NSError, url: URL?) -> NSError {
        guard error.domain == NSURLErrorDomain, failures.contains(error.code),
              let url = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? url, let host = url.host(),
              let fingerprint = seen[site(host: host, port: url.port)] else { return error }
        var info = error.userInfo
        info[errorUserInfoKey] = fingerprint
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }
}
