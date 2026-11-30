import Testing
import Foundation
@testable import BrowserCore

@Suite struct StateFileRecoveryTests {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "StateFileRecoveryTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFailedLoadKeepsACopyAndLeavesAMarkerThatSurvivesTheNextSave() throws {
        let dir = folder()
        let state = dir.appending(path: "state.json")
        try Data("{ broken".utf8).write(to: state)
        StateFileRecovery.recordFailedLoad(of: state, at: Date(timeIntervalSince1970: 1_764_460_800))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let copy = try #require(names.first { $0.hasPrefix("state-unreadable-") })
        #expect(try Data(contentsOf: dir.appending(path: copy)) == Data("{ broken".utf8))
        // The app's next save writes the fallback over state.json; the marker is still there.
        try Data("{}".utf8).write(to: state)
        #expect(StateFileRecovery.hasFailedLoadMarker(for: state))
        StateFileRecovery.clearFailedLoadMarker(for: state)
        #expect(!StateFileRecovery.hasFailedLoadMarker(for: state))
    }

    @Test func aMissingFileIsANewInstallNotAFailure() throws {
        let dir = folder()
        let state = dir.appending(path: "state.json")
        StateFileRecovery.recordFailedLoad(of: state)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        #expect(!StateFileRecovery.hasFailedLoadMarker(for: state))
    }
}
