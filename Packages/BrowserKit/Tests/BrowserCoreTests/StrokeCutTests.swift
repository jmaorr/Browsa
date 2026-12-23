import XCTest
@testable import BrowserCore

final class StrokeCutTests: XCTestCase {
    private let line = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]

    func testCutsALineBetweenItsPoints() throws {
        let left = try XCTUnwrap(StrokeCut.pieces(of: line, erasing: CGPoint(x: 50, y: 0), to: CGPoint(x: 50, y: 0), radius: 10))
        XCTAssertEqual(left.count, 2)
        XCTAssertEqual(left[0].first, line[0]); XCTAssertEqual(left[1].last, line[1])
        XCTAssertEqual(left[0].last!.x, 40, accuracy: 1.5); XCTAssertEqual(left[1].first!.x, 60, accuracy: 1.5)
    }

    func testAFastEraserLeavesNoGapInItsPath() {
        // It jumped from above the line to below it, with no point on it.
        XCTAssertEqual(StrokeCut.pieces(of: line, erasing: CGPoint(x: 50, y: -80), to: CGPoint(x: 50, y: 80), radius: 5)?.count, 2)
    }

    func testMissingChangesNothing() {
        XCTAssertNil(StrokeCut.pieces(of: line, erasing: CGPoint(x: 50, y: 30), to: CGPoint(x: 60, y: 30), radius: 10))
        XCTAssertNil(StrokeCut.pieces(of: [], erasing: .zero, to: .zero, radius: 10))
    }

    func testEndsAndWhole() {
        let end = StrokeCut.pieces(of: line, erasing: .zero, to: .zero, radius: 10)
        XCTAssertEqual(end?.count, 1); XCTAssertEqual(end?[0].last, line[1])
        XCTAssertEqual(StrokeCut.pieces(of: line, erasing: line[0], to: line[1], radius: 10), [])
    }

    func testKeepsTheOtherPoints() {
        let many = (0...100).map { CGPoint(x: Double($0), y: 0) }
        let left = StrokeCut.pieces(of: many, erasing: CGPoint(x: 80, y: 0), to: CGPoint(x: 80, y: 0), radius: 5)
        XCTAssertEqual(left?[0].prefix(70), many.prefix(70))
        XCTAssertLessThan(left!.joined().count, 105)
    }
}
