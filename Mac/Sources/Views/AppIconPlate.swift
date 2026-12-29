import SwiftUI

/// The rounded plate macOS puts behind an app icon, for icons Browsa draws itself, so they sit in the Dock like the
/// rest. macOS only does this for an app's own icon, and has no way to ask for it, so these numbers were measured:
/// the outline and shadow from icons macOS 26 drew (they're the same for every app), and the light around the edge
/// from those and from Icon Composer's `ictool`, which draws both macOS 26's and 27's.
///
/// Drawn in a 1024-point square, of which the plate takes 824.
struct AppIconPlate<Content: View>: View {
    var colors: [Color]
    var edge: AppIconEdge
    @ViewBuilder var content: Content

    private let shape = RoundedRectangle(cornerRadius: 214.5, style: .continuous)

    var body: some View {
        LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
            .overlay {
                ForEach(edge.bands.indices, id: \.self) { band(edge.bands[$0]) }
            }
            // Everything under here runs past the outline and is cut once, so no layer leaves a line of its own.
            .clipShape(shape)
            .compositingGroup()
            .shadow(color: .black.opacity(0.24), radius: 15, y: 8)
            .overlay { content }
            .frame(width: 824, height: 824)
            .frame(width: 1024, height: 1024)
    }

    /// Strongest at the edge and gone at `width`: the outline drawn smaller and smaller, each a little darker, as a
    /// mask over the light.
    private func band(_ band: AppIconEdge.Band) -> some View {
        band.gradient
            .mask {
                ZStack {
                    Color.white
                    ForEach(1...Int(band.width), id: \.self) { inset in
                        shape.inset(by: Double(inset)).fill(Color(white: 1 - Double(inset) / band.width))
                    }
                }
                .compositingGroup()
                .luminanceToAlpha()
            }
            .blendMode(band.isLight ? .plusLighter : .normal)
    }
}

/// The light around an icon's edge.
struct AppIconEdge {
    struct Band {
        var width: Double
        var isLight = true
        /// How strong it is, from 0 to 1, going clockwise from the right: right, bottom right, bottom, and so on.
        var strengths: [Double]

        var gradient: AngularGradient {
            let color: Color = isLight ? .white : .black
            let stops = (0...8).flatMap { i -> [Gradient.Stop] in
                let place = Double(i) / 8, stop = color.opacity(strengths[i % 8])
                // The straight sides are even along their length; the light turns with the corners.
                guard i % 2 == 0 else { return [.init(color: stop, location: place)] }
                return [place - 0.045, place + 0.045].filter { (0...1).contains($0) }.map { .init(color: stop, location: $0) }
            }
            return AngularGradient(stops: stops, center: .center)
        }
    }

    var bands: [Band]

    static func current(dark: Bool) -> AppIconEdge {
        if #available(macOS 27, *) { return dark ? dark27 : light27 }
        return dark ? dark26 : light26
    }

    /// macOS 26 lights icons from the top left, with some coming back at the bottom right.
    static let light26 = AppIconEdge(bands: [Band(width: 18, strengths: [0.11, 0.145, 0.095, 0.07, 0.13, 0.17, 0.155, 0.07])])
    static let dark26 = AppIconEdge(bands: [Band(width: 18, strengths: [0.17, 0.29, 0.105, 0.045, 0.30, 0.42, 0.35, 0.045])])

    /// macOS 27 lights them from above and below: a fine bright line with a soft glow inside it, and shade at the sides.
    static let light27 = AppIconEdge(bands: [
        Band(width: 9, strengths: [0, 0.13, 0.32, 0.13, 0, 0.13, 0.40, 0.13]),
        Band(width: 26, strengths: [0, 0.04, 0.05, 0.04, 0, 0.06, 0.09, 0.06]),
        Band(width: 8, isLight: false, strengths: [0.10, 0, 0, 0, 0.10, 0, 0, 0]),
    ])
    static let dark27 = AppIconEdge(bands: [
        Band(width: 9, strengths: [0, 0.11, 0.34, 0.11, 0, 0.13, 0.46, 0.13]),
        Band(width: 26, strengths: [0, 0.04, 0.05, 0.04, 0, 0.06, 0.09, 0.06]),
        Band(width: 8, isLight: false, strengths: [1, 0, 0, 0, 1, 0, 0, 0]),
    ])
}
