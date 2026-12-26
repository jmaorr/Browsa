import Foundation

/// Finds the call and the documents in a calendar event's text.
public enum MeetingLinks {
    /// Where calls are held, and what the address looks like there.
    private static let calls: [(host: String, path: String)] = [
        ("meet.google.com", "^/[a-z]{3}-?[a-z]{4}-?[a-z]{3}"), ("zoom.us", "^/(j|my|w|s)/"), ("zoom.com", "^/(j|my|w|s)/"),
        ("teams.microsoft.com", "^/(l/meetup-join|meet)/"), ("teams.live.com", "^/meet/"), ("webex.com", "."), ("whereby.com", "^/."),
        ("meet.jit.si", "^/."), ("around.co", "^/."), ("gather.town", "^/."), ("facetime.apple.com", "^/join"), ("app.slack.com", "^/huddle/"),
        ("discord.gg", "^/."), ("chime.aws", "^/."), ("meet.goto.com", "^/."),
    ]

    public static func links(in texts: [String?]) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var out: [URL] = []
        for case let text? in texts {
            for m in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = m.url, url.scheme == "https", url.host() != nil, !out.contains(url) else { continue }
                out.append(url)
            }
        }
        return out
    }

    public static func isCall(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return calls.contains { (host == $0.host || host.hasSuffix("." + $0.host)) && url.path.range(of: $0.path, options: .regularExpression) != nil }
    }

    /// The call, and up to five other pages: agendas and documents. Invitations are full of links that aren't
    /// either (help, dial-in numbers, "accept"), so only places where people keep documents count.
    public static func find(in texts: [String?]) -> (call: URL?, documents: [URL]) {
        let all = links(in: texts)
        let places = ["docs.google.com", "drive.google.com", "notion.so", "notion.com", "notion.site", "figma.com", "github.com", "gitlab.com",
                      "linear.app", "atlassian.net", "sharepoint.com", "dropbox.com", "miro.com", "craft.do", "coda.io", "asana.com", "canva.com", "airtable.com"]
        let documents = all.filter { u in
            let host = u.host()?.lowercased() ?? ""
            return !isCall(u) && u.path.count > 1 && places.contains { host == $0 || host.hasSuffix("." + $0) }
        }
        return (all.first(where: isCall), Array(documents.prefix(5)))
    }
}
