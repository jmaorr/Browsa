import SwiftUI
import BrowserCore

/// Air Traffic Control: you choose where links from other apps land. "meet.google.com" goes to Work, the rest to a
/// little window. The rules it follows are `LinkRoutes`; the routes are kept on this Mac.
///
/// A link is checked against these first, then Space Routing, then goes where "Everything else" says.
@MainActor @Observable
final class AirTrafficControl {
    static let shared = AirTrafficControl()
    private static let key = "airTrafficRoutes"

    var routes: [LinkRoute] {
        didSet {
            guard routes != oldValue, let data = try? JSONEncoder().encode(routes) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        routes = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([LinkRoute].self, from: $0) } ?? []
    }

    func destination(for url: URL, spaces: [Space]) -> LinkDestination? {
        LinkRoutes.route(for: url, in: routes, spaces: Set(spaces.map(\.id)))?.destination
    }

    func repoint(_ remap: [UUID: UUID]) { routes = LinkRoutes.repointed(routes, remap) }
}

// MARK: - Settings

/// The routes, in a sheet from Settings › General. Everything edits in place.
struct AirTrafficControlSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: UUID?
    @AppStorage(LittleWindowRules.enabledKey) private var linksInLittleWindow = false
    private var control: AirTrafficControl { .shared }

    var body: some View {
        @Bindable var control = control
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Air Traffic Control").font(.headline)
                    Text("Choose where links from other apps land. The first route that fits wins.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("New Route", action: add)
            }
            .padding(20)
            Divider()
            if control.routes.isEmpty {
                ContentUnavailableView {
                    Label("No Routes Yet", systemImage: "airplane.departure")
                } description: {
                    Text("Send Google Meet to your work Space, say, and everything else to a little window.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach($control.routes) { $route in
                        RouteRow(route: $route, spaces: library.regularSpaces, focused: $focused) {
                            withAnimation(Motion.snappy) { control.routes.removeAll { $0.id == route.id } }
                        }
                        .listRowSeparator(.hidden)
                    }
                    .onMove { control.routes.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
            Divider()
            HStack {
                Text("Everything else opens in")
                DestinationPicker(title: String(localized: "Everything else opens in"), selection: everythingElse, spaces: library.regularSpaces)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 560, height: 440)
        .onDisappear {
            // A route left empty does nothing, so it doesn't stay.
            control.routes = LinkRoutes.adding(control.routes, to: [])
        }
    }

    private func add() {
        let route = LinkRoute(destination: library.regularSpaces.first.map { .space($0.id) } ?? .currentSpace)
        withAnimation(Motion.snappy) { control.routes.append(route) }
        Task { focused = route.id }
    }

    /// The same two settings as "Links from other apps" on the page behind this sheet.
    private var everythingElse: Binding<LinkDestination> {
        Binding {
            if linksInLittleWindow { return .littleWindow }
            return library.settings.externalLinksSpaceID.map { .space($0) } ?? .currentSpace
        } set: { new in
            linksInLittleWindow = new == .littleWindow
            switch new {
            case .space(let id): library.settings.externalLinksSpaceID = id
            case .currentSpace: library.settings.externalLinksSpaceID = nil
            // Keeps the Space, whose sign-ins the little window uses.
            case .littleWindow: break
            }
        }
    }
}

private struct RouteRow: View {
    @Binding var route: LinkRoute
    let spaces: [Space]
    var focused: FocusState<UUID?>.Binding
    let remove: () -> Void
    @State private var overRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("URL", systemImage: "link").foregroundStyle(.secondary).fixedSize()
                Picker("Match", selection: $route.match) {
                    ForEach(LinkRoute.Match.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                TextField("Address", text: $route.text, prompt: Text(verbatim: "meet.google.com"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused(focused, equals: route.id)
                Button(role: .destructive, action: remove) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(overRemove ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .onHover { h in withAnimation(Motion.snappy) { overRemove = h } }
                .help("Remove Route")
                .accessibilityLabel("Remove Route")
            }
            HStack(spacing: 8) {
                Label("Open in", systemImage: "arrow.turn.down.right").foregroundStyle(.secondary).fixedSize()
                DestinationPicker(title: String(localized: "Open in"), selection: $route.destination, spaces: spaces)
                if case .space(let id) = route.destination, !spaces.contains(where: { $0.id == id }) {
                    Text("That Space is gone, so this route is skipped.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 26)
        }
        .padding(.vertical, 6)
    }
}

/// A Space, the one in use, or a little window.
private struct DestinationPicker: View {
    let title: String
    @Binding var selection: LinkDestination
    let spaces: [Space]

    var body: some View {
        Picker(title, selection: $selection) {
            if case .space(let id) = selection, !spaces.contains(where: { $0.id == id }) {
                Text("Choose…").tag(selection)
            }
            ForEach(spaces) { s in Label(s.name, systemImage: s.symbol).tag(LinkDestination.space(s.id)) }
            Divider()
            Label("Current Space", systemImage: "scope").tag(LinkDestination.currentSpace)
            Label("Little Window", systemImage: "macwindow").tag(LinkDestination.littleWindow)
        }
        .labelsHidden()
        .fixedSize()
    }
}
