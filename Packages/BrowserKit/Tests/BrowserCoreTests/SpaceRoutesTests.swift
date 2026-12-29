import Foundation
import Testing
@testable import BrowserCore

@Suite struct SpaceRoutesTests {
    private let work = UUID(), personal = UUID()
    private func url(_ s: String) -> URL { URL(string: s)! }
    private func match(_ s: String, _ rules: [RouteRule], _ sets: [RouteSet] = [], spaces: Set<UUID>? = nil) -> SpaceRoutes.Match? {
        SpaceRoutes.match(for: url(s), rules: rules, sets: sets, spaces: spaces ?? [work, personal])
    }

    @Test func aRuleCoversItsSiteAndWhatIsUnderIt() {
        #expect(RoutePattern.matches("google.com", url("https://meet.google.com/abc?authuser=1")))
        #expect(RoutePattern.matches("github.com/acme", url("https://www.github.com/Acme/site")))
        #expect(!RoutePattern.matches("github.com/acme", url("https://github.com/acme-two")))
        #expect(!RoutePattern.matches("meet.google.com", url("https://google.com/")))
        #expect(!RoutePattern.matches("", url("https://example.com")))
    }

    /// The Space picks the sign-ins, so another site can't borrow a rule by carrying its address along.
    @Test func anAddressElsewhereInALinkDoesNotCount() {
        for link in ["https://example.com/?next=meet.google.com", "https://example.com/meet.google.com", "https://example.com/#meet.google.com",
                     "https://meet.google.com.example.com/", "https://notmeet.google.com.evil.test/", "https://meet.google.com@example.com/", "https://xmeet.google.com/"] {
            #expect(match(link, [RouteRule(pattern: "meet.google.com", destination: .space(work))]) == nil, "\(link)")
        }
    }

    @Test func theMostSpecificRuleWinsWhateverItsOrder() {
        let rules = [RouteRule(pattern: "github.com", destination: .space(personal)), RouteRule(pattern: "github.com/acme", destination: .littleWindow)]
        #expect(match("https://github.com/acme/site", rules)?.destination == .littleWindow)
        #expect(match("https://github.com/acme/site", rules.reversed())?.destination == .littleWindow)
        #expect(match("https://github.com/other", rules)?.destination == .space(personal))
        #expect(match("https://example.com", rules) == nil)
    }

    @Test func rulesBeatSetsAndASetWithNowhereToGoIsPassedOver() {
        let set = RouteSet(name: "Calls", sites: ["zoom.us", "meet.google.com"], destination: .littleWindow)
        #expect(match("https://zoom.us/j/1", [], [set]) == SpaceRoutes.Match(destination: .littleWindow, pattern: "zoom.us", setID: set.id))
        #expect(match("https://zoom.us/j/1", [RouteRule(pattern: "us", destination: .currentSpace)], [set])?.destination == .currentSpace)
        #expect(match("https://zoom.us/j/1", [], [RouteSet(name: "New", sites: ["zoom.us"], destination: nil)]) == nil)
    }

    @Test func aRuleToADeletedSpaceIsPassedOver() {
        let rules = [RouteRule(pattern: "github.com/acme", destination: .space(work)), RouteRule(pattern: "github.com", destination: .space(personal))]
        #expect(match("https://github.com/acme", rules, spaces: [personal])?.destination == .space(personal))
    }

    @Test func onlyPagesAreRouted() {
        #expect(SpaceRoutes.match(for: URL(fileURLWithPath: "/tmp/a.html"), rules: [RouteRule(pattern: "tmp", destination: .littleWindow)], sets: [], spaces: []) == nil)
    }

    @Test func destinationsSurviveSaving() throws {
        for destination in [RouteDestination.space(work), .currentSpace, .littleWindow] {
            let rule = RouteRule(pattern: "a.com", destination: destination), set = RouteSet(name: "A", sites: ["a.com"], destination: destination)
            #expect(try JSONDecoder().decode(RouteRule.self, from: JSONEncoder().encode(rule)) == rule)
            #expect(try JSONDecoder().decode(RouteSet.self, from: JSONEncoder().encode(set)) == set)
        }
    }

    /// 1.4 saved a Space id and nothing else, and needs one to read a rule at all.
    @Test func readsWhat14SavedAndTheOtherWayRound() throws {
        struct OldRule: Codable { var id = UUID(); var pattern: String; var spaceID: UUID }
        struct OldSet: Codable { var id = UUID(); var name: String; var sites: [String]; var spaceID: UUID?; var templateID: String? }
        let rule = try JSONDecoder().decode(RouteRule.self, from: JSONEncoder().encode(OldRule(pattern: "a.com", spaceID: work)))
        #expect(rule.pattern == "a.com" && rule.destination == .space(work))
        let set = try JSONDecoder().decode(RouteSet.self, from: JSONEncoder().encode(OldSet(name: "Work tools", sites: ["a.com"], spaceID: nil, templateID: "work")))
        #expect(set.destination == nil && set.templateID == "work")
        let old = try JSONDecoder().decode([OldRule].self, from: JSONEncoder().encode([RouteRule(pattern: "a.com", destination: .littleWindow), RouteRule(pattern: "b.com", destination: .space(work))]))
        #expect(old.map(\.pattern) == ["a.com", "b.com"] && old[1].spaceID == work)
    }

    @Test func onlyArcTextThatNamesASiteComesAlong() {
        #expect(ArcRoute.pattern("https://Meet.Google.com/") == "meet.google.com")
        #expect(ArcRoute.pattern("www.github.com/Acme/") == "github.com/acme")
        #expect(ArcRoute.pattern("google.com/search?q=") == "google.com/search")
        #expect(ArcRoute.pattern("localhost:3000") == "localhost")
        #expect(ArcRoute.pattern(".atlassian.net") == "atlassian.net")
        for text in ["figma", "/invoices", "/docs.pdf", "", "  ", "https://", "?a=b.com", "two words.com"] { #expect(ArcRoute.pattern(text) == nil, "\(text)") }
    }

    @Test func readsArcsRoutes() {
        func rule(_ destination: String, _ kind: String, _ text: String) -> String {
            #"{"id":"R","destination":\#(destination),"sourceComponents":[{"id":"C","componentType":{"urlMatch":{"_0":{"\#(kind)":{}},"_1":"\#(text)"}}}]}"#
        }
        let json = "{\"version\":1,\"defaultDestination\":{\"littleArc\":{\"_0\":{\"mostRecent\":{}}}},\"rules\":[" + [
            rule(#"{"space":{"_0":{"space":{"_0":"S-WORK"}}}}"#, "contains", "meet.google.com"),
            rule(#"{"space":{"_0":{"mostRecent":{}}}}"#, "matches", "example.com"),
            rule(#"{"littleArc":{"_0":{"mostRecent":{}}}}"#, "contains", "x.com"),
            rule(#"{"space":{"_0":{"mostRecent":{}}}}"#, "startsWith", "unknown.com"),
            rule(#"{"somethingNew":{}}"#, "contains", "y.com"),
            rule(#"{"littleArc":{"_0":{"mostRecent":{}}}}"#, "contains", "figma"),
        ].joined(separator: ",") + "]}"
        #expect(ArcRoute.read(Data(json.utf8)) == [
            ArcRoute(pattern: "meet.google.com", destination: .space("S-WORK")),
            ArcRoute(pattern: "example.com", destination: .currentSpace),
            ArcRoute(pattern: "x.com", destination: .littleWindow),
        ])
        #expect(ArcRoute.read(Data("not json".utf8)).isEmpty)
    }
}
