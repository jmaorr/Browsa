#if os(macOS)
import Foundation
import Testing
@testable import WebKitEngine

@Suite struct ExtensionTabAudioTests {
    /// Sound arrives in uneven pieces and leaves in even ones, as 16-bit samples, clipped rather than wrapped.
    @available(macOS 15.4, *)
    @Test func soundIsCutIntoEvenPieces() {
        final class Box: @unchecked Sendable { var pieces: [[Int16]] = [] }
        let box = Box()
        let chunks = ExtensionTabAudio.Chunks(size: 3) { data in
            box.pieces.append(data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) })
        }
        [Float(0), 1].withUnsafeBufferPointer { chunks.add($0, every: 1) }
        #expect(box.pieces.isEmpty)
        [Float(-1), 2, -.infinity].withUnsafeBufferPointer { chunks.add($0, every: 1) }
        #expect(box.pieces == [[0, 32767, -32767]])
        // Two channels side by side: only the first is kept.
        [Float(1), 0.5].withUnsafeBufferPointer { chunks.add($0, every: 2) }
        #expect(box.pieces.last == [32767, 0, 32767])
    }
}
#endif
