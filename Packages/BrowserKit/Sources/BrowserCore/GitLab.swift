import Foundation

// MARK: GitLab, signed in as you

/// Reads your merge requests from GitLab's API (gitlab.com/api/v4) with the space's own GitLab
/// login, the way `GitHubPulls` reads GitHub: no token, no sign-in of Browsa's own. GitLab's API
/// answers clean JSON, so there is no page to scrape — the session cookie the space already has
/// is enough for GET requests, which is how GitLab's own frontend calls the same endpoints.
public enum GitLabMergeRequests {
    public enum Failure: Error, Equatable, Sendable {
        case notSignedIn, rateLimited, unexpectedResponse
        public var message: String {
            switch self {
            case .notSignedIn: String(localized: "Sign in to GitLab in this space to fill this folder.")
            case .rateLimited: String(localized: "GitLab asked Browsa to slow down. It'll try again shortly.")
            case .unexpectedResponse: String(localized: "GitLab answered in a way Browsa didn't understand.")
            }
        }
    }

    /// The merge requests a folder shows: the ones you opened, the ones assigned to you, and the
    /// reviews asked of you.
    public enum Filter: String, CaseIterable, Codable, Sendable {
        case createdByMe, assignedToMe, reviewRequests

        public var title: String {
            switch self {
            case .createdByMe: String(localized: "Created by Me")
            case .assignedToMe: String(localized: "Assigned to Me")
            case .reviewRequests: String(localized: "Review Requests")
            }
        }
    }

    /// The filters to fetch, in a fixed order. None chosen reads as all of them.
    public static func chosen(_ filters: Set<Filter>) -> [Filter] {
        let picked = Filter.allCases.filter(filters.contains)
        return picked.isEmpty ? Filter.allCases : picked
    }

    /// The API request for one filter's open merge requests, newest update first. Review requests
    /// are searched by the signed-in user's username, which the caller reads from `/user` first
    /// and passes as `reviewer`; without it there is no request to make.
    public static func request(for filter: Filter, reviewer: String? = nil) -> URLRequest? {
        var c = URLComponents(string: "https://gitlab.com/api/v4/merge_requests")!
        var query = [URLQueryItem(name: "state", value: "opened"),
                     URLQueryItem(name: "order_by", value: "updated_at"),
                     URLQueryItem(name: "sort", value: "desc"),
                     URLQueryItem(name: "per_page", value: "\(LiveFolders.limit)")]
        switch filter {
        case .createdByMe: query.append(URLQueryItem(name: "scope", value: "created_by_me"))
        case .assignedToMe: query.append(URLQueryItem(name: "scope", value: "assigned_to_me"))
        case .reviewRequests:
            guard let reviewer else { return nil }
            query.append(URLQueryItem(name: "scope", value: "all"))
            query.append(URLQueryItem(name: "reviewer_username", value: reviewer))
        }
        c.queryItems = query
        guard let url = c.url else { return nil }
        var r = URLRequest(url: url)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Browsa", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// The signed-in user. Also the sign-in check: GitLab answers 401 here when the space's
    /// session cookie isn't signed in, before any search is attempted.
    public static func userRequest() -> URLRequest {
        var r = URLRequest(url: URL(string: "https://gitlab.com/api/v4/user")!)
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Browsa", forHTTPHeaderField: "User-Agent")
        return r
    }

    /// Reads the `/user` answer: the username the review-request search needs.
    public static func readUser(_ data: Data, status: Int) -> Result<String, Failure> {
        if status == 401 { return .failure(.notSignedIn) }
        if status == 429 { return .failure(.rateLimited) }
        guard (200..<300).contains(status) else { return .failure(.unexpectedResponse) }
        struct User: Decodable { let username: String }
        guard let user = try? JSONDecoder().decode(User.self, from: data), !user.username.isEmpty else {
            return .failure(.unexpectedResponse)
        }
        return .success(user.username)
    }

    /// Reads one search answer. `status` is the HTTP status; a sign-in page or a 401 means the
    /// space isn't signed in to GitLab.
    public static func read(_ data: Data, status: Int) -> Result<[FetchedItem], Failure> {
        if status == 401 { return .failure(.notSignedIn) }
        if status == 429 { return .failure(.rateLimited) }
        guard (200..<300).contains(status) else { return .failure(.unexpectedResponse) }
        do {
            return .success(try items(from: data))
        } catch {
            return .failure(.unexpectedResponse)
        }
    }

    private struct MergeRequest: Decodable {
        let iid: Int
        let title: String
        let web_url: String
        let state: String?
        let updated_at: String?
    }

    /// One entry of the answer, or nothing if it isn't a merge request: one odd entry shouldn't
    /// empty the whole filter.
    private struct Entry: Decodable {
        let mr: MergeRequest?
        init(from decoder: Decoder) throws { mr = try? MergeRequest(from: decoder) }
    }

    /// The merge requests in an API response, titled "Title · project!123" so ones from different
    /// projects tell apart, the way `GitHubSearch` titles pull requests. Only open ones are
    /// listed, even though the request already asks for them, and only links to a merge request
    /// page on https://gitlab.com: they open as pinned tabs signed in to the space's GitLab.
    public static func items(from data: Data) throws -> [FetchedItem] {
        try JSONDecoder().decode([Entry].self, from: data).compactMap(\.mr).compactMap { mr in
            if let state = mr.state, state != "opened" { return nil }
            guard let webURL = URL(string: mr.web_url), webURL.scheme?.lowercased() == "https",
                  webURL.host()?.lowercased() == "gitlab.com", webURL.user == nil, webURL.port == nil,
                  mergeRequestPath(webURL.path()) != nil else { return nil }
            let project = project(of: webURL) ?? ""
            let titled = project.isEmpty ? "\(mr.title) !\(mr.iid)" : "\(mr.title) · \(project)!\(mr.iid)"
            return FetchedItem(key: webURL.absoluteString, title: titled, url: webURL,
                               date: mr.updated_at.flatMap(Self.date))
        }
    }

    /// The project a merge request's page belongs to ("app" for
    /// gitlab.com/acme/app/-/merge_requests/1), whatever the group nesting above it.
    public static func project(of url: URL) -> String? {
        let parts = url.path().split(separator: "/")
        guard let dash = parts.firstIndex(of: "-"), dash >= 2, dash + 1 < parts.count,
              parts[dash + 1] == "merge_requests" else { return nil }
        return String(parts[dash - 1])
    }

    /// Where a GitLab path points: the project and number of "acme/app/-/merge_requests/12".
    /// Subgroups nest, so the project is the part just before the "/-" separator.
    public static func mergeRequestPath(_ path: String) -> (project: String, iid: Int)? {
        let parts = path.split(separator: "/")
        guard let dash = parts.firstIndex(of: "-"), dash >= 2, dash + 2 < parts.count,
              parts[dash + 1] == "merge_requests", let iid = Int(parts[dash + 2]) else { return nil }
        return (String(parts[dash - 1]), iid)
    }

    /// GitLab's error message in a failed response, if it sent one.
    public static func message(from data: Data) -> String? {
        struct E: Decodable { let message: String?; let error: String? }
        guard let e = try? JSONDecoder().decode(E.self, from: data) else { return nil }
        return e.message ?? e.error
    }

    public static func unique(_ items: [FetchedItem]) -> [FetchedItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.key.lowercased()).inserted }
    }

    /// GitLab writes its timestamps with fractional seconds ("2026-12-04T18:42:27.000Z"), which
    /// a plain ISO 8601 read misses, so both shapes are tried.
    static func date(_ s: String) -> Date? {
        if let d = try? Date(s, strategy: .iso8601) { return d }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }
}
