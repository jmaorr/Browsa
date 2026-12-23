import SwiftUI
import Observation
import BrowserCore
import BrowserEngine

/// The state behind the Developer panel: what it last read from the page, and the section showing.
/// One per window, so two windows can inspect different pages at once.
@MainActor @Observable
final class DeveloperUI {
    enum Section: String, CaseIterable, Identifiable {
        case seo = "SEO"
        case design = "Design"
        case inspector = "Inspect"
        case media = "Media"
        case responsive = "Responsive"

        var id: String { rawValue }
        var title: String {
            switch self {
            case .seo: String(localized: "SEO")
            case .design: String(localized: "Design")
            case .inspector: String(localized: "Inspect")
            case .media: String(localized: "Media")
            case .responsive: String(localized: "Sizes")
            }
        }
        var symbol: String {
            switch self {
            case .seo: "magnifyingglass"
            case .design: "paintbrush.pointed"
            case .inspector: "cursorarrow.rays"
            case .media: "photo.stack"
            case .responsive: "macbook.and.iphone"
            }
        }
    }

    var section: Section = {
        // Allow overriding the initial section via UserDefaults (used by SpikeBrowsa control channel).
        if let saved = UserDefaults.standard.string(forKey: "developerPanelSection"),
           let section = Section(rawValue: saved) {
            return section
        }
        return .seo
    }()

    // MARK: SEO state

    var metadata: SEOMetadata?
    var headings: [SEOHeading] = []
    var headingAnalysis: SEOHeadingAnalysis?
    var linkSummary: SEOLinkSummary?
    var links: [SEOLink] = []
    var images: [SEOImage] = []
    var hreflang: SEOHreflang?
    var structuredData: SEOStructuredData?

    // MARK: Design state

    var colors: [DesignColor] = []
    var fonts: [DesignFont] = []
    var assets: [DesignAsset] = []
    var tokens: [DesignToken] = []
    var webfonts: DesignWebfonts?
    var spacing: DesignSpacing?

    // MARK: Inspector state

    var hoverInspectorActive = false
    var inspectedElement: InspectedElement?
    var overrides: [CSSOverride] = []
    var pinnedSelector: String?
    /// DOM tree for the navigator panel.
    var domTree: DOMNode?
    /// CSS rules matching the inspected element.
    var matchedRules: [MatchedRule] = []
    /// Which rules are collapsed (their properties hidden).
    var collapsedRules: Set<String> = []

    // MARK: Media state

    var mediaItems: [MediaItem] = []
    var selectedMediaIDs: Set<String> = []
    var lightboxItem: MediaItem?

    // MARK: Responsive state

    var selectedPreset: DevicePreset?
    var customViewports: [CustomViewport] = []
    var responsiveActive = false

    // MARK: Broken link checker

    let linkChecker = BrokenLinkChecker()
    var showLinkChecker = false

    // MARK: Color picker state

    var pickedColors: [PickedColor] = []
    var pickerFormat: ColorFormat = .hex
    var isPicking = false

    enum ColorFormat: String, CaseIterable {
        case hex = "HEX"
        case rgb = "RGB"
        case hsl = "HSL"
        case oklch = "OKLCH"
    }

    // MARK: Shared state

    /// Set while a read is in flight.
    var isLoading = false
    /// The last error, shown as a toast-style note in the panel.
    var error: String?
    /// The URL the data was read from, so a navigation can clear stale results.
    var readURL: URL?

    /// Which SEO subsection is expanded.
    var seoExpanded: Set<String> = []
    /// Which Design subsection is expanded.
    var designExpanded: Set<String> = {
        // Allow overriding via UserDefaults (used by SpikeBrowsa control channel).
        if let saved = UserDefaults.standard.stringArray(forKey: "developerPanelDesignExpanded") {
            return Set(saved)
        }
        return ["colors"]
    }()

    /// Contrast checker state.
    var contrastForeground = "#000000"
    var contrastBackground = "#FFFFFF"

    func clear() {
        metadata = nil
        headings = []
        headingAnalysis = nil
        linkSummary = nil
        links = []
        images = []
        hreflang = nil
        structuredData = nil
        colors = []
        fonts = []
        assets = []
        tokens = []
        webfonts = nil
        spacing = nil
        inspectedElement = nil
        overrides = []
        pinnedSelector = nil
        domTree = nil
        matchedRules = []
        collapsedRules = []
        mediaItems = []
        selectedMediaIDs = []
        lightboxItem = nil
        readURL = nil
        error = nil
        linkChecker.cancel()
        showLinkChecker = false
    }
}
