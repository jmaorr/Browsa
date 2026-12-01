import Foundation
import Testing
@testable import Sync

@Suite struct PositionTests {
    // Expected values are the outputs of `generateKeyBetween` in the fractional-indexing JavaScript package
    // (its own test table), so keys made here interleave with keys made by that package.
    @Test(arguments: [
        (nil, nil, "a0"), ("a0", nil, "a1"), (nil, "a0", "Zz"), ("a0", "a1", "a0V"), ("a1", "a2", "a1V"),
        ("a0V", "a1", "a0l"), ("Zz", "a0", "ZzV"), ("Zz", "a1", "a0"), (nil, "Y00", "Xzzz"), ("bzz", nil, "c000"),
        ("a0", "a0V", "a0G"), ("a0", "a0G", "a08"), ("b125", "b129", "b127"), ("a0", "a1V", "a1"), ("Zz", "a01", "a0"),
        (nil, "a0V", "a0"), (nil, "b999", "b99"),
        (nil, "A000000000000000000000000001", "A000000000000000000000000000V"),
        ("zzzzzzzzzzzzzzzzzzzzzzzzzzy", nil, "zzzzzzzzzzzzzzzzzzzzzzzzzzz"),
        ("zzzzzzzzzzzzzzzzzzzzzzzzzzz", nil, "zzzzzzzzzzzzzzzzzzzzzzzzzzzV"),
    ] as [(String?, String?, String)])
    func matchesTheJavaScriptPackage(a: String?, b: String?, expected: String) throws {
        #expect(try Position.between(a, b) == expected)
    }

    @Test func refusesBadInput() {
        #expect(throws: Position.Failure.self) { try Position.between(nil, "A00000000000000000000000000") }
        #expect(throws: Position.Failure.self) { try Position.between("a0", "a0") }
        #expect(throws: Position.Failure.self) { try Position.between("a1", "a0") }
        #expect(throws: Position.Failure.self) { try Position.between("a00", nil) }  // trailing zero
        #expect(throws: Position.Failure.self) { try Position.between("0", nil) }    // no integer part
        #expect(!Position.isValid("a-1"))
    }

    @Test func manyKeysSortInOrderAndFitTheServersAlphabet() throws {
        let keys = try Position.between("a0", "a1", count: 50)
        #expect(keys == keys.sorted())
        #expect(Set(keys).count == 50)
        #expect(keys.first! > "a0" && keys.last! < "a1")
        let allowed = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        #expect(keys.allSatisfy { $0.allSatisfy(allowed.contains) && $0.count <= 128 })
        // Byte order, which is what the server compares.
        let bytes = keys.map { Array($0.utf8) }
        #expect(bytes == bytes.sorted { $0.lexicographicallyPrecedes($1) })
    }

    @Test func movingOneItemChangesOnlyItsKey() {
        let ids = ["a", "b", "c", "d", "e"]
        let first = Position.keys(for: ids, existing: [:])
        #expect(ids.map { first[$0]! } == ids.map { first[$0]! }.sorted())
        // "e" moves to the front.
        let moved = Position.keys(for: ["e", "a", "b", "c", "d"], existing: first)
        #expect(moved.filter { first[$0.key] != $0.value }.map(\.key) == ["e"])
        #expect(moved["e"]! < moved["a"]!)
    }

    @Test func newItemsGetKeysBetweenTheirNeighbours() {
        let existing = ["a": "a0", "c": "a1"]
        let keys = Position.keys(for: ["a", "b", "c", "d"], existing: existing)
        #expect(keys["a"] == "a0" && keys["c"] == "a1")
        #expect(keys["b"]! > "a0" && keys["b"]! < "a1")
        #expect(keys["d"]! > "a1")
    }

    @Test func tiesAndForeignKeysAreReplaced() {
        // Two items with the same key: one keeps it, the other gets a new one after it.
        let tie = Position.keys(for: ["x", "y"], existing: ["x": "a0", "y": "a0"])
        #expect(tie["x"] == "a0" && tie["y"]! > "a0")
        // A key this scheme can't extend ("0") is replaced.
        let foreign = Position.keys(for: ["x", "y"], existing: ["x": "0", "y": "a5"])
        #expect(foreign["y"] == "a5" && foreign["x"]! < "a5")
    }

    @Test func sortingBreaksTiesById() {
        let items = [("b", "a0"), ("a", "a0"), ("c", "Zz")]
        #expect(Position.sorted(items, key: \.1, id: \.0).map(\.0) == ["c", "a", "b"])
    }
}
