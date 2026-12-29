import BrowserCore
import SwiftUI

// The "Make it look like you" card: where the tabs, the address bar and the sidebar go. The picture shows the choices,
// and the window only changes on Apply: this card is on a page of that window, which would move under the pointer with
// every click. Colour, light or dark and the rest are in Settings.

struct LookPanel: View {
    /// The card cuts its hero off at the edges, so the window's shadow gets its room above in here.
    static let shadowRoom: CGFloat = 12

    /// The choices go in rows instead of side by side.
    let narrow: Bool
    let done: Bool
    let complete: () -> Void
    @Environment(Browser.self) private var browser
    /// The choices since the last Apply, or nil with none.
    @State private var draft: LayoutPreferences?
    @State private var debug = WelcomeDebug.shared

    private var library: Library { browser.library }
    private var layout: LayoutPreferences { draft ?? library.layoutPreferences }
    private var isChanged: Bool { layout != library.layoutPreferences }

    var body: some View {
        VStack(spacing: 16) {
            picture
            choices.frame(maxHeight: .infinity, alignment: .top)
            footer
        }
        .padding(EdgeInsets(top: Self.shadowRoom, leading: 20, bottom: 20, trailing: 20))
        .onChange(of: debug.act?.id) {
            guard let act = debug.act, act.stop == .look else { return }
            if act.choice == "apply" { apply() }
            if act.choice == "reset" { reset() }
            if let layout = act.choice.flatMap(TabLayout.init(rawValue:)) { choice(\.tabLayout).wrappedValue = layout }
            if let density = act.choice.flatMap(TabDensity.init(rawValue:)) { choice(\.tabDensity).wrappedValue = density }
        }
    }

    /// The top of the window, which is where the choices show, fading out below.
    private var picture: some View {
        Color.clear
            .frame(height: narrow ? 170 : 250)
            .overlay(alignment: .top) {
                LayoutPicture(space: browser.currentSpace, layout: layout, glass: library.liquidGlassConfiguration)
                    .aspectRatio(WindowPlan.size, contentMode: .fill)
            }
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0.55), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .padding([.horizontal, .top], -20)   // Room for the window's shadow.
            }
    }

    // MARK: The choices

    /// The sidebar's is last, so the others stay where they are when it goes.
    @ViewBuilder private var choices: some View {
        if narrow {
            VStack(spacing: 8) { options }
        } else {
            HStack(spacing: 28) {
                options
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var options: some View {
        option("Tabs") {
            GlassTabs(selection: choice(\.tabLayout), options: [.sidebar, .top], size: .small) {
                $0 == .top ? String(localized: "Traditional") : String(localized: "Sidebar")
            }
        }
        option("Address Bar") {
            // A collapsed sidebar has one place for it. The rest are dimmed, so the sidebar's choice doesn't move.
            let isFixed = layout.addressBarPlacements.count == 1
            GlassTabs(selection: choice(\.addressBarPlacement),
                      options: isFixed ? [.sidebar, .top, .floating, .integrated] : layout.addressBarPlacements, size: .small) { $0.title }
                .disabled(isFixed)
                .opacity(isFixed ? 0.45 : 1)
        }
        if layout.tabLayout == .sidebar {
            option("Sidebar") {
                GlassTabs(selection: choice(\.tabDensity), options: [.comfortable, .compact], size: .small) {
                    $0 == .compact ? String(localized: "Collapsed") : String(localized: "Expanded")
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func option(_ title: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
        let label = Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
        if narrow {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 0)
                control()
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                label.padding(.leading, 4)
                control()
            }
        }
    }

    /// One choice in the draft. A layout that can't be is put right as the window would.
    private func choice<Value: Equatable>(_ path: WritableKeyPath<LayoutPreferences, Value>) -> Binding<Value> {
        Binding(get: { layout[keyPath: path] }, set: { value in
            var next = layout
            next[keyPath: path] = value
            next = next.validated()
            withAnimation(Motion.snappy) { draft = next == library.layoutPreferences ? nil : next }
        })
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
                .padding(.leading, narrow ? 0 : 4)
            Spacer(minLength: 0)
            if isChanged {
                Button("Reset", action: reset)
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

    private func reset() { withAnimation(Motion.snappy) { draft = nil } }

    private func apply() {
        let next = layout
        withAnimation(Motion.snappy) {
            // The tabs first: the others are held to what fits them.
            library.tabLayout = next.tabLayout
            library.tabDensity = next.tabDensity
            library.addressBarPlacement = next.addressBarPlacement
            draft = nil
        }
        complete()
    }
}
