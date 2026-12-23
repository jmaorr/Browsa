import SwiftUI
import AppKit
import BrowserCore

/// Where the split's popover opens from.
struct SplitStyling: Equatable {
    var group: UUID
    var fromSidebar: Bool
}

extension Browser {
    /// The split on screen, when it has a colour of its own: the window wears that instead of the Space's.
    var tintedSplit: SplitStore.Group? {
        guard let first = splitTabs?.first, let g = library.splits.group(containing: first.id), g.hue != nil else { return nil }
        return g
    }

    /// What lies over the window's material: the split's colour while one is on screen, otherwise the Space's.
    func windowSurface(dark: Bool) -> (color: NSColor, opacity: Double, isDark: Bool) {
        if let g = tintedSplit, let hue = g.hue { return SpacePalette.surface(hue: hue, strength: g.shownStrength, dark: dark) }
        return SpacePalette.surface(for: currentSpace, dark: dark)
    }

    /// The same as colours to blend, when the Space has more than one.
    func windowColours(dark: Bool) -> [NSColor] {
        tintedSplit == nil ? SpacePalette.surfaceColors(for: currentSpace, dark: dark) : [windowSurface(dark: dark).color]
    }

    /// The full sidebar is docked, so a split has a row there to open its popover from.
    var showsSplitRows: Bool { displayedTabDensity != .compact && !displayedShowsTopTabBar && currentSpace.isSidebarOpen }

    func styleSplit(containing tab: BrowserTab, fromSidebar: Bool) {
        guard !tab.isPrivate, let g = library.splits.group(containing: tab.id) else { return }
        stylingSplit = SplitStyling(group: g.id, fromSidebar: fromSidebar)
    }
}

extension SplitStore.Group {
    static let strengths = 1...10
    var shownStrength: Int { min(max(strength ?? 5, Self.strengths.lowerBound), Self.strengths.upperBound) }
    var tint: Color? { hue.map { Color(nsColor: SpacePalette.hsl($0, SpacePalette.saturation, 0.55)) } }
    var hasLook: Bool { name != nil || hue != nil || symbol != nil }
}

extension SpacePalette {
    /// A colour laid over the window at one of ten strengths: a hint at 1, nearly solid at 10.
    static func surface(hue: Double, strength: Int, dark: Bool) -> (color: NSColor, opacity: Double, isDark: Bool) {
        let t = Double(strength - 1) / 9
        let color = hsl(hue, dark ? saturation * 0.8 : saturation, dark ? 0.34 - t * 0.06 : 0.80 - t * 0.12)
        let opacity = 0.16 + t * 0.72
        let result = (dark ? 0.2 : 0.9) * (1 - opacity) + luminance(color) * opacity
        return (color, opacity, result < 0.5)
    }
}

/// Opens a split's popover from the view it's on.
struct SplitStylePopover: ViewModifier {
    @Environment(Browser.self) private var browser
    let tabs: [BrowserTab]
    let fromSidebar: Bool
    let edge: Edge

    func body(content: Content) -> some View {
        let group = tabs.first.flatMap { browser.library.splits.group(containing: $0.id) }
        let mine = group.map { SplitStyling(group: $0.id, fromSidebar: fromSidebar) }
        content.popover(isPresented: Binding(
            get: { mine != nil && browser.stylingSplit == mine },
            set: { if !$0, browser.stylingSplit == mine { browser.stylingSplit = nil } }), arrowEdge: edge) {
            if let group { SplitStyleEditor(groupID: group.id, tabs: tabs).environment(browser) }
        }
    }
}

/// A split's name, colour, icon and pages.
struct SplitStyleEditor: View {
    @Environment(Browser.self) private var browser
    let groupID: UUID
    let tabs: [BrowserTab]
    @State private var name = ""
    @State private var showsIcons = false
    @State private var showsHues = false
    @State private var showsDial = false
    @State private var search = ""

    private var group: SplitStore.Group { browser.library.splits.groups.first { $0.id == groupID } ?? .init(tabIDs: []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { toggle(&showsIcons) } label: {
                    Image(systemName: group.symbol ?? "rectangle.split.2x1")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(group.tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                        .frame(width: 30, height: 30)
                        .background(.primary.opacity(showsIcons ? 0.14 : 0.07), in: .rect(cornerRadius: 8, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Choose an Icon")
                .accessibilityLabel("Icon")
                TextField("Name this split", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .semibold))
                    .onChange(of: name) { _, new in
                        let clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
                        edit { $0.name = clean.isEmpty ? nil : String(clean.prefix(80)) }
                    }
                    .onSubmit { browser.stylingSplit = nil }
            }
            swatches
            if showsHues {
                HueStrip(hue: Binding(get: { group.hue ?? 210 }, set: { h in edit { $0.hue = h } })) {}
                    .transition(.opacity)
            }
            if showsDial, let hue = group.hue {
                StrengthDial(hue: hue, value: Binding(get: { group.shownStrength }, set: { v in edit { $0.strength = v } }))
                    .transition(.scale(scale: 0.9, anchor: .top).combined(with: .opacity))
            }
            if showsIcons { icons.transition(.opacity) }
            Divider()
            VStack(spacing: 2) {
                ForEach(tabs) { SplitPageRow(tab: $0) }
            }
            if canAdd { adding }
        }
        .padding(14)
        .frame(width: 320)
        // Glass alone lets a busy page through behind the words. Wider than the content, to fill the arrow too.
        .background { Rectangle().fill(.background.opacity(0.62)).padding(-30) }
        .onAppear {
            name = group.name ?? ""
            showsDial = group.hue != nil
        }
    }

    // MARK: Colour

    private var swatches: some View {
        HStack(spacing: 0) {
            swatch(nil, name: String(localized: "Space’s Colour"))
            ForEach(SpacePalette.presets, id: \.name) { swatch($0.hue, name: $0.name) }
            Button {
                toggle(&showsHues)
                if showsHues, group.hue == nil { pick(210) }
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(.circle)
            }
            .buttonStyle(.plain).frame(maxWidth: .infinity)
            .help("Any Colour").accessibilityLabel("Any Colour")
        }
    }

    private func swatch(_ hue: Double?, name: String) -> some View {
        let selected = hue.map { h in group.hue.map { abs($0 - h) < 1 } ?? false } ?? (group.hue == nil)
        return Button { pick(hue) } label: {
            Group {
                if let hue { Circle().fill(Color(nsColor: SpacePalette.hsl(hue, SpacePalette.saturation, 0.55))) }
                else { Circle().strokeBorder(.secondary, lineWidth: 1.5) }
            }
            .frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0.6 : 0), lineWidth: 2).padding(-3))
            .contentShape(.circle)
        }
        .buttonStyle(.plain).frame(maxWidth: .infinity)
        .help(name).accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func pick(_ hue: Double?) {
        withAnimation(Motion.snappy) {
            edit { $0.hue = hue }
            showsDial = hue != nil
            if hue == nil { showsHues = false }
        }
    }

    private var icons: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 9), spacing: 4) {
                ForEach(["rectangle.split.2x1"] + SpacePalette.symbols, id: \.self) { s in
                    let picked = (group.symbol ?? "rectangle.split.2x1") == s
                    Button { edit { $0.symbol = s == "rectangle.split.2x1" ? nil : s } } label: {
                        Image(systemName: s).font(.system(size: 13))
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(.primary.opacity(picked ? 0.14 : 0), in: .rect(cornerRadius: 6, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(s)
                }
            }
        }
        .scrollIndicators(.never)
        .frame(height: 124)
    }

    // MARK: Pages

    /// Only while this split is the one on screen: a page is added beside what's showing.
    private var canAdd: Bool {
        tabs.count < SplitStore.maxPanes && tabs.contains { $0.id == browser.currentTab?.id }
    }

    @ViewBuilder private var adding: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            TextField("Add an open tab", text: $search).textFieldStyle(.plain).font(.system(size: 12))
        }
        .padding(.horizontal, 10).frame(height: 28)
        .background(.primary.opacity(0.06), in: .capsule)
        if !search.isEmpty {
            let found = browser.currentSpace.allTabs.filter {
                $0.url != nil && browser.lists($0) && browser.canSplit(with: $0)
                    && ($0.displayTitle.localizedCaseInsensitiveContains(search) || $0.url?.host()?.localizedCaseInsensitiveContains(search) == true)
            }.prefix(4)
            if found.isEmpty {
                Text("No open tab matches").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(found)) { tab in
                        SplitPageRow(tab: tab) {
                            search = ""
                            withAnimation(Motion.snappy) { browser.openInSplit(tab) }
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ flag: inout Bool) {
        flag.toggle()
    }

    private func edit(_ change: (inout SplitStore.Group) -> Void) { browser.library.splits.edit(groupID, change) }
}

/// A page in the popover: one of the split's, or one that can join it.
private struct SplitPageRow: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    var add: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button { if let add { add() } else { browser.select(tab) } } label: {
            HStack(spacing: 10) {
                TabIcon(tab: tab, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.displayTitle.isEmpty ? String(localized: "New Tab") : tab.displayTitle).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if let host = tab.url?.host() { Text(host).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 24)
            }
            .padding(.horizontal, 8).frame(height: 40)
            .background(.primary.opacity(hovering ? 0.07 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if add != nil {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.trailing, 12).allowsHitTesting(false)
            } else {
                PanelIconButton(symbol: "xmark", help: String(localized: "Take Out of Split"), size: 10) {
                    withAnimation(Motion.snappy) { browser.removeFromSplit(tab) }
                }
                .padding(.trailing, 4).opacity(hovering ? 1 : 0)
            }
        }
        .onHover { hovering = $0 }
    }
}

/// How strong the colour is: a knob to turn, with a light for each of its ten steps and the number underneath.
struct StrengthDial: View {
    let hue: Double
    @Binding var value: Int
    /// The knob turns through 270 degrees, the gap at the bottom.
    private static let sweep = 270.0
    private var steps: ClosedRange<Int> { SplitStore.Group.strengths }

    private func angle(_ step: Int) -> Double {
        -Self.sweep / 2 + Self.sweep * Double(step - steps.lowerBound) / Double(steps.count - 1)
    }

    var body: some View {
        let deep = Color(nsColor: SpacePalette.hsl(hue, 0.62, 0.50))
        VStack(spacing: 4) {
            ZStack {
                ForEach(Array(steps), id: \.self) { step in
                    Capsule().fill(.white.opacity(step <= value ? 1 : 0.35))
                        .frame(width: 3, height: 9)
                        .shadow(color: .white.opacity(step <= value ? 0.8 : 0), radius: 3)
                        .offset(y: -55)
                        .rotationEffect(.degrees(angle(step)))
                }
                Circle().fill(deep).frame(width: 86, height: 86)
                Circle()
                    .fill(LinearGradient(colors: [.white, Color(white: 0.88)], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1))
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.28), radius: 6, y: 4)
                Circle().fill(deep).frame(width: 8, height: 8)
                    .offset(y: -28)
                    .rotationEffect(.degrees(angle(value)))
            }
            .frame(width: 130, height: 124)
            .padding(.bottom, -16)
            .contentShape(.circle)
            .gesture(DragGesture(minimumDistance: 0).onChanged { turn(to: $0.location) })
            Text("\(value)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .contentTransition(.numericText(value: Double(value)))
                .foregroundStyle(.black.opacity(0.75))
                .frame(width: 34, height: 18)
                .background(.white.opacity(0.6), in: .rect(cornerRadius: 5, style: .continuous))
        }
        .padding(.top, 10).padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [Color(nsColor: SpacePalette.hsl(hue, 0.6, 0.74)), Color(nsColor: SpacePalette.hsl(hue, 0.58, 0.64))],
                                     startPoint: .top, endPoint: .bottom))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Colour Strength")
        .accessibilityValue("\(value) of \(steps.upperBound)")
        .accessibilityAdjustableAction { set(value + ($0 == .increment ? 1 : -1)) }
    }

    private func turn(to p: CGPoint) {
        let dx = p.x - 65, dy = p.y - 62
        guard hypot(dx, dy) > 8 else { return }
        // From straight up, clockwise.
        let degrees = atan2(dx, -dy) * 180 / .pi
        let part = (min(max(degrees, -Self.sweep / 2), Self.sweep / 2) + Self.sweep / 2) / Self.sweep
        let next = steps.lowerBound + Int((part * Double(steps.count - 1)).rounded())
        // Across the gap at the bottom it would jump from one end to the other.
        guard abs(next - value) < 6 else { return }
        set(next)
    }

    private func set(_ new: Int) {
        let new = min(max(new, steps.lowerBound), steps.upperBound)
        guard new != value else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        withAnimation(Motion.snappy) { value = new }
    }
}
