import Foundation

// MARK: - Enhanced SEO Models

/// hreflang alternate links.
struct SEOHreflang: Decodable {
    let alternates: [HreflangAlternate]
    let hasXDefault: Bool
    let count: Int
}

struct HreflangAlternate: Decodable, Identifiable {
    let hreflang: String
    let href: String
    var id: String { hreflang + href }
}

/// JSON-LD structured data block.
struct SEOStructuredData: Decodable {
    let jsonld: [JSONLDBlock]
    let microdataCount: Int
}

struct JSONLDBlock: Decodable, Identifiable {
    let index: Int
    let valid: Bool
    let error: String?
    let types: [String]
    let raw: String
    var id: String { "\(index)" }
}

/// Heading structure analysis.
struct SEOHeadingAnalysis: Decodable {
    let h1Count: Int
    let h1Texts: [String]
    let hasMissingH1: Bool
    let hasDuplicateH1: Bool
    let skippedLevels: [HeadingSkip]
    let totalHeadings: Int
}

struct HeadingSkip: Decodable {
    let from: Int
    let to: Int
    let at: Int
}

// MARK: - Design Token Models

/// A CSS custom property found on the page.
struct DesignToken: Decodable, Identifiable {
    let name: String
    let value: String
    let sources: [String]
    let count: Int
    var id: String { name }
}

/// A @font-face rule and its load status.
struct DesignWebfont: Decodable, Identifiable {
    let family: String
    let weight: String
    let style: String
    let src: String
    let loaded: Bool?
    var id: String { family + weight + style }
}

struct DesignWebfonts: Decodable {
    let fontFaces: [DesignWebfont]
    let documentFonts: [DocumentFont]
}

struct DocumentFont: Decodable, Identifiable {
    let family: String
    let weight: String
    let style: String
    let status: String
    var id: String { family + weight + style + status }
}

/// Spacing values used across the page.
struct DesignSpacing: Decodable {
    let margins: [SpacingValue]
    let paddings: [SpacingValue]
    let gaps: [SpacingValue]
}

struct SpacingValue: Decodable, Identifiable {
    let value: String
    let count: Int
    /// Example selectors showing where this value is used (up to 3).
    let examples: [String]?
    var id: String { value }
}

// MARK: - CSS Inspector Models

/// The box model and computed layout of a hovered/selected element.
struct InspectedElement: Decodable, Identifiable {
    let selector: String
    let tag: String
    let rect: ElementRect
    let box: BoxModel
    let display: String
    let position: String
    let zIndex: String
    let flexDirection: String?
    let gridTemplateColumns: String?
    /// Computed colors by role (text, background, borderTop, etc).
    let colors: [String: String]?
    /// Computed typography.
    let font: InspectedFont?
    /// The element's own HTML attributes (excluding style).
    let attributes: [String: String]?
    var id: String { selector }
}

struct ElementRect: Decodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct BoxModel: Decodable {
    let margin: [String]
    let border: [String]
    let padding: [String]
    let content: [Double]
}

/// Computed typography of an inspected element.
struct InspectedFont: Decodable {
    let family: String
    let size: String
    let weight: String
    let style: String
    let lineHeight: String
    let letterSpacing: String
    let textAlign: String
    let textTransform: String
}

/// A node in the DOM tree navigator.
struct DOMNode: Decodable, Identifiable {
    let tag: String
    let elementID: String?
    let classes: [String]
    let selector: String
    let childCount: Int
    let children: [DOMNode]?
    var id: String { selector + tag }

    enum CodingKeys: String, CodingKey {
        case tag, classes, selector, childCount, children
        case elementID = "id"
    }
}

/// A CSS rule from a stylesheet that matches the inspected element.
struct MatchedRule: Decodable, Identifiable {
    let selector: String
    let fullSelector: String
    let properties: [String: String]
    let source: String
    let media: String?
    var id: String { fullSelector + source }
}

/// A live CSS override applied to the page.
struct CSSOverride: Identifiable, Equatable {
    let id = UUID()
    let selector: String
    let property: String
    var value: String
    var isEnabled: Bool = true
}

// MARK: - Media Gallery Models

/// A media item for the gallery, with preview and export info.
struct MediaItem: Decodable, Identifiable {
    let url: String
    let kind: String       // "image", "svg", "video", "canvas", "background", "icon"
    let width: Int?
    let height: Int?
    let naturalWidth: Int?
    let naturalHeight: Int?
    let format: String?    // "png", "jpg", "svg", "webp", "gif", "mp4", etc.
    let size: Int?         // Estimated file size in bytes
    let selector: String?  // CSS selector to find this element on the page
    let alt: String?

    var id: String { url }

    var displaySize: String {
        if let w = width, let h = height { return "\(w)×\(h)" }
        if let w = naturalWidth, let h = naturalHeight { return "\(w)×\(h) natural" }
        return ""
    }

    /// The picture's own size, or how large it's shown when that isn't known.
    var pixels: String {
        if let w = naturalWidth, let h = naturalHeight, w > 0 { return "\(w) × \(h)" }
        if let w = width, let h = height, w > 0 { return "\(w) × \(h)" }
        return ""
    }

    var displayFileSize: String? {
        guard let size else { return nil }
        if size < 1024 { return "\(size) B" }
        if size < 1024 * 1024 { return String(format: "%.1f KB", Double(size) / 1024) }
        return String(format: "%.1f MB", Double(size) / (1024 * 1024))
    }

    /// Natural vs rendered ratio, e.g. "2×" if natural is twice the rendered size.
    var scaleRatio: String? {
        guard let nw = naturalWidth, let w = width, w > 0 else { return nil }
        let ratio = Double(nw) / Double(w)
        if abs(ratio - 1.0) < 0.01 { return nil }
        return String(format: "%.1f×", ratio)
    }

    var formatBadge: String {
        if let format {
            // Truncate very long format strings (CDN transformation artifacts).
            let cleaned = format.uppercased()
            return cleaned.count > 6 ? String(cleaned.prefix(6)) : cleaned
        }
        // Infer from URL extension.
        if let ext = URL(string: url)?.pathExtension, !ext.isEmpty, ext.count <= 5 {
            return ext.uppercased()
        }
        return kind.uppercased()
    }
}

// MARK: - Responsive Viewer Models

/// A device preset for the responsive viewer.
struct DevicePreset: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    let dpr: Double
    let userAgent: String?
    let category: Category

    enum Category: String, CaseIterable {
        case mobile = "Mobile"
        case tablet = "Tablet"
        case desktop = "Desktop"
    }

    static let presets: [DevicePreset] = [
        // MARK: Mobile — Apple
        DevicePreset(id: "iphone-18-pro-max", name: "iPhone 18 Pro Max", width: 460, height: 1000, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "iphone-18-pro", name: "iPhone 18 Pro", width: 420, height: 912, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "iphone-17e", name: "iPhone 17e", width: 400, height: 860, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "iphone-se", name: "iPhone SE", width: 375, height: 667, dpr: 2, userAgent: nil, category: .mobile),

        // MARK: Mobile — Google Pixel
        DevicePreset(id: "pixel-11-pro-xl", name: "Pixel 11 Pro XL", width: 480, height: 1020, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "pixel-11-pro", name: "Pixel 11 Pro", width: 450, height: 960, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "pixel-11", name: "Pixel 11", width: 420, height: 930, dpr: 2.625, userAgent: nil, category: .mobile),

        // MARK: Mobile — Samsung Galaxy
        DevicePreset(id: "galaxy-z-fold-7", name: "Galaxy Z Fold 7", width: 880, height: 920, dpr: 2.75, userAgent: nil, category: .mobile),
        DevicePreset(id: "galaxy-s26-ultra", name: "Galaxy S26 Ultra", width: 420, height: 900, dpr: 3, userAgent: nil, category: .mobile),
        DevicePreset(id: "galaxy-s26-plus", name: "Galaxy S26+", width: 400, height: 860, dpr: 3, userAgent: nil, category: .mobile),

        // MARK: Tablet
        DevicePreset(id: "ipad-mini", name: "iPad Mini", width: 744, height: 1133, dpr: 2, userAgent: nil, category: .tablet),
        DevicePreset(id: "ipad-air", name: "iPad Air", width: 820, height: 1180, dpr: 2, userAgent: nil, category: .tablet),
        DevicePreset(id: "ipad-pro-11", name: "iPad Pro 11\"", width: 834, height: 1194, dpr: 2, userAgent: nil, category: .tablet),
        DevicePreset(id: "ipad-pro-13", name: "iPad Pro 13\"", width: 1024, height: 1366, dpr: 2, userAgent: nil, category: .tablet),

        // MARK: Desktop
        DevicePreset(id: "laptop-sm", name: "Laptop (Small)", width: 1280, height: 800, dpr: 2, userAgent: nil, category: .desktop),
        DevicePreset(id: "laptop-md", name: "Laptop (Medium)", width: 1440, height: 900, dpr: 2, userAgent: nil, category: .desktop),
        DevicePreset(id: "desktop-hd", name: "Desktop (HD)", width: 1920, height: 1080, dpr: 1, userAgent: nil, category: .desktop),
        DevicePreset(id: "desktop-4k", name: "Desktop (4K)", width: 2560, height: 1440, dpr: 1, userAgent: nil, category: .desktop),
    ]
}

/// A custom viewport configuration.
struct CustomViewport: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var width: Int
    var height: Int
    var dpr: Double
    var orientation: Orientation

    enum Orientation: String, CaseIterable {
        case portrait = "Portrait"
        case landscape = "Landscape"
    }

    var effectiveWidth: Int { orientation == .portrait ? min(width, height) : max(width, height) }
    var effectiveHeight: Int { orientation == .portrait ? max(width, height) : min(width, height) }
}

// MARK: - Color Picker Models

/// A color sampled by the eyedropper, with its source coordinates.
struct PickedColor: Identifiable, Equatable {
    let id = UUID()
    let color: DevColor
    let x: Int
    let y: Int
    let pickedAt: Date

    static func == (lhs: PickedColor, rhs: PickedColor) -> Bool {
        lhs.id == rhs.id
    }
}
