import Foundation

/// Checks whether the links on a page are broken, using HEAD requests from Swift.
///
/// JavaScript `fetch` can't reliably check cross-origin links (CORS blocks reading the response),
/// so this runs natively. Requests are made with a concurrency limit and a per-request timeout.
/// Results are grouped by HTTP status code.
@MainActor
final class BrokenLinkChecker: ObservableObject {
    /// One link's check result.
    struct Result: Identifiable {
        let id = UUID()
        let url: String
        let status: Int?
        let error: String?
        let duration: TimeInterval

        var isBroken: Bool {
            if error != nil { return true }
            guard let status else { return true }
            return status >= 400
        }

        var statusGroup: String {
            if error != nil { return "Error" }
            guard let status else { return "No response" }
            switch status {
            case 200..<300: return "2xx OK"
            case 300..<400: return "3xx Redirect"
            case 400..<500: return "4xx Client error"
            case 500..<600: return "5xx Server error"
            default: return "\(status)"
            }
        }
    }

    private(set) var results: [Result] = []
    private(set) var isChecking = false
    private(set) var checkedCount = 0
    private(set) var totalCount = 0

    private var task: Task<Void, Never>?

    var progress: Double {
        guard totalCount > 0 else { return 0 }
        return Double(checkedCount) / Double(totalCount)
    }

    /// Checks all unique http/https links found on the page. A page on the web can't have this Mac call at your router
    /// or another device at home: links to those are only checked on a page that is there itself.
    func check(links: [SEOLink], on page: String?, concurrency: Int = 6) {
        task?.cancel()
        let mayGoHome = HomeAddress.isOne(page.flatMap(URL.init(string:)))
        let uniqueURLs = Array(Set(links.map(\.href)
            .filter { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
            .filter { mayGoHome || !HomeAddress.isOne(URL(string: $0)) }))
        guard !uniqueURLs.isEmpty else {
            results = []
            return
        }

        isChecking = true
        results = []
        checkedCount = 0
        totalCount = uniqueURLs.count

        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isChecking = false }

            let session = makeSession(mayGoHome: mayGoHome)
            defer { session.invalidateAndCancel() }

            // Always `concurrency` at a time: as one answers the next is asked, so a slow site holds up no others.
            var waiting = uniqueURLs.makeIterator()
            await withTaskGroup(of: Result.self) { group in
                func ask() {
                    guard let next = waiting.next() else { return }
                    group.addTask { await Self.checkOne(session: session, urlString: next) }
                }
                for _ in 0..<concurrency { ask() }
                for await result in group {
                    guard !Task.isCancelled else { group.cancelAll(); break }
                    self.results.append(result)
                    self.checkedCount += 1
                    ask()
                }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        isChecking = false
    }

    /// Results grouped by status, for the UI. Broken groups first.
    var groupedResults: [(group: String, items: [Result])] {
        let grouped = Dictionary(grouping: results, by: \.statusGroup)
        let order = ["4xx Client error", "5xx Server error", "Error", "No response", "3xx Redirect", "2xx OK"]
        return order.compactMap { key in
            grouped[key].map { (key, $0.sorted { $0.url < $1.url }) }
        }
    }

    var brokenCount: Int { results.filter(\.isBroken).count }
    var okCount: Int { results.filter { !$0.isBroken }.count }

    // MARK: - Private

    private func makeSession(mayGoHome: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept": "*/*",
        ]
        return URLSession(configuration: config, delegate: mayGoHome ? nil : StaysAway(), delegateQueue: nil)
    }

    /// Checks one URL with a HEAD request, falling back to a ranged GET for servers that reject HEAD.
    private static func checkOne(session: URLSession, urlString: String) async -> Result {
        guard let url = URL(string: urlString) else {
            return Result(url: urlString, status: nil, error: "Invalid URL", duration: 0)
        }
        let start = Date()

        do {
            var request = URLRequest(url: url)
            request.httpMethod = "HEAD"
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return Result(url: urlString, status: nil, error: "Not HTTP", duration: Date().timeIntervalSince(start))
            }
            // Some servers reject HEAD (405) or don't implement it (501). Retry with a ranged GET.
            if http.statusCode == 405 || http.statusCode == 501 {
                var getRequest = URLRequest(url: url)
                getRequest.httpMethod = "GET"
                getRequest.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                // Only the answer's first lines: not every site minds the range, and it could be a film.
                let (body, getResponse) = try await session.bytes(for: getRequest)
                body.task.cancel()
                if let getHttp = getResponse as? HTTPURLResponse {
                    return Result(url: urlString, status: getHttp.statusCode, error: nil,
                                  duration: Date().timeIntervalSince(start))
                }
            }
            return Result(url: urlString, status: http.statusCode, error: nil,
                          duration: Date().timeIntervalSince(start))
        } catch {
            return Result(url: urlString, status: nil, error: error.localizedDescription,
                          duration: Date().timeIntervalSince(start))
        }
    }
}

/// Follows a link on to its next address, unless that's a device at home.
private final class StaysAway: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        HomeAddress.isOne(request.url) ? nil : request
    }
}

/// This Mac, and what's on the network around it.
enum HomeAddress {
    static func isOne(_ url: URL?) -> Bool {
        guard let host = url?.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[].")), !host.isEmpty else { return false }
        if host.contains(":") { return host == "::1" || host == "::" || host.hasPrefix("::ffff:") || ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains(where: host.hasPrefix) }
        // "router", "nas.local", and an address written as one number.
        if !host.contains(".") || [".local", ".localhost", ".test", ".lan", ".home.arpa", ".internal"].contains(where: host.hasSuffix) { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ $0.first?.isNumber == true && $0.allSatisfy { $0.isHexDigit || $0 == "x" } }) else { return false }
        let n = parts.compactMap { UInt8($0) }
        // Written in an odd way, it isn't an ordinary site's address either.
        guard n.count == 4, parts.count == 4 else { return true }
        return switch (n[0], n[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168), (172, 16...31), (100, 64...127): true
        default: false
        }
    }
}
