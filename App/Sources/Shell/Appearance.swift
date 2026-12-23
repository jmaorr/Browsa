import SwiftUI

/// Browsa's own appearance: Automatic (follows the device), Light or Dark. Kept on this device, like the Mac's.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case automatic = "", light, dark

    static let key = "browsaAppearance"
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var style: UIUserInterfaceStyle {
        switch self {
        case .automatic: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Puts the chosen appearance on the whole window, so sheets, alerts and web pages follow it as well.
/// (`preferredColorScheme` can leave an open sheet, such as Settings, in the old one on going back to Automatic.)
struct WindowAppearance: UIViewRepresentable {
    let choice: AppearanceChoice

    func makeUIView(context: Context) -> AppearanceView {
        let view = AppearanceView()
        view.isUserInteractionEnabled = false
        view.style = choice.style
        return view
    }

    func updateUIView(_ view: AppearanceView, context: Context) {
        guard view.style != choice.style else { return }
        view.style = choice.style
        // After this update: it changes the colour scheme the views being updated read.
        Task { view.fadeToStyle() }
    }

    final class AppearanceView: UIView {
        var style: UIUserInterfaceStyle = .unspecified

        /// Before the window first draws, so it never starts out in the other appearance.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window, window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }

        func fadeToStyle() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            UIView.transition(with: window, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                window.overrideUserInterfaceStyle = self.style
            }
        }
    }
}
