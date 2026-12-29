import Foundation
import CoreGraphics
import Testing
@testable import BrowserCore

@Suite struct CaptureGeometryTests {
    @Test func aPageShorterThanTheWindowIsOneWholeTile() {
        let plan = CaptureGeometry.tilePlan(contentHeight: 300, viewportHeight: 800, pixelsPerUnit: 2)
        #expect(plan.tiles == [.init(scrollY: 0, cropY: 0, height: 800, destinationY: 0)])
        #expect(plan.totalHeight == 800)
        #expect(!plan.isTruncated)
    }

    @Test func theLastTileScrollsAsFarAsItCanAndKeepsOnlyTheNewStrip() {
        let plan = CaptureGeometry.tilePlan(contentHeight: 2000, viewportHeight: 800, pixelsPerUnit: 2)
        #expect(plan.tiles == [
            .init(scrollY: 0, cropY: 0, height: 800, destinationY: 0),
            .init(scrollY: 800, cropY: 0, height: 800, destinationY: 800),
            .init(scrollY: 1200, cropY: 400, height: 400, destinationY: 1600),
        ])
        #expect(plan.totalHeight == 2000)
        #expect(!plan.isTruncated)
    }

    @Test func tilesCoverThePageWithNoGapsOrOverlaps() {
        let plan = CaptureGeometry.tilePlan(contentHeight: 5432, viewportHeight: 777, pixelsPerUnit: 2)
        var y: CGFloat = 0
        for tile in plan.tiles {
            #expect(tile.destinationY == y)
            // The strip kept is the part of the page at destinationY.
            #expect(tile.scrollY + tile.cropY == tile.destinationY)
            #expect(tile.cropY + tile.height <= 777)
            y += tile.height
        }
        #expect(y == 5432)
    }

    @Test func aStretchOfThePageTakesOnlyItsOwnScreenfuls() {
        let plan = CaptureGeometry.tilePlan(from: 1000, to: 1900, pageHeight: 2000, viewportHeight: 800, pixelsPerUnit: 2)
        #expect(plan.tiles == [
            .init(scrollY: 1000, cropY: 0, height: 800, destinationY: 0),
            .init(scrollY: 1200, cropY: 600, height: 100, destinationY: 800),
        ])
        #expect(plan.totalHeight == 900)
        #expect(!plan.isTruncated)
    }

    @Test func aStretchSmallerThanTheWindowIsNotPaddedOut() {
        let plan = CaptureGeometry.tilePlan(from: 1900, to: 2100, pageHeight: 2000, viewportHeight: 800, pixelsPerUnit: 2)
        #expect(plan.tiles == [.init(scrollY: 1200, cropY: 700, height: 100, destinationY: 0)])
        #expect(plan.totalHeight == 100)
    }

    @Test func aVeryLongPageStopsAtTheCap() {
        // 20,000 pixels at 2 pixels a unit is 10,000 units of page.
        let plan = CaptureGeometry.tilePlan(contentHeight: 50_000, viewportHeight: 900, pixelsPerUnit: 2, maxPixelHeight: 20_000)
        #expect(plan.isTruncated)
        #expect(plan.totalHeight == 10_000)
        #expect(plan.tiles.count == 12)
        #expect(plan.tiles.last == .init(scrollY: 9900, cropY: 0, height: 100, destinationY: 9900))
    }

    @Test func nonsenseSizesMakeNoTiles() {
        #expect(CaptureGeometry.tilePlan(contentHeight: 1000, viewportHeight: 0, pixelsPerUnit: 2).tiles.isEmpty)
        #expect(CaptureGeometry.tilePlan(contentHeight: 0, viewportHeight: 800, pixelsPerUnit: 2).tiles.isEmpty)
        #expect(CaptureGeometry.tilePlan(contentHeight: 1000, viewportHeight: 800, pixelsPerUnit: 0).tiles.isEmpty)
    }

    @Test func aSelectionIsTheSameWhicheverWayItWasDragged() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let a = CGPoint(x: 300, y: 400), b = CGPoint(x: 100, y: 150)
        let expected = CGRect(x: 100, y: 150, width: 200, height: 250)
        #expect(CaptureGeometry.selection(from: a, to: b, in: bounds) == expected)
        #expect(CaptureGeometry.selection(from: b, to: a, in: bounds) == expected)
    }

    @Test func aSelectionStaysInsideThePage() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let rect = CaptureGeometry.selection(from: CGPoint(x: 900, y: 700), to: CGPoint(x: 1200, y: 950), in: bounds)
        #expect(rect == CGRect(x: 900, y: 700, width: 100, height: 100))
    }

    @Test func aTinyDragIsNotASelection() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        #expect(CaptureGeometry.selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 14, y: 300), in: bounds) == nil)
        #expect(CaptureGeometry.selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 10, y: 10), in: bounds) == nil)
        #expect(CaptureGeometry.selection(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 16, y: 16), in: bounds) != nil)
    }

    @Test func pointsBecomeWholePixelsRoundedOutwards() {
        #expect(CaptureGeometry.pixelRect(CGRect(x: 10, y: 20, width: 100, height: 50), scale: 2)
                == CGRect(x: 20, y: 40, width: 200, height: 100))
        #expect(CaptureGeometry.pixelRect(CGRect(x: 10.3, y: 20.3, width: 100.2, height: 50.2), scale: 2)
                == CGRect(x: 20, y: 40, width: 201, height: 101))
    }

    @Test func markupIsHeavierOnRetinaAndOnVeryWidePictures() {
        #expect(CaptureGeometry.markupUnit(pixelWidth: 800, scale: 1) == 1)
        #expect(CaptureGeometry.markupUnit(pixelWidth: 600, scale: 2) == 2)
        #expect(CaptureGeometry.markupUnit(pixelWidth: 5120, scale: 2) == 5.12)
    }

    @Test func fileNamesCarryTheTimeAndAvoidOnesInUse() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        // 3 December 2026, 14:05:09 UTC.
        let date = Date(timeIntervalSince1970: 1_796_306_709)
        #expect(CaptureGeometry.filename(at: date, fileExtension: "png", timeZone: utc)
                == "Browsa Screenshot 2026-12-03 at 14.05.09.png")
        let taken: Set = ["Browsa Screenshot 2026-12-03 at 14.05.09.pdf", "Browsa Screenshot 2026-12-03 at 14.05.09 2.pdf"]
        #expect(CaptureGeometry.filename(at: date, fileExtension: "pdf", timeZone: utc, isTaken: taken.contains)
                == "Browsa Screenshot 2026-12-03 at 14.05.09 3.pdf")
    }
}

@Suite struct AnnotationTests {
    @Test func theDefaultColourIsRed() {
        #expect(AnnotationColor.palette.first?.color == AnnotationColor(hex: 0xFF3B30))
        #expect(Annotation(shape: .line(from: .zero, to: CGPoint(x: 1, y: 1)), lineWidth: 2).color == .red)
        #expect(AnnotationColor.palette.count == 7)
    }

    @Test func anArrowheadPointsAlongTheArrowAndIsSymmetrical() {
        let head = ArrowGeometry.head(from: .zero, to: CGPoint(x: 100, y: 0), lineWidth: 4)
        #expect(head.tip == CGPoint(x: 100, y: 0))
        // 4 wide makes a head 16 long, so its base sits at x = 84.
        #expect(head.shaftEnd == CGPoint(x: 84, y: 0))
        #expect(head.left.x == 84 && head.right.x == 84)
        #expect(head.left.y == -head.right.y)
        #expect(abs(head.left.y) > 2)
    }

    @Test func aShortArrowGetsASmallerHead() {
        let head = ArrowGeometry.head(from: .zero, to: CGPoint(x: 10, y: 0), lineWidth: 8)
        #expect(head.shaftEnd.x == 3)   // 70% of the arrow at most
        let none = ArrowGeometry.head(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5), lineWidth: 8)
        #expect(none.left == none.tip && none.right == none.tip)
    }

    @Test func boundsIncludeTheStrokeAndTheArrowhead() {
        let line = Annotation(shape: .line(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 10)), lineWidth: 4)
        #expect(line.bounds == CGRect(x: 8, y: 8, width: 104, height: 4))
        let arrow = Annotation(shape: .arrow(from: CGPoint(x: 10, y: 50), to: CGPoint(x: 110, y: 50)), lineWidth: 4)
        #expect(arrow.bounds.height > line.bounds.height)
        let box = Annotation(shape: .rectangle(CGRect(x: 100, y: 100, width: -50, height: 20)), lineWidth: 2)
        #expect(box.bounds == CGRect(x: 49, y: 99, width: 52, height: 22))
        let text = Annotation(shape: .text(origin: CGPoint(x: 5, y: 6), string: "Hi", fontSize: 20, size: CGSize(width: 30, height: 24)), lineWidth: 2)
        #expect(text.bounds == CGRect(x: 5, y: 6, width: 30, height: 24))
    }

    @Test func linesAreHitNearThemAndNotFarAway() {
        let line = Annotation(shape: .line(from: .zero, to: CGPoint(x: 100, y: 100)), lineWidth: 4)
        #expect(line.contains(CGPoint(x: 50, y: 52), tolerance: 3))
        #expect(!line.contains(CGPoint(x: 50, y: 70), tolerance: 3))
        // Past the end of the line is a miss, even though it's on the same slope.
        #expect(!line.contains(CGPoint(x: 120, y: 120), tolerance: 3))
    }

    @Test func outlinesAreHitOnTheLineNotInTheMiddle() {
        let rect = Annotation(shape: .rectangle(CGRect(x: 0, y: 0, width: 200, height: 100)), lineWidth: 4)
        #expect(rect.contains(CGPoint(x: 100, y: 1), tolerance: 3))
        #expect(rect.contains(CGPoint(x: 199, y: 50), tolerance: 3))
        #expect(!rect.contains(CGPoint(x: 100, y: 50), tolerance: 3))
        #expect(!rect.contains(CGPoint(x: 100, y: -20), tolerance: 3))

        let ellipse = Annotation(shape: .ellipse(CGRect(x: 0, y: 0, width: 200, height: 100)), lineWidth: 4)
        #expect(ellipse.contains(CGPoint(x: 100, y: 0), tolerance: 3))
        #expect(ellipse.contains(CGPoint(x: 0, y: 50), tolerance: 3))
        #expect(!ellipse.contains(CGPoint(x: 100, y: 50), tolerance: 3))
        // The corner of its box is well outside the curve.
        #expect(!ellipse.contains(CGPoint(x: 2, y: 2), tolerance: 3))

        // Too small to have a middle: anywhere on it counts.
        let dot = Annotation(shape: .ellipse(CGRect(x: 0, y: 0, width: 6, height: 6)), lineWidth: 4)
        #expect(dot.contains(CGPoint(x: 3, y: 3), tolerance: 3))
    }

    @Test func arrowsPenStrokesAndTextAreHit() {
        let arrow = Annotation(shape: .arrow(from: .zero, to: CGPoint(x: 100, y: 0)), lineWidth: 4)
        #expect(arrow.contains(CGPoint(x: 40, y: 2), tolerance: 2))
        // Inside the head, further from the shaft than the line's own reach.
        #expect(arrow.contains(CGPoint(x: 86, y: 6), tolerance: 0))
        #expect(!arrow.contains(CGPoint(x: 40, y: 30), tolerance: 2))

        let pen = Annotation(shape: .pen([.zero, CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50)]), lineWidth: 4)
        #expect(pen.contains(CGPoint(x: 51, y: 30), tolerance: 2))
        #expect(!pen.contains(CGPoint(x: 20, y: 30), tolerance: 2))
        #expect(Annotation(shape: .pen([CGPoint(x: 5, y: 5)]), lineWidth: 4).contains(CGPoint(x: 6, y: 5), tolerance: 1))
        #expect(!Annotation(shape: .pen([]), lineWidth: 4).contains(.zero, tolerance: 10))

        let text = Annotation(shape: .text(origin: CGPoint(x: 10, y: 10), string: "Hi", fontSize: 20, size: CGSize(width: 40, height: 24)), lineWidth: 2)
        #expect(text.contains(CGPoint(x: 30, y: 20), tolerance: 0))
        #expect(!text.contains(CGPoint(x: 80, y: 20), tolerance: 2))
    }

    @Test func movingShiftsEveryPointAndKeepsTheIdentity() {
        let d = CGVector(dx: 10, dy: -5)
        let pen = Annotation(shape: .pen([.zero, CGPoint(x: 5, y: 5)]), color: .blue, lineWidth: 3)
        let moved = pen.moved(by: d)
        #expect(moved.id == pen.id)
        #expect(moved.color == .blue)
        #expect(moved.shape == .pen([CGPoint(x: 10, y: -5), CGPoint(x: 15, y: 0)]))
        let arrow = Annotation(shape: .arrow(from: .zero, to: CGPoint(x: 1, y: 1)), lineWidth: 3).moved(by: d)
        #expect(arrow.shape == .arrow(from: CGPoint(x: 10, y: -5), to: CGPoint(x: 11, y: -4)))
        let text = Annotation(shape: .text(origin: .zero, string: "a", fontSize: 12, size: CGSize(width: 8, height: 14)), lineWidth: 3).moved(by: d)
        #expect(text.shape == .text(origin: CGPoint(x: 10, y: -5), string: "a", fontSize: 12, size: CGSize(width: 8, height: 14)))
        let ellipse = Annotation(shape: .ellipse(CGRect(x: 0, y: 0, width: 4, height: 4)), lineWidth: 3).moved(by: d)
        #expect(ellipse.shape == .ellipse(CGRect(x: 10, y: -5, width: 4, height: 4)))
    }

    @Test func shiftSnapsLinesToCompassPointsAndBoxesToSquares() {
        let snapped = AnnotationGeometry.snappedToCompass(from: .zero, to: CGPoint(x: 100, y: 8))
        #expect(abs(snapped.y) < 0.001)
        #expect(abs(snapped.x - hypot(100, 8)) < 0.001)
        let diagonal = AnnotationGeometry.snappedToCompass(from: .zero, to: CGPoint(x: 50, y: 60))
        #expect(abs(diagonal.x - diagonal.y) < 0.001)

        #expect(AnnotationGeometry.box(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: 30), square: false)
                == CGRect(x: 10, y: 10, width: 40, height: 20))
        // Dragged up and to the left, squared on the longer side.
        #expect(AnnotationGeometry.box(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 60, y: 90), square: true)
                == CGRect(x: 60, y: 60, width: 40, height: 40))
    }
}

@Suite struct AnnotationDocumentTests {
    func line(_ x: CGFloat) -> Annotation {
        Annotation(shape: .line(from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: 100)), lineWidth: 4)
    }

    @Test func undoAndRedoStepThroughTheList() {
        var doc = AnnotationDocument()
        #expect(!doc.canUndo && !doc.canRedo && doc.isEmpty)
        let a = line(10), b = line(50)
        doc.add(a)
        doc.add(b)
        doc.remove(a.id)
        #expect(doc.annotations == [b])
        doc.undo()
        #expect(doc.annotations == [a, b])
        doc.undo()
        #expect(doc.annotations == [a])
        doc.redo()
        doc.redo()
        #expect(doc.annotations == [b])
        #expect(!doc.canRedo)
        doc.undo(); doc.undo(); doc.undo()
        #expect(doc.isEmpty && !doc.canUndo)
        // Nothing left to undo: no change, no crash.
        doc.undo()
        #expect(doc.isEmpty)
    }

    @Test func aNewChangeForgetsWhatWasUndone() {
        var doc = AnnotationDocument()
        doc.add(line(10))
        doc.undo()
        #expect(doc.canRedo)
        doc.add(line(20))
        #expect(!doc.canRedo)
    }

    @Test func aMoveIsOneUndoStepAndNoChangeIsNone() {
        var doc = AnnotationDocument()
        let a = line(10)
        doc.add(a)
        doc.replace(a)                                  // identical: not a step
        doc.replace(line(99))                           // not in the list: ignored
        doc.remove(UUID())                              // not in the list: ignored
        doc.replace(a.moved(by: CGVector(dx: 30, dy: 0)))
        #expect(doc.annotations.first?.shape == .line(from: CGPoint(x: 40, y: 0), to: CGPoint(x: 40, y: 100)))
        doc.undo()
        #expect(doc.annotations == [a])
        doc.undo()
        #expect(doc.isEmpty && !doc.canUndo)
    }

    @Test func aClickPicksTheMarkOnTop() {
        var doc = AnnotationDocument()
        let under = line(10)
        let over = Annotation(shape: .line(from: CGPoint(x: 0, y: 50), to: CGPoint(x: 100, y: 50)), lineWidth: 4)
        doc.add(under)
        doc.add(over)
        #expect(doc.annotation(at: CGPoint(x: 10, y: 50), tolerance: 2)?.id == over.id)
        #expect(doc.annotation(at: CGPoint(x: 10, y: 90), tolerance: 2)?.id == under.id)
        #expect(doc.annotation(at: CGPoint(x: 70, y: 90), tolerance: 2) == nil)
        #expect(doc.annotation(under.id) == under)
        #expect(doc.annotation(nil) == nil)
    }
}

@Suite struct CaptureFateTests {
    @Test func closingAnUntouchedCaptureSavesItOnce() {
        var fate = CaptureFate.untouched
        #expect(fate.onClose == .saveToDownloads)
        #expect(fate.close() == .saveToDownloads)
        #expect(fate == .exported)
        // Quit saves, then the window closes: the second close writes nothing.
        #expect(fate.close() == .nothing)
    }

    @Test func anExportedCaptureIsNotSavedAgain() {
        var fate = CaptureFate.exported
        #expect(fate.close() == .nothing)
        #expect(fate == .exported)
    }

    @Test func aTrashedCaptureIsNeverWritten() {
        var fate = CaptureFate.trashed
        #expect(fate.close() == .nothing)
        #expect(fate.close() == .nothing)
        #expect(fate == .trashed)
    }
}
