import SwiftUI
import BrowserCore

extension Color {
    init(_ c: SpaceRGB) { self.init(.sRGB, red: c.red, green: c.green, blue: c.blue) }
}

/// A design's orb on its own, held still, filling the space it's given.
struct OrbPicture: View {
    let design: AppIconDesign

    var body: some View {
        if let orb = design.orb {
            let form = design.form
            let ramp = design.ramp.flatMap { [Float($0.red), Float($0.green), Float($0.blue)] }
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                Rectangle().colorEffect(ShaderLibrary.iconOrb(
                    .float2(proxy.size.width / 2, proxy.size.height / 2), .float(side / 2 - 0.5), .float(design.turn),
                    .float4(orb.seed[0], orb.seed[1], orb.seed[2], orb.seed[3]),
                    .float4(form[0], form[1], form[2], form[3]), .float4(form[4], form[5], form[6], form[7]), .floatArray(ramp)))
            }
        }
    }
}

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
