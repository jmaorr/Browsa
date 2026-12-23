import SwiftUI
import BrowserCore

/// Every Space's icon in a row, the current one raised. Shared by the sidebar and the tab gallery.
/// Long press a Space: New Space, Rename, Colour (the Mac's eight hue presets), Delete; Private:
/// New Space, New Private Tab, Close Private Tabs. New Space is here so a phone, which has no sidebar menu, can make one.
/// Scrolls sideways when there are more Spaces than fit.
struct SpaceSwitcher: View {
    @Environment(BrowserState.self) private var browser
    /// Behind the current Space's icon.
    var selectedFill: AnyShapeStyle = AnyShapeStyle(.primary.opacity(0.08))
    /// What picking a Space does. By default it becomes the current one.
    var onSelect: ((Space) -> Void)? = nil

    @State private var renaming: Space?
    @State private var name = ""
    @State private var deleting: Space?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            icons
            ScrollView(.horizontal, showsIndicators: false) { icons }
        }
        .alert("Rename Space", item: $renaming) { space in
            TextField("Name", text: $name)
            Button("Save") { browser.renameSpace(space, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this Space?", item: $deleting, titleVisibility: .visible) { space in
            Button("Delete \(space.name)", role: .destructive) {
                withAnimation(Motion.spring) { browser.deleteSpace(space) }
            }
        } message: { space in
            let count = space.allTabs.count
            Text(count == 0 ? "\(space.name) has no tabs." : "Its \(count == 1 ? "tab" : "\(count) tabs") will close.")
        }
    }

    private var icons: some View {
        HStack(spacing: 2) {
            ForEach(browser.spaces) { space in
                let selected = space.id == browser.selectedSpaceID
                Button {
                    if let onSelect { onSelect(space) } else { withAnimation(Motion.spring) { browser.selectSpace(space) } }
                } label: {
                    Image(systemName: space.symbol)
                        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .frame(width: 44, height: 44)
                        .background(selected ? selectedFill : AnyShapeStyle(.clear), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .contextMenu { menu(space) }
                .accessibilityLabel(space.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(Motion.snappy, value: browser.selectedSpaceID)
    }

    @ViewBuilder private func menu(_ space: Space) -> some View {
        Button("New Space", systemImage: "plus.rectangle.on.rectangle") {
            withAnimation(Motion.spring) {
                let made = browser.addSpace()
                if let onSelect { onSelect(made) }
            }
        }
        Divider()
        if space.isPrivate {
            Button("New Private Tab", systemImage: "plus") {
                browser.newTab(url: nil, isPrivate: true)
                browser.presentAddressEditor()
            }
            if !space.allTabs.isEmpty {
                Button("Close Private Tabs", systemImage: "xmark", role: .destructive) {
                    withAnimation(Motion.spring) { browser.closePrivateTabs() }
                }
            }
        } else {
            Button("Rename", systemImage: "pencil") {
                name = space.name
                renaming = space
            }
            Picker(selection: hueBinding(space)) {
                ForEach(SpaceColors.presets, id: \.name) { preset in
                    Text(preset.name).tag(Optional(preset.hue))
                }
            } label: {
                Label("Colour", systemImage: "paintpalette")
            }
            .pickerStyle(.menu)
            if browser.regularSpaces.count > 1 {
                Divider()
                Button("Delete Space", systemImage: "trash", role: .destructive) { deleting = space }
            }
        }
    }

    private func hueBinding(_ space: Space) -> Binding<Double?> {
        Binding {
            SpacePresets.selected(for: space)
        } set: { hue in
            if let hue { withAnimation(Motion.snappy) { browser.setHue(hue, of: space) } }
        }
    }
}

enum SpacePresets {
    /// The preset a Space's hue matches, if any (the Mac's free hue strip can pick others).
    @MainActor static func selected(for space: Space) -> Double? {
        guard let hue = space.themeHue else { return nil }
        return SpaceColors.presets.first { abs($0.hue - hue) < 1 }?.hue
    }

    /// A preset's swatch colour, as the Mac draws it.
    static func color(_ preset: SpaceColors.Preset) -> Color {
        let c = SpaceColors.hsl(preset.hue, SpaceColors.saturation, SpaceColors.accentLightness)
        return Color(red: c.red, green: c.green, blue: c.blue)
    }
}
