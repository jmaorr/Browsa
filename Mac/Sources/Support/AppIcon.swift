import AppKit
import OSLog
import SwiftUI
import BrowserCore

extension AppIconDesign {
    /// The ones to choose from, before making your own.
    static let readyMade: [AppIconDesign] = [
        AppIconDesign(shape: "breaker", color: .rgb(0xFF57A2), highlights: 0.4),
        AppIconDesign(shape: "feather", color: .rgb(0x0A84FF), highlights: -0.4),
        AppIconDesign(shape: "canopy", color: .gold),
        AppIconDesign(shape: "ribbon", color: .rgb(0x8E4DFF), highlights: 0.4),
        AppIconDesign(shape: "archway", color: .rgb(0x1FA95B), highlights: -0.4),
        AppIconDesign(shape: "sunrise", color: .flame),
        AppIconDesign(shape: "sail", color: .rgb(0x12A5B5), highlights: -0.5),
        AppIconDesign(shape: "hammock", color: .rgb(0xE5352B), highlights: 0.3),
        AppIconDesign(shape: "shoreline", color: .rgb(0xF07A1A), highlights: 0.3),
        AppIconDesign(shape: "crescent", color: .rgb(0x5B5BF0), highlights: 0.9),
        AppIconDesign(shape: "eclipse", color: .rgb(0x7C818C)),
    ]
}

/// Which app icon is picked. Puts it in the Dock and the app switcher while Browsa is open; the Dock plug-in
/// (`BrowsaDockTile`) does it while Browsa is closed.
@MainActor @Observable
final class AppIconSwitcher {
    static let shared = AppIconSwitcher()
    @ObservationIgnored private let log = Logger(subsystem: "com.orriginal.browsa.dock-icon", category: "app")
    @ObservationIgnored private let store = DockIconStore(appID: Bundle.main.bundleIdentifier ?? "com.orriginal.browsa")
    @ObservationIgnored private var observer: SystemIconStyleObserver?
    private static let madeKey = "appIconsMade"
    private static let mostMade = 12

    /// Nil for the standard icon.
    private(set) var current: AppIconDesign?
    /// The ones made here, newest first.
    private(set) var made: [AppIconDesign]
    /// How macOS is showing icons now.
    private(set) var systemStyle = SystemIconStyle.current

    private init() {
        // One at a time, so a shape from a newer Browsa doesn't lose the rest.
        made = (UserDefaults.standard.stringArray(forKey: Self.madeKey) ?? []).compactMap(Self.design)
        current = store.name.flatMap(Self.design)
    }

    /// The pictures are kept, so they'd miss an update that draws them better, or a macOS that shapes icons differently.
    private var drawnBy: String {
        "\(Bundle.main.infoDictionary?["CFBundleVersion"] ?? "") on macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
    }

    func start() {
        observer = SystemIconStyleObserver { [weak self] in self?.show() }
        if let current, store.drawnBy != drawnBy {
            use(current)
        } else {
            // One this version can't draw: the Dock would show it only while Browsa is closed.
            if current == nil, store.name != nil { store.clear() }
            show()
        }
    }

    /// Nil goes back to the standard icon.
    func use(_ design: AppIconDesign?) {
        if let design {
            guard let light = png(design, dark: false), let dark = png(design, dark: true) else { return }
            store.save(name: Self.text(design), light: light, dark: dark, drawnBy: drawnBy)
            if !AppIconDesign.readyMade.contains(design), !made.contains(design) {
                made = Array(([design] + made).prefix(Self.mostMade))
                saveMade()
            }
        } else {
            store.clear()
        }
        current = design
        show()
    }

    /// Takes one you made off the list. If it's the icon now, it stays the icon.
    func forget(_ design: AppIconDesign) {
        made.removeAll { $0 == design }
        saveMade()
    }

    private func show() {
        systemStyle = .current
        let picture = systemStyle == .drawnBySystem || current == nil ? nil : store.picture(dark: systemStyle == .dark)
        NSApp.applicationIconImage = picture
        log.notice("app shows \(picture == nil ? "the standard icon" : "the picked icon", privacy: .public), \(String(describing: self.systemStyle), privacy: .public)")
    }

    private func png(_ design: AppIconDesign, dark: Bool) -> Data? {
        AppIconPicture(design: design, isDark: dark).image(side: 512).flatMap {
            NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
        }
    }

    private func saveMade() { UserDefaults.standard.set(made.map(Self.text), forKey: Self.madeKey) }

    private static func text(_ design: AppIconDesign) -> String {
        (try? JSONEncoder().encode(design)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func design(_ text: String) -> AppIconDesign? {
        (try? JSONDecoder().decode(AppIconDesign.self, from: Data(text.utf8))).flatMap { $0.orb == nil ? nil : $0 }
    }
}
