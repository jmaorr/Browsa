import Foundation

/// For requests that carry a key: a redirect is only followed on the same server. A key in a header of its own, or
/// in the request's body, would otherwise go along to wherever the redirect points.
public final class StaysPut: NSObject, URLSessionTaskDelegate {
    public override init() {}

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        Self.isSameServer(task.originalRequest?.url, request.url) ? request : nil
    }

    /// Same scheme too: https to http on one host would send the key unprotected.
    public static func isSameServer(_ a: URL?, _ b: URL?) -> Bool {
        guard let a, let b, let host = a.host()?.lowercased(), let scheme = a.scheme?.lowercased() else { return false }
        func port(_ u: URL) -> Int { u.port ?? (u.scheme?.lowercased() == "https" ? 443 : 80) }
        return host == b.host()?.lowercased() && scheme == b.scheme?.lowercased() && port(a) == port(b)
    }
}
