import SwiftUI
import BrowserCore

/// Which icon is on the Home Screen. iOS remembers it, on this device only.
@MainActor @Observable
final class HomeIconSwitcher {
    static let shared = HomeIconSwitcher()

    /// Nil for the standard icon.
    private(set) var current = UIApplication.shared.alternateIconName.flatMap(HomeIcon.init(name:))

    /// Nil goes back to the standard icon. iOS tells the person itself when it's changed.
    func use(_ icon: HomeIcon?) async throws {
        try await UIApplication.shared.setAlternateIconName(icon?.name)
        current = icon
    }
}

/// The icon in Settings, and the way to its page.
struct AppIconRow: View {
    private let switcher = HomeIconSwitcher.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationLink { AppIconSettings() } label: {
            Label {
                Text("App Icon")
            } icon: {
                HomeIconPreview(icon: switcher.current, isDark: scheme == .dark, side: 29)
            }
        }
        .accessibilityIdentifier("appIconRow")
    }
}

/// Choosing the Home Screen icon: a colour, then a pattern in that colour, or the standard one.
struct AppIconSettings: View {
    private let switcher = HomeIconSwitcher.shared
    @State private var color: AppIconColor
    /// Nil for the standard icon. The colour stays while it's picked.
    @State private var shape: String?
    /// Which style the pictures are in. Nil until it's switched: whichever Browsa is in.
    @State private var pickedDark: Bool?
    @State private var isChanging = false
    @State private var failure: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    init() {
        let current = HomeIconSwitcher.shared.current
        _color = State(initialValue: current?.color ?? .flame)
        _shape = State(initialValue: current?.shape)
    }

    private var picked: HomeIcon? { shape.map { HomeIcon(shape: $0, color: color) } }
    private var isDark: Bool { pickedDark ?? (scheme == .dark) }
    private var isInUse: Bool { picked == switcher.current }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                preview
                colors
                patterns
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom) { useButton }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
        .alert("The icon couldn't be changed", isPresented: Binding { failure != nil } set: { if !$0 { failure = nil } }) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var preview: some View {
        VStack(spacing: 20) {
            HomeIconPreview(icon: picked, isDark: isDark, side: 140)
                .shadow(color: .black.opacity(0.12), radius: 14, y: 8)
                .accessibilityElement()
                .accessibilityLabel("Preview")
                .accessibilityValue(picked.map { "\($0.title), \($0.color.title)" } ?? "Standard")
                .accessibilityIdentifier("appIconPreview")
            Picker("Preview", selection: Binding { isDark } set: { pickedDark = $0 }) {
                Text("Light").tag(false)
                Text("Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)
        }
        .padding(.top, 8)
    }

    /// All in a row where there's room, otherwise in two.
    private var colors: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(AppIconColor.allCases, id: \.self, content: colorButton) }
            VStack(spacing: 8) {
                HStack(spacing: 14) { ForEach(AppIconColor.allCases.prefix(5), id: \.self, content: colorButton) }
                HStack(spacing: 14) { ForEach(AppIconColor.allCases.dropFirst(5), id: \.self, content: colorButton) }
            }
        }
    }

    private func colorButton(_ choice: AppIconColor) -> some View {
        Button { color = choice } label: {
            Circle()
                .fill(LinearGradient(colors: choice.swatch.map { Color($0) }, startPoint: .top, endPoint: .bottom))
                .frame(width: 32, height: 32)
                .frame(width: 44, height: 44)
                .overlay { Circle().strokeBorder(.tint, lineWidth: 2.5).opacity(color == choice ? 1 : 0) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.title)
        .accessibilityAddTraits(color == choice ? .isSelected : [])
    }

    private var patterns: some View {
        // All across, or two when the names are large.
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .top), count: typeSize.isAccessibilitySize ? 2 : HomeIcon.shapes.count + 1)
        return LazyVGrid(columns: columns, spacing: 8) {
            tile(nil)
            ForEach(HomeIcon.shapes, id: \.self) { tile(HomeIcon(shape: $0, color: color)) }
        }
    }

    private func tile(_ icon: HomeIcon?) -> some View {
        let isPicked = shape == icon?.shape
        return Button { shape = icon?.shape } label: {
            VStack(spacing: 8) {
                HomeIconPreview(icon: icon, isDark: isDark, side: 52)
                Text(icon?.title ?? "Standard")
                    .font(.caption)
                    .foregroundStyle(isPicked ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.primary.opacity(isPicked ? 0.10 : 0), in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon?.title ?? "Standard")
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private var useButton: some View {
        Button {
            isChanging = true
            Task {
                do { try await switcher.use(picked) } catch { failure = error.localizedDescription }
                isChanging = false
            }
        } label: {
            Text(isInUse ? "In Use" : "Use This Icon")
                .frame(maxWidth: 320)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .disabled(isInUse || isChanging)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .accessibilityIdentifier("useAppIcon")
    }
}

/// An icon as the Home Screen shows it. Nil is the standard one.
private struct HomeIconPreview: View {
    let icon: HomeIcon?
    let isDark: Bool
    let side: CGFloat

    var body: some View {
        if let icon {
            let shape = RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
            HomeIconPicture(design: icon.design, isDark: isDark)
                .frame(width: side, height: side)
                .clipShape(shape)
                // The light iOS puts round an icon's edge.
                .overlay { shape.strokeBorder(.white.opacity(isDark ? 0.16 : 0.5), lineWidth: max(side / 140, 0.5)) }
        } else {
            Image("StandardIcon")
                .resizable()
                .frame(width: side, height: side)
                .environment(\.colorScheme, isDark ? .dark : .light)
        }
    }
}

private extension HomeIcon {
    var title: String { OrbShape.named(shape)?.name ?? "" }
}

private extension AppIconColor {
    var title: String {
        switch self {
        case .flame: String(localized: "Flame")
        case .gold: String(localized: "Gold")
        case .pink: String(localized: "Pink")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .green: String(localized: "Green")
        case .teal: String(localized: "Teal")
        case .blue: String(localized: "Blue")
        case .purple: String(localized: "Purple")
        case .graphite: String(localized: "Graphite")
        }
    }
}
