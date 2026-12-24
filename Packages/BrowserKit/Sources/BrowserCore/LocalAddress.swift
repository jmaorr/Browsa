import BrowserEngine
import Foundation

/// Opening a local address typed without http:// or https://, such as "localhost:3000" or "192.168.1.1".
///
/// Browsa puts https in front of whatever is typed. Most dev servers and many devices on a home network have
/// no https, and the page would stop at "This connection isn't private" with no certificate to accept.
public enum LocalAddress {
    /// The http address to load after `guessed` failed, or nil if the failure should be shown.
    ///
    /// Only for the address that was guessed, on this device or the local network, when nothing answered with
    /// https there. One that showed a certificate gets the warning and "Visit Anyway". One whose certificate
    /// the user has trusted has https, so losing it isn't passed over. `privateExceptions` are a private
    /// tab's own answers.
    public static func httpURL(after error: NSError, guessed: URL?, in settings: BrowserSettings,
                               privateExceptions: [String: String] = [:]) -> URL? {
        guard let guessed, error.domain == NSURLErrorDomain,
              [NSURLErrorSecureConnectionFailed, NSURLErrorCannotConnectToHost].contains(error.code),
              error.userInfo[ServerCertificate.errorUserInfoKey] == nil else { return nil }
        let failed = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? guessed
        guard failed.scheme?.lowercased() == "https", let host = failed.host(), LocalNetwork.contains(host: host),
              host.lowercased() == guessed.host()?.lowercased(), failed.port == guessed.port else { return nil }
        let site = ServerCertificate.site(host: host, port: failed.port)
        guard settings.certificateExceptions[site] == nil, privateExceptions[site] == nil else { return nil }
        var parts = URLComponents(url: failed, resolvingAgainstBaseURL: false)
        parts?.scheme = "http"
        return parts?.url
    }
}
