import Foundation
import Testing
@testable import BrowserCore

@Suite struct LinkRoutesTests {
    private let work = UUID(), personal = UUID()
    private func url(_ s: String) -> URL { URL(string: s)! }

    @Test func containsLooksAnywhereInTheAddress() {
        let route = LinkRoute(text: "https://Meet.Google.com/", destination: .littleWindow)
        #expect(route.matches(url("https://meet.google.com/abc-defg-hij?authuser=1")))
        #expect(!route.matches(url("https://google.com/")))
        #expect(LinkRoute(text: "github.com/acme", destination: .littleWindow).matches(url("https://www.github.com/Acme/site")))
    }

    @Test func equalsIsTheWholeAddress() {
        let route = LinkRoute(match: .equals, text: "www.example.com/", destination: .littleWindow)
        #expect(route.matches(url("https://example.com")))
        #expect(!route.matches(url("https://example.com/a")))
        #expect(!route.matches(url("https://mail.example.com")))
    }

    @Test func emptyRoutesAndFilesAreNeverClaimed() {
        #expect(!LinkRoute(text: "  ", destination: .littleWindow).matches(url("https://example.com")))
        #expect(!LinkRoute(text: "https://", destination: .littleWindow).matches(url("https://example.com")))
        #expect(!LinkRoute(text: "tmp", destination: .littleWindow).matches(URL(fileURLWithPath: "/tmp/a.html")))
    }

    @Test func theFirstRouteWinsAndADeletedSpaceIsPassedOver() {
        let routes = [LinkRoute(text: "github.com/acme", destination: .space(work)),
                      LinkRoute(text: "github.com", destination: .space(personal))]
        let acme = url("https://github.com/acme/site")
        #expect(LinkRoutes.route(for: acme, in: routes, spaces: [work, personal])?.destination == .space(work))
        #expect(LinkRoutes.route(for: acme, in: routes, spaces: [personal])?.destination == .space(personal))
        #expect(LinkRoutes.route(for: url("https://example.com"), in: routes, spaces: [work, personal]) == nil)
    }

    @Test func routesFollowASpaceThatTookANewID() {
        let new = UUID()
        let out = LinkRoutes.repointed([LinkRoute(text: "a.com", destination: .space(work)),
                                        LinkRoute(text: "b.com", destination: .littleWindow)], [work: new])
        #expect(out.map(\.destination) == [.space(new), .littleWindow])
    }

    @Test func importingTwiceAddsNothing() {
        let first = LinkRoutes.adding([LinkRoute(text: "a.com", destination: .littleWindow), LinkRoute(text: " ", destination: .littleWindow)], to: [])
        #expect(first.count == 1)
        #expect(LinkRoutes.adding([LinkRoute(text: "https://A.com/", destination: .space(work))], to: first) == first)
    }

    @Test func routesSurviveSaving() throws {
        let routes = [LinkRoute(text: "a.com", destination: .space(work)), LinkRoute(match: .equals, text: "b.com", destination: .currentSpace)]
        #expect(try JSONDecoder().decode([LinkRoute].self, from: JSONEncoder().encode(routes)) == routes)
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
            rule(#"{"littleArc":{"_0":{"mostRecent":{}}}}"#, "contains", ""),
        ].joined(separator: ",") + "]}"
        #expect(ArcRoute.read(Data(json.utf8)) == [
            ArcRoute(match: .contains, text: "meet.google.com", destination: .space("S-WORK")),
            ArcRoute(match: .equals, text: "example.com", destination: .currentSpace),
            ArcRoute(match: .contains, text: "x.com", destination: .littleWindow),
        ])
        #expect(ArcRoute.read(Data("not json".utf8)).isEmpty)
    }
}
