import SwiftUI
import BrowserCore

/// A design as a whole app icon, drawn in a 1024-point square with the margin and shadow macOS gives icons.
struct AppIconPicture: View {
    let design: AppIconDesign
    let isDark: Bool
    var deeper = AppIconPicture.isDeeper
    var edge: AppIconEdge?

    /// macOS 27's dark icons have a deeper plate.
    static var isDeeper: Bool { if #available(macOS 27, *) { true } else { false } }

    var body: some View {
        AppIconPlate(colors: design.plate(dark: isDark, deeper: deeper).map(Color.init), edge: edge ?? .current(dark: isDark)) {
            OrbPicture(design: design)
                // As big as the orb in the standard icon.
                .frame(width: 609, height: 609)
                .shadow(color: .black.opacity(isDark ? 0.5 : 0.28), radius: 18, y: 14)
        }
    }

    /// `side` is in pixels.
    func image(side: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = side / 1024
        return renderer.cgImage
    }
}
