import AppKit
import SwiftUI
import BrowserCore

/// The colours a folder can have. Kept by name, so they can change a little without changing anyone's folders.
enum FolderColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, teal, blue, indigo, purple, pink, brown
    var id: String { rawValue }
    var title: String { String(localized: String.LocalizationValue(rawValue.capitalized)) }
    var color: Color {
        switch self {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        }
    }
}

extension PinnedFolder {
    var tint: Color? { color.flatMap(FolderColor.init)?.color }
}

/// The part of a coloured folder's box one line draws. The lines sit 2 points apart, so each but the last
/// reaches over that gap.
struct FolderBox: Equatable {
    let color: Color
    var strength = 0.5
    var isFirst = true
    var isLast = true

    /// A line in the sidebar, the rail or the top bar.
    struct Line {
        var folder: PinnedFolder?
        var depth = 0
        /// The one being dragged, folded away.
        var collapsed = false
    }

    /// The box behind each line: a coloured folder's own and everything deeper that follows. Inside one, a folder's
    /// own colour shows on its icon and name only. `groupsPlain` gives an open folder without a colour a faint box
    /// too, where lines aren't set in to show what's in it.
    static func boxes(_ lines: [Line], groupsPlain: Bool = false) -> [FolderBox?] {
        var out = [FolderBox?](repeating: nil, count: lines.count)
        var i = 0
        while i < lines.count {
            guard let f = lines[i].folder, !lines[i].collapsed else { i += 1; continue }
            var last = i, j = i + 1
            while j < lines.count, lines[j].collapsed || lines[j].depth > lines[i].depth { if !lines[j].collapsed { last = j }; j += 1 }
            guard f.tint != nil || (groupsPlain && last > i) else { i += 1; continue }
            for k in i...last where !lines[k].collapsed {
                out[k] = FolderBox(color: f.tint ?? .primary, strength: f.tint == nil ? 0 : f.strength ?? 0.5, isFirst: k == i, isLast: k == last)
            }
            i = last + 1
        }
        return out
    }
}

struct FolderBoxFill: ViewModifier {
    let box: FolderBox?
    var axis = Axis.vertical
    /// The space between lines, which each but the last reaches over.
    var gap: CGFloat = 2
    var radius: CGFloat = 11

    func body(content: Content) -> some View {
        content.background {
            if let box {
                let first = box.isFirst ? radius : 0, last = box.isLast ? radius : 0
                UnevenRoundedRectangle(topLeadingRadius: first, bottomLeadingRadius: axis == .vertical ? last : first,
                                       bottomTrailingRadius: last, topTrailingRadius: axis == .vertical ? first : last, style: .continuous)
                    .fill(box.color.opacity(0.05 + 0.24 * box.strength))
                    .padding(axis == .vertical ? .bottom : .trailing, box.isLast ? 0 : -gap)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Customise Folder: its colour and icon.
struct FolderLookPicker: View {
    @Environment(Browser.self) private var browser
    let folder: PinnedFolder
    let space: Space

    var body: some View {
        LookPicker(name: folder.name, symbol: folder.symbol, color: folder.color, plain: "folder", strength: folder.strength ?? 0.5) { c in
            withAnimation(Motion.snappy) { browser.library.editFolder(folder.id, in: space) { $0.color = c } }
        } setSymbol: { s in
            withAnimation(Motion.snappy) { browser.library.editFolder(folder.id, in: space) { $0.symbol = s } }
        } setStrength: { v in
            browser.library.editFolder(folder.id, in: space) { $0.strength = v }
        }
    }
}

/// Renaming a folder, with its colour and icon, where its line has no room for a text field: the rail and the top bar.
struct FolderEditor: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let folder: PinnedFolder
    let space: Space
    @State private var name: String
    @FocusState private var focused: Bool

    init(folder: PinnedFolder, space: Space) {
        self.folder = folder
        self.space = space
        _name = State(initialValue: folder.name)
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Folder Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { dismiss() }
                .frame(minWidth: 200)
                .padding(.horizontal, 14).padding(.top, 14)
                .padding(.bottom, folder.live == nil ? 0 : 14)
            if folder.live == nil { FolderLookPicker(folder: folder, space: space) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .onAppear {
            if browser.renamingFolderID == folder.id { browser.renamingFolderID = nil }
            focused = true
        }
        // However it closes, the name typed is kept.
        .onDisappear { if name != folder.name { browser.library.renamePinnedFolder(folder.id, to: name, in: space) } }
    }
}

/// A folder's icon in the rail and the top bar opens that popover, from its menu or when the folder is new.
struct FolderEditing: ViewModifier {
    @Environment(Browser.self) private var browser
    let folder: PinnedFolder
    let space: Space
    let edge: Edge
    @Binding var isShown: Bool

    func body(content: Content) -> some View {
        content
            .contextMenu { FolderMenu(folder: folder, space: space, rename: { isShown = true }, customise: nil).labelStyle(.titleAndIcon) }
            .popover(isPresented: $isShown, arrowEdge: edge) { FolderEditor(folder: folder, space: space) }
            .onAppear { if browser.renamingFolderID == folder.id { isShown = true } }
            .onChange(of: browser.renamingFolderID) { _, id in if id == folder.id { isShown = true } }
    }
}

/// A colour and an icon for something with a name: a folder in the sidebar, or a folder or a tag in More Favourites.
struct LookPicker: View {
    let name: String
    let symbol: String?
    let color: String?
    /// The icon it has when none was picked.
    let plain: String
    /// Only where the colour fills something. Nil leaves the scale out.
    var strength: Double?
    let setColor: (String?) -> Void
    let setSymbol: (String?) -> Void
    var setStrength: ((Double) -> Void)?
    private var tint: Color? { color.flatMap(FolderColor.init)?.color }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                swatch(nil)
                ForEach(FolderColor.allCases) { swatch($0) }
            }
            .padding(.horizontal, 6).frame(height: 34)
            .background(.primary.opacity(0.06), in: .capsule)
            FolderLookCard(name: name, symbol: symbol ?? plain, tint: tint, strength: strength, set: { setStrength?($0) })
                .frame(height: strength == nil ? 104 : 148)
            ScrollView {
                // A column under every colour: both are 28 points apart.
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 0), count: FolderColor.allCases.count + 1), spacing: 4) {
                    ForEach([plain] + SpacePalette.symbols.filter { $0 != plain }, id: \.self) { s in
                        FolderIconButton(symbol: s, isPicked: (symbol ?? plain) == s, tint: tint ?? .accentColor) {
                            setSymbol(s == plain ? nil : s)
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            // Half a row shows at the foot: there's more below.
            .frame(height: 4.5 * 32)
            .padding(.horizontal, 3)
        }
        .padding(14)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func swatch(_ c: FolderColor?) -> some View {
        let picked = color == c?.rawValue
        return Button { setColor(c?.rawValue) } label: {
            ZStack {
                if let c {
                    Circle().fill(c.color.gradient)
                } else {
                    Circle().strokeBorder(.secondary.opacity(0.6), lineWidth: 1)
                    Image(systemName: "circle.slash").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)
            .padding(3)
            .modifier(HoverGrow(isOff: picked))
            .overlay { if picked { Circle().strokeBorder(.primary.opacity(0.7), lineWidth: 1.5) } }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(c?.title ?? String(localized: "No Colour"))
        .accessibilityLabel(c?.title ?? String(localized: "No Colour"))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// Grows a little under the pointer, without moving what's beside it.
struct HoverGrow: ViewModifier {
    var isOff = false
    @State private var hovering = false
    func body(content: Content) -> some View {
        content.scaleEffect(hovering && !isOff && !Motion.reduced ? 1.2 : 1)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

private struct FolderIconButton: View {
    let symbol: String
    let isPicked: Bool
    let tint: Color
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(isPicked ? AnyShapeStyle(tint) : AnyShapeStyle(.primary))
                .symbolEffect(.bounce, value: isPicked)
                .frame(width: 28, height: 28)
                .background(isPicked ? AnyShapeStyle(tint.opacity(0.2)) : AnyShapeStyle(.primary.opacity(hovering ? 0.08 : 0)),
                            in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(symbol)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// The folder on the Performance card's gradient, in the folder's colour. Drag across it for more or less of that
/// colour: the ticks swell under the pointer.
private struct FolderLookCard: View {
    let name: String
    let symbol: String
    let tint: Color?
    /// Nil has no scale to drag along.
    let strength: Double?
    let set: (Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var hasScale: Bool { tint != nil && strength != nil }
    private var amount: Double { strength ?? 0.5 }

    private static let ticks = 41
    private static let edge: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                gradient(proxy.size)
                // Weaker is deeper, not greyer.
                Color.black.opacity(tint == nil ? 0.25 : 0.5 * (1 - (strength ?? 0.8)))
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 26, weight: .medium))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, alignment: .leading)
                    Text(name).font(.system(size: 20, weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 1)
                .padding(.horizontal, Self.edge).padding(.bottom, hasScale ? 48 : 14)
                if hasScale { scale.transition(.opacity) }
            }
            .animation(Motion.snappy, value: symbol)
            .animation(Motion.snappy, value: tint)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                guard hasScale else { return }
                turn(to: Double((v.location.x - Self.edge) / (proxy.size.width - Self.edge * 2)))
            })
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12)) }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .accessibilityElement()
        .accessibilityLabel(Text("Colour Strength"))
        .accessibilityValue(Text(amount, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { d in turn(to: amount + (d == .increment ? 0.1 : -0.1)) }
    }

    /// Lit up to where you are, and tallest there.
    private var scale: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(0..<Self.ticks, id: \.self) { i in
                let at = Double(i) / Double(Self.ticks - 1)
                let near = exp(-pow((at - amount) / 0.07, 2))
                Capsule().fill(.white.opacity(at <= amount + 0.001 ? 0.95 : hovering ? 0.4 : 0.28))
                    .frame(width: 2.5, height: 7 + 15 * near)
                if i < Self.ticks - 1 { Spacer(minLength: 0) }
            }
        }
        .frame(height: 22, alignment: .bottom)
        .padding(.horizontal, Self.edge).padding(.bottom, 14)
        .animation(reduceMotion ? nil : Motion.snappy, value: amount)
    }

    private func gradient(_ size: CGSize) -> some View {
        let base = tint ?? Color(white: 0.55)
        return StillGradient(colours: [base.mix(with: .white, by: 0.45), base.mix(with: .white, by: 0.12), base.mix(with: .black, by: 0.2), .black])
    }

    private func turn(to new: Double) {
        let new = (min(max(new, 0), 1) * Double(Self.ticks - 1)).rounded() / Double(Self.ticks - 1)
        guard abs(new - amount) > 0.001 else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        set(new)
    }
}

/// The Performance card's gradient in four colours from light to deep, standing still: drawn once, and again only
/// when its colours or size change.
struct StillGradient: View {
    let colours: [Color]
    @Environment(\.self) private var environment

    var body: some View {
        let c = colours.map { $0.resolve(in: environment) }
        GeometryReader { proxy in
            Rectangle().colorEffect(ShaderLibrary.performanceGlow(
                .float2(proxy.size), .float(12), .float(0.3),
                .float3(c[0].red, c[0].green, c[0].blue), .float3(c[1].red, c[1].green, c[1].blue),
                .float3(c[2].red, c[2].green, c[2].blue), .float3(c[3].red, c[3].green, c[3].blue), .float3(0, 0, 0)))
        }
    }
}

/// A slider as a row of marks: lit up to where it stands, and swelling there. Lines, or for grain, specks that get
/// coarser along the way. Drag, click, or use the arrow keys.
struct TickSlider: View {
    let title: LocalizedStringKey
    let least: LocalizedStringKey
    let most: LocalizedStringKey
    @Binding var value: Double
    var tint: Color = .primary
    var isSpecks = false
    /// How far an arrow key goes: one step, where the value has steps.
    var step = 0.025
    @State private var hovering = false
    @State private var tick = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let ticks = 41

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(least)
                Spacer()
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
                Spacer()
                Text(most)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(0..<Self.ticks, id: \.self) { i in
                        let at = Double(i) / Double(Self.ticks - 1), near = exp(-pow((at - value) / 0.06, 2)), lit = at <= value + 0.001
                        Group {
                            if isSpecks { Circle().frame(width: 1.5 + 2.5 * at + 2.5 * near, height: 1.5 + 2.5 * at + 2.5 * near).offset(y: [0, -4, 3, -2, 5, 1, -5][i % 7] * at) }
                            else { Capsule().frame(width: 2.5, height: 9 + 13 * near) }
                        }
                        .foregroundStyle(lit ? AnyShapeStyle(tint) : AnyShapeStyle(.primary.opacity(hovering ? 0.32 : 0.2)))
                        .frame(width: 2.5)
                        if i < Self.ticks - 1 { Spacer(minLength: 0) }
                    }
                }
                .frame(maxHeight: .infinity)
                .animation(reduceMotion ? nil : Motion.snappy, value: value)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in turn(to: ReadingDirection.x(g.location.x, in: geo.size.width) / geo.size.width) })
            }
            .frame(height: 24)
        }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        // For the keyboard only, as the Mac's own sliders do: a click or drag puts no ring around it.
        .focusable(interactions: .activate).onMoveCommand { d in
            if d == .left || d == .down { turn(to: value - step) } else { turn(to: value + step) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { d in turn(to: value + (d == .increment ? 1 : -1) * max(0.1, step)) }
    }

    private func turn(to new: Double) {
        value = min(max(new, 0), 1)
        let now = Int((value * Double(Self.ticks - 1)).rounded())
        if now != tick { tick = now; NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
    }
}
