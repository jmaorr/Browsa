import BrowserCore
import SwiftUI

// The "Make it look like you" card: the layout, with the picture and switches of Settings › Appearance, then a colour,
// light or dark, and Liquid Glass. Each choice changes the window around the card at once, so there's nothing to confirm.
// Anything finer is in Settings.

/// The left of the card: a line, and a way past for whoever likes it as it is.
struct LookLead: View {
    let done: Bool
    let complete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TryBadge(kind: .choose, done: done).environment(\.colorScheme, .light)
            Text(done ? "Looking good. You can change it any time in Settings." : "Pick what you like, or leave it as it is.")
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if !done {
                Button("Keep It Like This", action: complete)
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
                    .padding(.top, 4)
            }
        }
    }
}

struct LookPanel: View {
    let complete: () -> Void
    @Environment(Browser.self) private var browser
    @AppStorage(BrowsaAppearance.key) private var appearance = ""
    @State private var debug = WelcomeDebug.shared

    private var library: Library { browser.library }
    /// A private Space has no colour of its own.
    private var space: Space { browser.currentSpace.isPrivate ? browser.regularSpaces[0] : browser.currentSpace }

    var body: some View {
        VStack(spacing: 9) {
            LayoutPicture(space: space, inset: 12)
                .frame(maxHeight: .infinity)
            row("Tabs") {
                GlassTabs(selection: choice(\.tabLayout), options: [.sidebar, .top], size: .small) {
                    $0 == .top ? String(localized: "Traditional") : String(localized: "Sidebar")
                }
            }
            if library.tabLayout == .sidebar {
                row("Sidebar") {
                    GlassTabs(selection: choice(\.tabDensity), options: [.comfortable, .compact], size: .small) {
                        $0 == .compact ? String(localized: "Collapsed") : String(localized: "Expanded")
                    }
                }
            }
            row("Address Bar") {
                if library.addressBarPlacements.count > 1 {
                    GlassTabs(selection: choice(\.addressBarPlacement), options: library.addressBarPlacements, size: .small) { $0.title }
                } else {
                    Text(library.addressBarPlacements[0].title).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            Divider()
            row("Colour") {
                HStack(spacing: 9) { ForEach(SpacePalette.presets, id: \.name) { swatch($0.name, $0.hue) } }
            }
            row("Appearance") {
                GlassTabs(selection: $appearance, options: [AppearanceChoice.auto, .light, .dark].map(\.rawValue), size: .small) {
                    (AppearanceChoice(rawValue: $0) ?? .auto).title
                }
            }
            row("Liquid Glass") {
                Toggle("Liquid Glass", isOn: Binding(get: { library.liquidGlass }, set: { on in
                    withAnimation(Motion.snappy) { library.setLiquidGlassMaster(on) }
                    complete()
                }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background.opacity(0.7), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .padding(.vertical, 20)
        .padding(.trailing, 20)
        .onChange(of: appearance) {
            let value = appearance
            // A Space can keep a look of its own, which would hide this one.
            if space.appearance != nil {
                space.appearance = nil
                browser.scheduleSave()
            }
            // After the control has moved: every window redraws at once.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { BrowsaAppearance.apply(value) }
            complete()
        }
        .onChange(of: debug.act?.id) {
            guard let act = debug.act, act.stop == .look, let layout = act.choice.flatMap(TabLayout.init(rawValue:)) else { return }
            choice(\.tabLayout).wrappedValue = layout
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12.5, weight: .medium))
            Spacer(minLength: 0)
            control()
        }
        .frame(height: 30)
    }

    // MARK: Layout

    /// A layout choice, as in Settings › Appearance: the window follows, and the card is done.
    private func choice<Value: Equatable>(_ path: ReferenceWritableKeyPath<Library, Value>) -> Binding<Value> {
        Binding(get: { library[keyPath: path] }, set: { value in
            if library[keyPath: path] != value {
                withAnimation(Motion.snappy) { library[keyPath: path] = value }
            }
            complete()
        })
    }

    // MARK: Colour

    private func swatch(_ name: String, _ hue: Double) -> some View {
        let chosen = space.themeHue == hue && space.themeMix == nil
        return Button {
            withAnimation(Motion.snappy) {
                space.themeHue = hue
                space.themeMix = nil
            }
            browser.scheduleSave()
            complete()
        } label: {
            Circle()
                .fill(LinearGradient(colors: SpacePalette.swatch([ThemePoint(hue: hue)]), startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.primary.opacity(chosen ? 0.6 : 0), lineWidth: 2).padding(-3))
                .modifier(HoverGrow(isOff: chosen))
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(Text(LocalizedStringResource(stringLiteral: name)))
        .accessibilityLabel(Text(LocalizedStringResource(stringLiteral: name)))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
