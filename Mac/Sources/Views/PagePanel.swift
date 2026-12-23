import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// The puzzle piece's panel: your extensions, and what you can do to this page, as tiles rather than rows of a
/// menu. Click an extension to run it; its pin keeps it in the address bar.
struct PagePanel: View {
    @Environment(Browser.self) private var browser
    let anchor: PopupAnchor
    let dismiss: () -> Void

    static let width: CGFloat = 316
    private static let spacing: CGFloat = 8
    private let columns = Array(repeating: GridItem(.flexible(), spacing: PagePanel.spacing), count: 4)

    private var library: Library { browser.library }
    private var tab: BrowserTab? { browser.currentTab }
    private var url: URL? {
        guard let u = tab?.url, u.scheme == "http" || u.scheme == "https" else { return nil }
        return u
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            section(String(localized: "Extensions")) {
                LazyVGrid(columns: columns, spacing: Self.spacing) {
                    ForEach(library.actionExtensions, id: \.id) { ext in
                        ExtensionTile(ext: ext, state: library.actionState(ext, for: browser.currentController?.page),
                                      pinned: library.isPinned(ext)) {
                            // Let the panel close first, so the extension's own popup opens at the button.
                            after { browser.runExtension(ext, anchor: anchor.view) }
                        } togglePin: {
                            withAnimation(Motion.snappy) { library.setPinned(ext, !library.isPinned(ext)) }
                        }
                    }
                    IconTile(help: String(localized: "Add or manage extensions")) {
                        after { browser.openLibrary(LibraryView.extensionsTarget) }
                    } icon: { Image(systemName: "plus").font(.system(size: 15, weight: .medium)) }
                }
            }
            if url != nil {
                section(String(localized: "Capture")) {
                    HStack(spacing: Self.spacing) {
                        ForEach(CaptureKind.allCases, id: \.self) { kind in
                            LabelTile(title: kind.title, shortcut: Shortcuts.shared.display(kind.shortcut)) {
                                after { kind.run(in: browser) }
                            } art: { CaptureGlyph(kind: kind).frame(width: 30, height: 24) }
                        }
                    }
                }
                section(String(localized: "This Page")) { pageTiles }
            }
        }
        .padding(14)
        .frame(width: Self.width)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// Closes the panel, then acts, so it's never in a picture and never covers what opens.
    private func after(_ action: @escaping () -> Void) {
        dismiss()
        DispatchQueue.main.async(execute: action)
    }

    // MARK: This page

    @ViewBuilder private var pageTiles: some View {
        let boosts = url.map { library.workbench.isEnabled("boosts") && tab?.isPrivate != true && SiteBoost.key(for: $0) != nil } ?? false
        let notify = library.workbench.isEnabled("notify") && tab?.isPrivate != true
        let own = BoostStore.shared.boost(for: url)
        VStack(spacing: Self.spacing) {
            if boosts {
                HStack(spacing: Self.spacing) {
                    WideTile(title: own == nil ? String(localized: "Boost") : String(localized: "Edit Boost"), detail: String(localized: "Restyle this site"), tint: .pink, symbol: "paintbrush.pointed.fill") {
                        after { browser.showPanel("boosts") }
                    }
                    WideTile(title: String(localized: "Zap"), detail: String(localized: "Remove anything"), tint: .orange, symbol: "scope") {
                        after { ZapPicker.zapOnCurrentPage(in: browser) }
                    }
                }
            }
            if notify || Compatibility.shared.isOn {
                HStack(spacing: Self.spacing) {
                if notify {
                    WideTile(title: String(localized: "Notify Me"), detail: String(localized: "When it changes"), tint: .blue, symbol: "bell.badge.fill") {
                        after { browser.showPanel("notify") }
                    }
                }
                if let tab, let url, Compatibility.shared.isOn {
                    let onChromium = Compatibility.shared.isOnChromium(tab, in: library)
                    WideTile(title: onChromium ? String(localized: "Use WebKit") : String(localized: "Use Chromium"), detail: onChromium ? String(localized: "Now on Chromium") : String(localized: "If this site misbehaves"),
                             tint: .teal, symbol: onChromium ? "safari.fill" : "circle.hexagongrid.fill") {
                        after { Compatibility.shared.move(tab, url: url, toChromium: !onChromium, in: browser) }
                    }
                }
                }
            }
            if boosts, let url {
                let styles = Boost.available(for: url)
                if !styles.isEmpty || own != nil {
                    VStack(spacing: 0) {
                        ForEach(styles) { style in
                            switchRow(style.name, help: style.summary, isOn: Binding(get: { library.boosts.contains(style.id) },
                                                                                   set: { browser.setBoost(style, on: $0) }))
                        }
                        if let own {
                            switchRow(String(localized: "My Boost"), help: own.summary, isOn: Binding(get: { BoostStore.shared.boost(for: url)?.isOn ?? false }, set: { on in
                                guard var updated = BoostStore.shared.boost(for: url) else { return }
                                BoostStore.shared.setOn(updated.id, on)
                                updated.isOn = on
                                if let page = browser.currentController?.page { Task { await BoostStore.shared.preview(updated, on: page) } }
                            }))
                        }
                    }
                    .background(TileFill.rest, in: .rect(cornerRadius: TileFill.radius, style: .continuous))
                }
            }
        }
    }

    private func switchRow(_ title: String, help: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .help(help)
    }
}

// MARK: - Tiles

private enum TileFill {
    static let radius: CGFloat = 11
    static let rest = Color.primary.opacity(0.07)
    static let hover = Color.primary.opacity(0.14)
}

/// Lifts a little under the pointer and dips when pressed. Every tile in the panel uses it.
private struct TileStyle: ButtonStyle {
    var height: CGFloat
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(hovering ? TileFill.hover : TileFill.rest, in: .rect(cornerRadius: TileFill.radius, style: .continuous))
            .contentShape(.rect(cornerRadius: TileFill.radius, style: .continuous))
            .scaleEffect(configuration.isPressed && !Motion.reduced ? 0.96 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

private struct IconTile<Icon: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        Button(action: action) { icon }
            .buttonStyle(TileStyle(height: 48))
            .help(help)
            .accessibilityLabel(help)
    }
}

/// An extension: its icon, its badge, and a pin at the corner.
private struct ExtensionTile: View {
    let ext: EngineExtension
    let state: EngineActionState?
    let pinned: Bool
    let run: () -> Void
    let togglePin: () -> Void
    @State private var hovering = false

    var body: some View {
        IconTile(help: ext.name, action: run) { ExtensionIconImage(ext: ext, state: state, size: 22) }
            .overlay(alignment: .topTrailing) {
                if let badge = state?.badgeText, !badge.isEmpty {
                    Text(badge).font(.system(size: 9, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                        .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14)
                        .background(Color.accentColor, in: .capsule)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Button(action: togglePin) {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 8.5, weight: .bold))
                        .rotationEffect(.degrees(45))
                        .foregroundStyle(pinned ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor)) : AnyShapeStyle(.primary))
                        .frame(width: 18, height: 18)
                        .background(pinned ? AnyShapeStyle(.primary) : AnyShapeStyle(.regularMaterial), in: .circle)
                        .contentShape(.circle.inset(by: -3))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: 4)
                .opacity(pinned || hovering ? 1 : 0)
                .help(pinned ? String(localized: "Unpin from Address Bar") : String(localized: "Pin to Address Bar"))
                .accessibilityLabel(pinned ? String(localized: "Unpin \(ext.name)") : String(localized: "Pin \(ext.name)"))
            }
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

/// A picture with its name and shortcut below.
private struct LabelTile<Art: View>: View {
    let title: String
    let shortcut: String?
    let action: () -> Void
    @ViewBuilder let art: Art

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                art
                VStack(spacing: 1) {
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Text(shortcut ?? " ").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .buttonStyle(TileStyle(height: 74))
        .accessibilityLabel("Capture \(title)")
    }
}

/// A coloured symbol beside a title and a few words.
private struct WideTile: View {
    let title: String
    let detail: String
    let tint: Color
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(tint.gradient, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Text(detail).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
        }
        .buttonStyle(TileStyle(height: 50))
    }
}

// MARK: - Capture

/// The ways to take a picture of a page, the same four as View › Capture.
enum CaptureKind: CaseIterable {
    case area, visible, fullPage, element

    var title: String {
        switch self {
        case .area: String(localized: "Area")
        case .visible: String(localized: "Visible")
        case .fullPage: String(localized: "Full Page")
        case .element: String(localized: "Element")
        }
    }

    var shortcut: ShortcutAction {
        switch self {
        case .area: .captureArea
        case .visible: .captureVisible
        case .fullPage: .captureFullPage
        case .element: .captureElement
        }
    }

    @MainActor func run(in browser: Browser) {
        switch self {
        case .area: browser.captureArea()
        case .visible: browser.captureVisiblePage()
        case .fullPage: browser.captureFullPage()
        case .element: browser.captureElement()
        }
    }
}
