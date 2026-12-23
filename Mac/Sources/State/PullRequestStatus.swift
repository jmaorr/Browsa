import Extensibility
import Foundation
import Observation

/// A GitHub pull request's checks and conflicts, for a tab's preview. Asked from GitHub's public API when a preview
/// of such a tab opens, and kept for two minutes. Private repositories need the GitHub app connected to Chat,
/// whose key it then uses. No cookies go along.
@MainActor @Observable
final class PullRequestStatus {
    struct Status: Equatable {
        var state = "", title = ""
        var passed = 0, failed = 0, running = 0
        var hasConflicts = false

        /// The state in the reader's language.
        var stateName: String {
            switch state {
            case "Merged": String(localized: "Merged")
            case "Closed": String(localized: "Closed")
            case "Draft": String(localized: "Draft")
            default: String(localized: "Open")
            }
        }
    }
    static let shared = PullRequestStatus()
    private(set) var known: [String: Status] = [:]
    @ObservationIgnored private var asked: [String: Date] = [:]
    /// The key of the GitHub app connected to Chat, for private repositories.
    @ObservationIgnored var key: (@MainActor () async -> String?)?
    /// The key must not follow a redirect to another server.
    private static let web = URLSession(configuration: .ephemeral, delegate: StaysPut(), delegateQueue: nil)

    /// "owner/repo/pulls/12" when this is a pull request's page.
    static func path(_ url: URL?) -> String? {
        guard let url, url.scheme == "https", url.host() == "github.com" else { return nil }
        let p = url.path().split(separator: "/").map(String.init)
        guard p.count >= 4, p[2] == "pull", let n = Int(p[3]),
              [p[0], p[1]].allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil && $0 != ".." && $0 != "." }) else { return nil }
        return "\(p[0])/\(p[1])/pulls/\(n)"
    }

    func refresh(_ path: String) async {
        if let at = asked[path], at.timeIntervalSinceNow > -120 { return }
        asked[path] = .now
        struct Pull: Decodable { struct Head: Decodable { let sha: String }
            let state: String, merged: Bool?, draft: Bool?, title: String, mergeable: Bool?, head: Head }
        struct Checks: Decodable { struct Run: Decodable { let status: String, conclusion: String? }; let check_runs: [Run] }
        let repo = path.split(separator: "/").prefix(2).joined(separator: "/")
        let token = await key?()
        guard let pull: Pull = await Self.get(path, token), pull.head.sha.allSatisfy(\.isHexDigit) else { return }
        var s = Status(state: pull.merged == true ? "Merged" : pull.state == "closed" ? "Closed" : pull.draft == true ? "Draft" : "Open", title: pull.title)
        s.hasConflicts = pull.state == "open" && pull.mergeable == false
        if pull.state == "open", let checks: Checks = await Self.get("\(repo)/commits/\(pull.head.sha)/check-runs?per_page=100", token) {
            for run in checks.check_runs {
                if run.status != "completed" { s.running += 1 } else if ["success", "neutral", "skipped"].contains(run.conclusion ?? "") { s.passed += 1 } else { s.failed += 1 }
            }
        }
        known[path] = s
    }

    private static func get<T: Decodable>(_ path: String, _ token: String?) async -> T? {
        guard let url = URL(string: "https://api.github.com/repos/" + path) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await web.data(for: r), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
