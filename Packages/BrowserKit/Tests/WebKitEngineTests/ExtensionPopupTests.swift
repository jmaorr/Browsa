#if os(macOS)
import AppKit
import Testing
@testable import WebKitEngine

@Suite struct ExtensionPopupTests {
    @MainActor @Test func largerPopupCannotCollapseOnALaterMeasurement() {
        guard #available(macOS 15.4, *) else { return }
        let declared = NSSize(width: 600, height: 430)
        let placeholder = ExtensionPopup.measuredSize(width: 360, height: 240, now: declared,
                                                      either: true, floor: declared)
        #expect(placeholder == declared)
        let minContent = ExtensionPopup.measuredSize(width: 356, height: 258, now: declared,
                                                     either: true, floor: declared)
        #expect(minContent == declared)
    }

    @MainActor @Test func smallPopupKeepsFollowingThePageEitherWay() {
        guard #available(macOS 15.4, *) else { return }
        let small = NSSize(width: 200, height: 100)
        let measured = ExtensionPopup.measuredSize(width: small.width, height: small.height,
                                                   now: ExtensionPopup.initialSize, either: true, floor: nil)
        #expect(measured == small)
        #expect(ExtensionPopup.updatedFloor(nil, applying: small) == nil)
        #expect(!ExtensionPopup.isLargerThanInitial(small))
    }

    @MainActor @Test func floorTracksOnlySizesAboveThePlaceholder() {
        guard #available(macOS 15.4, *) else { return }
        let declared = NSSize(width: 600, height: 430)
        #expect(ExtensionPopup.isLargerThanInitial(declared))
        let floor = ExtensionPopup.updatedFloor(nil, applying: declared)
        #expect(floor == declared)
        #expect(ExtensionPopup.updatedFloor(floor, applying: ExtensionPopup.initialSize) == declared)
        let larger = NSSize(width: 800, height: 500)
        #expect(ExtensionPopup.updatedFloor(floor, applying: larger) == larger)
    }
}
#endif
