import Testing
@testable import BrowserCore

@Suite struct TabGroupsTests {
    @Test func groupsBySiteAndChecksAModelsAnswer() {
        let g = TabGroups.bySite(["a.com", "b.com", "a.com", nil, "c.com", "c.com"])
        #expect(g.map(\.site) == ["a.com", "c.com"])
        #expect(g.map(\.indices) == [[0, 2], [4, 5]])
        let c = TabGroups.checked([("Travel.", [0, 1, 1, 9]), ("Again", [1, 2]), ("", [2, 3]), ("Work", [2, 3])], count: 4)
        #expect(c.map(\.name) == ["Travel", "Work"])
        #expect(c.map(\.indices) == [[0, 1], [2, 3]])
    }
}
