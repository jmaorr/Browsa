import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BrowserCore

/// Space Routing's page in the Library, and its own Settings pane. One switch until it's on; then your routing sets (each a row that opens to
/// its sites), an Add Set menu, and custom rules (one address each). Everything edits in place.
struct SpaceRoutingSettings: View {
    @Environment(Library.self) private var library
    /// The Library's page has its own switch above this.
    var showsSwitch = true
    @State private var importFailed = false

    private var router: SpaceRouter { .shared }
    private var spaces: [Space] { library.regularSpaces }

    var body: some View {
        @Bindable var router = SpaceRouter.shared
        Form {
            if showsSwitch {
                Section {
                    Toggle(isOn: $router.isEnabled) {
                        Text("Open sites in their Space")
                        Text("New tabs for a site, and links to it from other apps, go to its Space. Links you follow inside a tab stay put, and private tabs and Favourites never move.")
                    }
                }
            }
            // In the Library the page shows these (greyed) even while routing is off.
            if router.isEnabled || !showsSwitch {
                Section {
                    ForEach(router.sets.isEmpty && !router.isEnabled ? SpaceRouter.previewSets : router.sets) { set in RouteSetRow(set: set) }
                    addSetMenu
                } header: {
                    Text("Routing sets")
                } footer: {
                    Text("A set is a list of sites and where they open. Add Browsa's, make your own, or import one someone shared.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(router.rules) { rule in RuleRow(rule: rule) }
                    AddRuleRow()
                } header: {
                    Text("Custom rules")
                } footer: {
                    Text("Custom rules win over sets, and a more specific address wins over a shorter one. Little Window is for links from other apps: a tab you open yourself stays where you are. Sign-in and checkout pages always open next to the tab that asked for them.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            router.spacesProvider = { [library] in library.regularSpaces }
            router.prune(keeping: spaces)
        }
        .alert("That file isn't a routing set", isPresented: $importFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Browsa can import a set it exported, or any JSON file with a name and a list of sites.")
        }
    }

    private var addSetMenu: some View {
        Menu {
            Section("From Browsa") {
                ForEach(StarterSet.all) { template in
                    let added = router.hasSet(from: template)
                    Button(added ? "\(template.title) (Added)" : String(localized: "\(template.title) · \(template.patterns.count) sites")) {
                        router.addSet(from: template, space: SpaceRouter.namedSpace(for: template, in: spaces))
                    }
                    .disabled(added)
                }
            }
            Divider()
            Button("Empty Set") { router.addEmptySet(space: library.activeWindow?.currentSpace ?? spaces.first) }
            Button("Import Set…", action: importSet)
        } label: {
            Label("Add Set…", systemImage: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private func importSet() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        if !router.importSet(data) { importFailed = true }
    }
}

/// Where a set or rule opens, as a pop-up: a Space, the one you're in, or a little window.
private struct DestinationPicker: View {
    let spaces: [Space]
    let selection: RouteDestination?
    let onPick: (RouteDestination) -> Void

    /// A Space that's gone reads as nothing chosen.
    private var shown: RouteDestination? {
        if let id = selection?.spaceID, !spaces.contains(where: { $0.id == id }) { nil } else { selection }
    }

    var body: some View {
        Picker("Opens in", selection: Binding(get: { shown }, set: { if let new = $0 { onPick(new) } })) {
            if shown == nil { Text("Choose…").tag(RouteDestination?.none) }
            ForEach(spaces) { s in Label(s.name, systemImage: s.symbol).tag(Optional(RouteDestination.space(s.id))) }
            Divider()
            Label("Current Space", systemImage: "scope").tag(Optional(RouteDestination.currentSpace))
            Label("Little Window", systemImage: "macwindow").tag(Optional(RouteDestination.littleWindow))
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// One routing set. The whole row opens and closes it; the Space and the ··· menu sit on the right.
private struct RouteSetRow: View {
    @Environment(Library.self) private var library
    let set: RouteSet
    @State private var expanded = false
    @State private var renaming = false
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool

    private var router: SpaceRouter { .shared }
    private var spaces: [Space] { library.regularSpaces }

    var body: some View {
        header
        if expanded {
            ForEach(set.sites, id: \.self) { site in
                SiteRow(pattern: site, removeTitle: String(localized: "Remove from \(set.name)")) {
                    Section("Move to Set") {
                        ForEach(router.sets.filter { $0.id != set.id }) { other in
                            Button(other.name) { router.moveSite(site, from: set.id, to: other.id) }
                        }
                        Button("New Set") { router.moveSiteToNewSet(site, from: set.id) }
                    }
                } onRename: { router.renameSite(site, to: $0, in: set.id) } onRemove: { router.removeSite(site, from: set.id) }
                .padding(.leading, 20)
            }
            AddSiteRow(placeholder: String(localized: "Add a site to \(set.name)…")) { router.addSite($0, to: set.id) }
                .padding(.leading, 20)
            if set.differsFromTemplate {
                HStack {
                    Text("Based on Browsa's \(set.template?.title ?? "set")").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Browsa's Version") { router.restoreTemplate(set.id) }.buttonStyle(.borderless)
                }
                .padding(.leading, 20)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "chevron.forward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 10)
            VStack(alignment: .leading, spacing: 1) {
                if renaming {
                    TextField("Name", text: $nameDraft)
                        .textFieldStyle(.plain)
                        .focused($nameFocused)
                        .onSubmit(commitName)
                        .onExitCommand { renaming = false }
                        .onChange(of: nameFocused) { _, on in if !on { commitName() } }
                } else {
                    Text(set.name)
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            .layoutPriority(1)
            Spacer()
            Text("Opens in").foregroundStyle(.secondary)
            DestinationPicker(spaces: spaces, selection: set.destination) { new in router.update(set.id) { $0.destination = new } }
            Menu {
                Button("Rename") { startRename() }
                Button("Duplicate") { router.duplicateSet(set.id) }
                Button("Export…", action: export)
                if set.differsFromTemplate {
                    Button("Restore Browsa's Version") { router.restoreTemplate(set.id) }
                }
                Divider()
                Button("Delete Set", role: .destructive) { router.removeSet(set.id) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 18)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Options for \(set.name)")
        }
        // The whole row opens and closes the set, not just the arrow.
        .contentShape(.rect)
        .onTapGesture { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } }
    }

    private var subtitle: String {
        let count = set.sites.count == 1 ? String(localized: "1 site") : String(localized: "\(set.sites.count) sites")
        if set.destination == nil { return count + String(localized: " · choose where it opens to use it") }
        return count + (set.templateID == nil ? String(localized: " · your set") : "")
    }

    private func startRename() {
        nameDraft = set.name
        renaming = true
        nameFocused = true
    }

    private func commitName() {
        guard renaming else { return }
        renaming = false
        let name = nameDraft.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { router.update(set.id) { $0.name = name } }
    }

    private func export() {
        guard let data = router.export(set.id) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = set.name + ".json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url)
    }
}

/// A custom rule: its address (edited in place), where it opens, and Remove.
private struct RuleRow: View {
    @Environment(Library.self) private var library
    let rule: RouteRule

    private var router: SpaceRouter { .shared }

    var body: some View {
        SiteRow(pattern: rule.pattern, removeTitle: String(localized: "Remove Rule"), trailing: {
            DestinationPicker(spaces: library.regularSpaces, selection: rule.destination) { router.setDestination($0, ofRule: rule.id) }
        }) {
            EmptyView()
        } onRename: { router.renameRule(rule.id, to: $0) } onRemove: { router.remove(rule.id) }
    }
}

/// The last custom-rules row: an address and where it opens; Return adds it.
private struct AddRuleRow: View {
    @Environment(Library.self) private var library
    @State private var draft = ""
    @State private var destination: RouteDestination?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").frame(width: 16).foregroundStyle(.secondary)
            TextField("Add a rule…", text: $draft, prompt: Text("Add an address, like github.com/acme"))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($focused)
                .onSubmit(add)
                .onExitCommand { draft = ""; focused = false }
            DestinationPicker(spaces: library.regularSpaces, selection: destination) { destination = $0 }
            // Where the other rows' ··· sits, so the pickers line up.
            Color.clear.frame(width: 22, height: 18)
        }
        .onAppear {
            guard destination == nil else { return }
            let here = library.activeWindow?.currentSpace
            destination = ((here?.isPrivate == false ? here : nil) ?? library.regularSpaces.first).map { .space($0.id) }
        }
    }

    private func add() {
        guard let destination, !SpaceRouter.clean(draft).isEmpty else { return }
        SpaceRouter.shared.add(pattern: draft, to: destination)
        draft = ""
    }
}

/// A site: its icon and its address, edited right in the row, and a ··· menu with every option
/// in words (also on right-click).
private struct SiteRow<Trailing: View, MoveItems: View>: View {
    let pattern: String
    var removeTitle = String(localized: "Remove")
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder let moveItems: () -> MoveItems
    let onRename: (String) -> Void
    let onRemove: () -> Void
    @State private var hovering = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            FaviconView(url: URL(string: "https://" + RoutePattern.host(of: focused ? draft : pattern)) ?? URL(string: "https://example.com")!,
                        size: 16, letter: pattern)
            // Always a field: click the address and type, Return or clicking away saves, Esc puts it back.
            TextField("Site", text: $draft)
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($focused)
                .onSubmit(commit)
                .onExitCommand { draft = pattern; focused = false }
                .onChange(of: focused) { _, on in if !on { commit() } }
            if focused {
                Text("Return saves · Esc cancels").font(.caption).foregroundStyle(.secondary)
            }
            trailing()
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 18)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Options for \(pattern)")
            .opacity((hovering || TouchInput.shared.isActive) && !focused ? 1 : 0)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .contextMenu { menuItems }
        .onAppear { draft = pattern }
        .onChange(of: pattern) { _, p in draft = p }
    }

    @ViewBuilder private var menuItems: some View {
        Button("Edit Address") { focused = true }
        Divider()
        moveItems()
        Divider()
        Button(removeTitle, role: .destructive, action: onRemove)
    }

    private func commit() {
        let new = draft.trimmingCharacters(in: .whitespaces)
        if new.isEmpty || new == pattern { draft = pattern; return }
        onRename(new)
    }
}

extension SiteRow where Trailing == EmptyView {
    init(pattern: String, removeTitle: String = String(localized: "Remove"), @ViewBuilder moveItems: @escaping () -> MoveItems,
         onRename: @escaping (String) -> Void, onRemove: @escaping () -> Void) {
        self.init(pattern: pattern, removeTitle: removeTitle, trailing: { EmptyView() }, moveItems: moveItems,
                  onRename: onRename, onRemove: onRemove)
    }
}

/// The last row of a set: click, type an address, Return adds it.
private struct AddSiteRow: View {
    let placeholder: String
    let onAdd: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "plus").frame(width: 16).foregroundStyle(.secondary)
            TextField(placeholder, text: $draft, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused($focused)
                .onSubmit {
                    guard !SpaceRouter.clean(draft).isEmpty else { return }
                    onAdd(draft)
                    draft = ""
                }
                .onExitCommand { draft = ""; focused = false }
            if focused {
                Text("Return adds · Esc cancels").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
