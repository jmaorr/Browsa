import BrowserCore
import SwiftUI

// The "Make it look like you" card: the layout, with the picture and switches of Settings › Appearance, then a colour,
// light or dark, and Liquid Glass. The picture shows the choices, and the window only changes on Apply: this card is on
// a page of that window, which would move under the pointer with every click. Anything finer is in Settings.

/// What the card can change.
private struct Look: Equatable {
    var layout: LayoutPreferences
    /// Nil is a Space whose colour isn't one of the card's: untouched, or a blend.
    var hue: Double?
    var appearance: String
    var glass: Bool
}

struct LookPanel: View {
    /// The picture goes over the choices instead of beside them.
    let narrow: Bool
    let done: Bool
    let complete: () -> Void
    @Environment(Browser.self) private var browser
    @AppStorage(BrowsaAppearance.key) private var appearance = ""
    /// The choices since the last Apply, or nil with none.
    @State private var draft: Look?
    @State private var debug = WelcomeDebug.shared

    private var library: Library { browser.library }
    /// A private Space has no colour of its own.
    private var space: Space { browser.currentSpace.isPrivate ? browser.regularSpaces[0] : browser.currentSpace }

    /// How the window looks now.
    private var current: Look {
        Look(layout: library.layoutPreferences, hue: space.themeMix == nil ? space.themeHue : nil,
             appearance: space.appearance ?? appearance, glass: library.liquidGlass)
    }
    private var look: Look { draft ?? current }
    private var isChanged: Bool { look != current }

    var body: some View {
        VStack(spacing: 14) {
            if narrow {
                picture.frame(height: 210)
                choices
            } else {
                HStack(spacing: 20) {
                    picture.frame(maxHeight: .infinity)
                    choices.frame(width: 352)
                }
            }
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.background.opacity(0.7), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .padding(.bottom, 20)
        .padding(.trailing, 20)
        .onChange(of: space.id) { draft = nil }
        .onChange(of: debug.act?.id) {
            guard let act = debug.act, act.stop == .look else { return }
            if act.choice == "apply" { apply() }
            if act.choice == "glass" { choice(\.glass).wrappedValue.toggle() }
            if let hue = act.choice.flatMap(Double.init) { choice(\.hue).wrappedValue = hue }
            if act.choice == "light" || act.choice == "dark" { choice(\.appearance).wrappedValue = act.choice ?? "" }
            if let layout = act.choice.flatMap(TabLayout.init(rawValue:)) { choice(\.layout.tabLayout).wrappedValue = layout }
        }
    }

    // MARK: The picture

    private var picture: some View {
        var glass = library.liquidGlassConfiguration
        glass.setMaster(look.glass)
        return LayoutPicture(space: previewSpace, layout: look.layout, glass: glass, inset: 14)
            .environment(\.colorScheme, isDark ? .dark : .light)
    }

    /// The Space as it would be, for the picture alone: it's in no window and never saved.
    private var previewSpace: Space {
        guard look.hue != current.hue else { return space }
        let preview = Space(name: space.name, colorIndex: space.colorIndex)
        preview.themeHue = look.hue
        preview.themeShade = space.themeShade
        return preview
    }

    /// On System, the Mac's own setting: this window may be keeping to another.
    private var isDark: Bool {
        switch look.appearance {
        case "light": false
        case "dark": true
        default: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
    }

    // MARK: The choices

    private var choices: some View {
        VStack(spacing: 9) {
            row("Tabs") {
                GlassTabs(selection: choice(\.layout.tabLayout), options: [.sidebar, .top], size: .small) {
                    $0 == .top ? String(localized: "Traditional") : String(localized: "Sidebar")
                }
            }
            // Dimmed and not taken away, so the choices under it stay where they are.
            row("Sidebar") {
                GlassTabs(selection: choice(\.layout.tabDensity), options: [.comfortable, .compact], size: .small) {
                    $0 == .compact ? String(localized: "Collapsed") : String(localized: "Expanded")
                }
            }
            .disabled(look.layout.tabLayout == .top)
            .opacity(look.layout.tabLayout == .top ? 0.4 : 1)
            row("Address Bar") {
                let places = look.layout.addressBarPlacements
                if places.count > 1 {
                    GlassTabs(selection: choice(\.layout.addressBarPlacement), options: places, size: .small) { $0.title }
                } else {
                    Text(places[0].title).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            Divider()
            row("Colour") {
                HStack(spacing: 9) { ForEach(SpacePalette.presets, id: \.name) { swatch($0.name, $0.hue) } }
            }
            row("Appearance") {
                GlassTabs(selection: choice(\.appearance), options: [AppearanceChoice.auto, .light, .dark].map(\.rawValue), size: .small) {
                    (AppearanceChoice(rawValue: $0) ?? .auto).title
                }
            }
            row("Liquid Glass") {
                Toggle("Liquid Glass", isOn: choice(\.glass))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
            }
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            control()
        }
        .frame(height: 30)
    }

    /// One choice in the draft. A layout that can't be is put right as the window would.
    private func choice<Value: Equatable>(_ path: WritableKeyPath<Look, Value>) -> Binding<Value> {
        Binding(get: { look[keyPath: path] }, set: { value in
            var next = look
            next[keyPath: path] = value
            next.layout = next.layout.validated()
            withAnimation(Motion.snappy) { draft = next == current ? nil : next }
        })
    }

    private func swatch(_ name: String, _ hue: Double) -> some View {
        let chosen = look.hue == hue
        return Button { choice(\.hue).wrappedValue = hue } label: {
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

    // MARK: Apply

    private var footer: some View {
        HStack(spacing: 10) {
            Text(isChanged ? String(localized: "Your window changes when you apply this.")
                 : done ? String(localized: "Looking good. You can change it any time in Settings.")
                 : String(localized: "Pick what you like, or leave it as it is."))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
            if isChanged {
                Button("Reset") { withAnimation(Motion.snappy) { draft = nil } }
                    .buttonStyle(.glass)
                Button("Apply", action: apply)
                    .buttonStyle(.glassProminent)
            } else if !done {
                Button("Keep It Like This", action: complete)
                    .buttonStyle(.glass)
            }
        }
        .buttonBorderShape(.capsule).controlSize(.large)
        .frame(height: 34)
    }

    /// Everything at once: the layout and colour in one move, then light or dark.
    private func apply() {
        let next = look, now = current
        guard next != now else { return }
        withAnimation(Motion.snappy) {
            // The tabs first: the others are held to what fits them.
            library.tabLayout = next.layout.tabLayout
            library.tabDensity = next.layout.tabDensity
            library.addressBarPlacement = next.layout.addressBarPlacement
            if next.glass != now.glass { library.setLiquidGlassMaster(next.glass) }
            if next.hue != now.hue {
                space.themeHue = next.hue
                space.themeMix = nil
            }
            draft = nil
        }
        if next.appearance != now.appearance {
            appearance = next.appearance
            // After the layout has moved. The fade is between two pictures of the whole window, and over a moving page
            // it shows everything twice.
            let space = space, browser = browser, moves = next.layout != now.layout
            Task { @MainActor in
                if moves { try? await Task.sleep(for: .seconds(0.4)) }
                // A Space can keep a look of its own, which would hide this one.
                space.appearance = nil
                BrowsaAppearance.apply(next.appearance)
                browser.scheduleSave()
            }
        }
        browser.scheduleSave()
        complete()
    }
}
