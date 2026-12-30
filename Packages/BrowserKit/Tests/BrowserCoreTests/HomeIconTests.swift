import Testing
@testable import BrowserCore

struct HomeIconTests {
    @Test func everyPatternComesInEveryColour() {
        #expect(HomeIcon.all.count == 40)
        #expect(Set(HomeIcon.all.map(\.name)).count == 40)
        #expect(HomeIcon.all.allSatisfy { $0.design.orb != nil && !$0.design.isCustomised })
    }

    /// iOS keeps the picked icon by name, so these can't change.
    @Test func namesStayTheSame() {
        #expect(HomeIcon(shape: "breaker", color: .blue).name == "Orb-breaker-blue")
        #expect(HomeIcon.shapes == ["breaker", "harbour", "switchback", "ridge"])
        #expect(AppIconColor.allCases.map(\.rawValue) == ["flame", "gold", "pink", "red", "orange", "green", "teal", "blue", "purple", "graphite"])
    }

    @Test func namesLeadBackToTheirIcon() {
        for icon in HomeIcon.all { #expect(HomeIcon(name: icon.name) == icon) }
        #expect(HomeIcon(name: "AppIcon") == nil)
        #expect(HomeIcon(name: "Orb-dune-blue") == nil)
    }

    @Test(arguments: AppIconColor.allCases) func swatchesStartFromTheColour(color: AppIconColor) {
        #expect(color.swatch.count >= 3)
        #expect(color.swatch.contains(HomeIcon(shape: "breaker", color: color).design.body))
    }
}
