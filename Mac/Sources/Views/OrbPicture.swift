import SwiftUI
import BrowserCore

// Shared with the iPhone and iPad app, and with tools/make-ios-icons.sh, along with EmptyOrb.metal.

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
