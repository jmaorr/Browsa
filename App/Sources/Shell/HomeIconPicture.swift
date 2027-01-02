import SwiftUI
import BrowserCore

/// A Home Screen icon's art: the orb on its plate, square and right to the edges. iOS rounds it and lights its edge.
/// tools/make-ios-icons.sh draws the real icons with this, so the pictures in Settings can't differ from them.
struct HomeIconPicture: View {
    let design: AppIconDesign
    let isDark: Bool

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            LinearGradient(colors: design.plate(dark: isDark, deeper: false).map { Color($0) }, startPoint: .top, endPoint: .bottom)
                .overlay {
                    OrbPicture(design: design)
                        // As big as the orb in the standard icon.
                        .frame(width: side * 0.74, height: side * 0.74)
                        .shadow(color: .black.opacity(isDark ? 0.5 : 0.28), radius: side * 0.022, y: side * 0.017)
                }
        }
    }
}
