import Foundation
import Testing
@testable import BrowserCore

@Suite struct PageZoomTests {
    @Test func stepsUpAndDownAndBackToActualSize() {
        #expect(PageZoom.step(from: 1, .bigger) == 1.1)
        #expect(PageZoom.step(from: 1, .smaller) == 0.9)
        #expect(PageZoom.step(from: 2.5, .actualSize) == 1)
    }

    @Test func stopsAtTheEnds() {
        #expect(PageZoom.step(from: 3, .bigger) == 3)
        #expect(PageZoom.step(from: 0.5, .smaller) == 0.5)
        #expect(!PageZoom.canStep(from: 3, .bigger))
        #expect(!PageZoom.canStep(from: 0.5, .smaller))
        #expect(!PageZoom.canStep(from: 1, .actualSize))
        #expect(PageZoom.canStep(from: 1, .bigger))
    }

    @Test func aSizeBetweenStepsGoesToTheNextOne() {
        #expect(PageZoom.step(from: 1.2, .bigger) == 1.25)
        #expect(PageZoom.step(from: 1.2, .smaller) == 1.1)
    }

    @Test func actualSizeIsForgottenRatherThanSaved() {
        var sites: [String: Double] = [:]
        PageZoom.remember(1.25, for: "example.com", in: &sites)
        #expect(sites == ["example.com": 1.25])
        #expect(PageZoom.saved(for: "example.com", in: sites) == 1.25)
        #expect(PageZoom.saved(for: "other.com", in: sites) == 1)
        PageZoom.remember(1, for: "example.com", in: &sites)
        #expect(sites.isEmpty)
    }

    @Test func percentages() {
        #expect(PageZoom.percent(0.67) == "67%")
        #expect(PageZoom.percent(1.1) == "110%")
    }
}
