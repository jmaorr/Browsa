import AppKit
import OSLog
import SwiftUI
import BrowserCore

/// An icon to use in place of the standard one: an orb in one run of colours.
struct AppIcon: Identifiable {
    let id: String
    let name: String
    /// Which orb it is, and the moment in its movement (see `emptyOrb`).
    let seed: SIMD4<Double>
    let turn: Double
    let ramp: [SpaceRGB]

    /// The three in the trial.
    static let all: [AppIcon] = [
        AppIcon(id: "pink-breaker", name: "Pink", seed: [-2.866982, 0.195388, 2.137608, 1.209655], turn: moment(28),
                ramp: OrbColors.ramp(from: hex(0xFF57A2))),
        AppIcon(id: "blue-feather", name: "Blue", seed: [-2.641121, 1.260270, 1.351168, -1.896651], turn: moment(2.7),
                ramp: OrbColors.ramp(from: hex(0x0A84FF), turn: -0.4)),
        // Metal: one hue from brown shadow to a near-white shine.
        AppIcon(id: "gold-canopy", name: "Gold", seed: [-0.417210, -2.082524, -1.183483, -2.977177], turn: moment(2.8),
                ramp: [0x120700, 0x3A1A02, 0x6B3703, 0xA86408, 0xDC9A10, 0xF6C52C, 0xFFDF6A, 0xFFF3C0, 0xFFFDF0, 0xFFE2A0, 0xE8A850].map(hex)),
    ]

    private static func moment(_ seconds: Double) -> Double { 2 * .pi * seconds / 48 }
    private static func hex(_ v: Int) -> SpaceRGB {
        SpaceRGB(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    /// The whole icon as a PNG, margin and shadow included. `edge` is for looking at another macOS's.
    @MainActor func png(dark: Bool, edge: AppIconEdge? = nil) -> Data? {
        let renderer = ImageRenderer(content: AppIconPicture(icon: self, isDark: dark, edge: edge ?? .current(dark: dark)))
        renderer.scale = 0.5
        guard let image = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

private struct AppIconPicture: View {
    let icon: AppIcon
    let isDark: Bool
    var edge: AppIconEdge

    var body: some View {
        // The standard icon's plate (App/Browsa.icon).
        let plate: [Color] = isDark ? [Color(.displayP3, red: 0.080, green: 0.051, blue: 0.010), Color(.displayP3, red: 0.044, green: 0.044, blue: 0.043)]
            : [Color(.displayP3, red: 0.916, green: 0.917, blue: 0.880), Color(.displayP3, red: 0.869, green: 0.839, blue: 0.808)]
        AppIconPlate(colors: plate, edge: edge) {
            // As big as the orb in the standard icon.
            Rectangle()
                .colorEffect(ShaderLibrary.emptyOrb(
                    .float2(310, 310), .float(304), .float(icon.turn), .float4(icon.seed.x, icon.seed.y, icon.seed.z, icon.seed.w),
                    .float2(0, 0), .float(0), .float(0), .float(1),
                    .floatArray(icon.ramp.flatMap { [Float($0.red), Float($0.green), Float($0.blue)] })))
                .frame(width: 620, height: 620)
                .shadow(color: .black.opacity(isDark ? 0.6 : 0.28), radius: 18, y: 14)
        }
    }
}

/// Puts the picked icon in the Dock and the app switcher while Browsa is open. The Dock plug-in (`BrowsaDockTile`)
/// does it while Browsa is closed.
@MainActor
final class AppIconSwitcher {
    static let shared = AppIconSwitcher()
    private static let log = Logger(subsystem: "com.orriginal.browsa.dock-icon", category: "app")
    private let store = DockIconStore(appID: Bundle.main.bundleIdentifier ?? "com.orriginal.browsa")
    private var observer: SystemIconStyleObserver?

    var current: String? { store.name }

    /// The pictures are kept, so they'd miss an update that draws them better, or a macOS that shapes icons differently.
    private var drawnBy: String {
        "\(Bundle.main.infoDictionary?["CFBundleVersion"] ?? "") on macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    }

    func start() {
        observer = SystemIconStyleObserver { [weak self] in self?.show() }
        if let name = store.name, store.drawnBy != drawnBy, let icon = AppIcon.all.first(where: { $0.id == name }) {
            use(icon)
        } else {
            show()
        }
        #if DEBUG
        // So the trial can be driven from a script: the object is an icon's ID, or "standard".
        DistributedNotificationCenter.default().addObserver(forName: .init("com.orriginal.browsa.dev.pick-icon"), object: nil, queue: .main) { note in
            let id = note.object as? String
            MainActor.assumeIsolated { AppIconSwitcher.shared.use(AppIcon.all.first { $0.id == id }) }
        }
        #endif
    }

    /// Nil goes back to the standard icon.
    func use(_ icon: AppIcon?) {
        if let icon {
            guard let light = icon.png(dark: false), let dark = icon.png(dark: true) else { return }
            store.save(name: icon.id, light: light, dark: dark, drawnBy: drawnBy)
            Self.log.notice("saved \(icon.id, privacy: .public): \(light.count + dark.count) bytes")
        } else {
            store.clear()
        }
        show()
    }

    private func show() {
        let style = SystemIconStyle.current
        let picture = style == .drawnBySystem || store.name == nil ? nil : store.picture(dark: style == .dark)
        NSApp.applicationIconImage = picture
        Self.log.notice("app shows \(picture == nil ? "standard" : self.store.name ?? "", privacy: .public), \(String(describing: style), privacy: .public)")
    }
}
