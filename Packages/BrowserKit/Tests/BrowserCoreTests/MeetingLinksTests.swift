import Foundation
import Testing
@testable import BrowserCore

@Suite struct MeetingLinksTests {
    @Test func findsTheCallAndTheDocuments() {
        let r = MeetingLinks.find(in: ["https://us02web.zoom.us/j/123?pwd=x", """
            Agenda: https://docs.google.com/document/d/1/edit
            Help: https://support.zoom.us/hc/articles/1 and https://zoom.us/u/abc
            """, nil])
        #expect(r.call?.absoluteString == "https://us02web.zoom.us/j/123?pwd=x")
        #expect(r.documents.map(\.absoluteString) == ["https://docs.google.com/document/d/1/edit"])
    }
    @Test func onlyRealCalls() {
        for s in ["https://meet.google.com/abc-defg-hij", "https://teams.microsoft.com/l/meetup-join/19", "https://acme.webex.com/meet/x"] {
            #expect(MeetingLinks.isCall(URL(string: s)!), "\(s)")
        }
        for s in ["https://meet.google.com/", "http://zoom.us/j/1", "https://evilzoom.us/j/1", "https://zoom.us.evil.com/j/1", "https://zoom.us/pricing"] {
            #expect(!MeetingLinks.isCall(URL(string: s)!), "\(s)")
        }
    }
}
