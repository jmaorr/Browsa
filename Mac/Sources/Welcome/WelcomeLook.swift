import BrowserCore
import SwiftUI

// The "Make it look like you" card: where the tabs go, a colour, light or dark, and Liquid Glass. Each choice changes
// the window around the card at once, so there's nothing to preview or confirm. Anything finer is in Settings.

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
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                ForEach(TabStyle.allCases) { style in
                    TabStyleButton(style: style, tint: SpacePalette.color(for: space), selected: current == style) { use(style) }
                }
            }
            Divider()
            row("Colour") {
                HStack(spacing: 9) { ForEach(SpacePalette.presets, id: \.name) { swatch($0.name, $0.hue) } }
            }
            row("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach([AppearanceChoice.auto, .light, .dark], id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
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
            guard let act = debug.act, act.stop == .look, let style = act.choice.flatMap(TabStyle.init(rawValue:)) else { return }
            use(style)
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 12.5, weight: .medium))
            Spacer(minLength: 0)
            control()
        }
        .frame(height: 24)
    }

    // MARK: Tabs

    private var current: TabStyle {
        switch library.toolbarLayout {
        case .single, .multiple: .sidebar
        case .collapsed: .collapsed
        case .tabBarOnly: .top
        }
    }

    private func use(_ style: TabStyle) {
        if style != current {
            withAnimation(Motion.snappy) { library.toolbarLayout = [.sidebar: .single, .collapsed: .collapsed, .top: .tabBarOnly][style]! }
        }
        complete()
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

private enum TabStyle: String, CaseIterable, Identifiable {
    case sidebar, collapsed, top
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .sidebar: "Sidebar"
        case .collapsed: "Collapsed"
        case .top: "Top"
        }
    }
}

/// A small window with its tabs where this choice puts them, in the Space's own colour.
private struct TabStyleButton: View {
    let style: TabStyle
    let tint: Color
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                picture
                    .frame(height: 72)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? tint : .primary.opacity(hovering ? 0.3 : 0.12), lineWidth: selected ? 2 : 1)
                    }
                Text(style.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var picture: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(selected ? 0.3 : 0.16))
            Group {
                if style == .top {
                    VStack(spacing: 5) {
                        HStack(spacing: 4) { ForEach(0..<3, id: \.self) { tab($0).frame(width: 24, height: 8) }; Spacer(minLength: 0) }
                        page
                    }
                } else {
                    HStack(spacing: 5) {
                        VStack(spacing: 4) { ForEach(0..<4, id: \.self) { tab($0).frame(height: 8) }; Spacer(minLength: 0) }
                            .frame(width: style == .sidebar ? 32 : 9)
                        page
                    }
                }
            }
            .padding(6)
        }
        .accessibilityHidden(true)
    }

    private func tab(_ i: Int) -> some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(i == 0 ? tint : tint.opacity(0.35))
    }

    private var page: some View {
        // The picture's corner less its padding, so the two run parallel.
        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.background)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
