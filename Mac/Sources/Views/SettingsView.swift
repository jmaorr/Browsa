import SwiftUI
import CoreAudio
import AppKit
import BrowserCore
import BrowserEngine
import Suggest
import Extensibility
import Account

/// Browsa > Settings (Cmd-,): toolbar tabs in a preferences title bar, like Safari and Mail.
struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = "general"
    @Environment(AccountManager.self) private var account

    struct Pane: Identifiable {
        let id: String
        let title: String
        let symbol: String
    }

    static let panes: [Pane] = [
        Pane(id: "general", title: String(localized: "General"), symbol: "gearshape"),
        Pane(id: "appearance", title: String(localized: "Appearance"), symbol: "circle.lefthalf.filled"),
        Pane(id: "tabs", title: String(localized: "Tabs"), symbol: "macwindow.on.rectangle"),
        Pane(id: "spaces", title: String(localized: "Spaces"), symbol: "square.stack"),
        Pane(id: "privacy", title: String(localized: "Privacy"), symbol: "hand.raised"),
        Pane(id: "accessibility", title: String(localized: "Accessibility"), symbol: "accessibility"),
        Pane(id: "shortcuts", title: String(localized: "Shortcuts"), symbol: "keyboard"),
        // Chat and coding agents. Still "agents": the id is saved, and other places open the pane by it.
        Pane(id: "agents", title: String(localized: "AI"), symbol: "sparkles"),
        Pane(id: "sync", title: String(localized: "Sync"), symbol: "arrow.triangle.2.circlepath"),
        Pane(id: "engine", title: String(localized: "Advanced"), symbol: "gearshape.2"),
    ]

    var body: some View {
        TabView(selection: $tab) {
            ForEach(visiblePanes) { pane in
                paneView(pane.id)
                    .modifier(FitsContent())
                    .tabItem { Label(pane.title, systemImage: pane.symbol) }
                    .tag(pane.id)
            }
        }
        .frame(width: width)
        // Routing moved to the Library (Space Routing).
        .onAppear {
            if tab == "chat" { tab = "agents" }
            if tab == "audio" { tab = "engine" }   // Media & Calls: now in Tabs and Advanced.
            if !visiblePanes.contains(where: { $0.id == tab }) { tab = "general" }
        }
    }

    /// Wide enough for every tab in the toolbar, whatever the language: the ones that don't fit would go
    /// behind a "»".
    private var width: CGFloat {
        let font = NSFont.systemFont(ofSize: 11)
        let tabs = visiblePanes.reduce(CGFloat(0)) { sum, pane in
            sum + max(57, ceil((pane.title as NSString).size(withAttributes: [.font: font]).width) + 15)
        }
        return min(1200, max(660, tabs + 24))
    }

    /// Sync only in a build that can sign in: a Release build without account keys shows no trace of it.
    private var visiblePanes: [Pane] {
        Self.panes.filter { $0.id != "sync" || account.isAvailable }
    }

    @ViewBuilder private func paneView(_ id: String) -> some View {
        switch id {
        case "appearance": AppearanceSettings()
        case "tabs": TabsSettings()
        case "spaces": SpacesSettings()
        case "shortcuts": ShortcutSettings()
        case "privacy": PrivacySettings()
        case "accessibility": AccessibilitySettings()
        case "agents": AISettings()
        case "sync": SyncSettings()
        case "engine": EngineSettings()
        default: GeneralSettings()
        }
    }
}

private struct GeneralSettings: View {
    @Environment(Library.self) private var browser
    @Environment(Updates.self) private var updates
    @State private var isDefault = false
    @State private var importing = false
    @AppStorage(LittleWindowRules.enabledKey) private var linksInLittleWindow = false
    @State private var showsWebApps = false
    @State private var showsRoutes = false
    @AppStorage(Library.opensDownloadsKey) private var opensDownloadsWhenFinished = true
    @AppStorage(SystemScreenshots.key) private var listsSystemScreenshots = true

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section {
                LabeledContent("Default browser") {
                    if isDefault {
                        Label("Browsa is your default browser", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Make Default") { makeDefault() }
                    }
                }
                LabeledContent("Import") {
                    Button("Import from Another Browser…") { importing = true }
                        .sheet(isPresented: $importing) { ImportSheet().environment(browser) }
                }
            }
            Section("Links") {
                Picker("Open links from other apps in", selection: $browser.settings.externalLinksSpaceID) {
                    Text("Current space").tag(UUID?.none)
                    ForEach(browser.regularSpaces) { s in Text(s.name).tag(UUID?.some(s.id)) }
                }
                Toggle(isOn: $linksInLittleWindow) {
                    VStack(alignment: .leading) {
                        Text("Use a little window for them")
                        Text("A small window with just the page. ⌘O keeps it as a tab. Your routes and Space Routing come first.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                EmailLinksRow()
                LabeledContent {
                    let count = AirTrafficControl.shared.routes.count
                    Button(count == 0 ? String(localized: "Set Up…") : "\(count) \(count == 1 ? String(localized: "Route") : String(localized: "Routes"))…") { showsRoutes = true }
                } label: {
                    Text("Air Traffic Control")
                    Text("Send some links to a Space of their own: Google Meet to Work, everything else to a little window.")
                }
                .sheet(isPresented: $showsRoutes) { AirTrafficControlSheet() }
                LabeledContent {
                    Button("Open…") { openLibrary("space-routing") }
                } label: {
                    Text("Space Routing")
                    Text("For sites you open in Browsa itself: each goes to the Space it belongs to.")
                }
            }
            Section("Search") {
                Picker("Search engine", selection: Binding(
                    get: { browser.settings.searchEngine.identifier },
                    set: { identifier in
                        if let engine = SearchEngine.named(identifier, preserving: browser.settings.searchEngine) {
                            browser.settings.searchEngine = engine
                        }
                    })) {
                    ForEach(SearchEngine.allCases, id: \.identifier) { engine in
                        Text(engine.name).tag(engine.identifier)
                    }
                }
                Toggle(isOn: $browser.settings.remoteSuggestions) {
                    VStack(alignment: .leading) {
                        Text("Search suggestions")
                        Text("Sends what you type to the search engine. Never in private tabs.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Downloads") {
                Toggle(isOn: $opensDownloadsWhenFinished) {
                    VStack(alignment: .leading) {
                        Text("Show finished downloads")
                        Text("Opens Downloads beside the page.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $listsSystemScreenshots) {
                    VStack(alignment: .leading) {
                        Text("List screenshots you take")
                        Text("Those from ⇧⌘3, ⇧⌘4 and ⇧⌘5 appear in Downloads, ready to drag onto a page.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: listsSystemScreenshots) { SystemScreenshots.shared.apply() }
            }
            Section("Tools and extensions") {
                LabeledContent {
                    Button("Open Library") { openLibrary() }
                } label: {
                    Text("Library")
                    Text("Turn tools on or off, add extensions, and edit your Boosts and Live Folders.")
                }
            }
            if Updates.isEnabled {
                @Bindable var updates = updates
                Section("Updates") {
                    Toggle("Check automatically", isOn: $updates.checksAutomatically)
                    Toggle("Install automatically", isOn: $updates.installsAutomatically)
                        .disabled(!updates.checksAutomatically)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refreshDefault)
    }

    /// Settings has no browser window of its own, so the Library opens in the one behind it.
    private func openLibrary(_ page: String? = nil) {
        guard let window = browser.windows.first(where: { $0.nsWindow?.isVisible == true }) ?? browser.windows.first else { return }
        window.openLibrary(page)
        window.nsWindow?.makeKeyAndOrderFront(nil)
    }

    private func refreshDefault() {
        let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        isDefault = handler?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    private func makeDefault() {
        Task { @MainActor in
            try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http")
            refreshDefault()
        }
    }
}

/// "Configure" under a main switch: opens to a switch for each part. The word opens it too, not just the arrow.
private struct ConfigureGroup<Content: View>: View {
    @State private var isOpen = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(spacing: 12) { content() }
                .padding(.top, 14)
                .padding(.bottom, 6)
        } label: {
            Text("Configure")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { withAnimation(Motion.snappy) { isOpen.toggle() } }
        }
    }
}

/// One part under Configure: a symbol, its name, a line on what it is, and its switch.
private struct ConfigureToggle: View {
    let title: String
    let detail: String
    let symbol: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// The master Liquid Glass switch, and under it one for each element. The set is kept while the master is
/// off, so turning it on again brings back the same elements.
private struct LiquidGlassSettingsRow: View {
    @Environment(Library.self) private var library

    var body: some View {
        Toggle(isOn: Binding(get: { library.liquidGlass }, set: { library.setLiquidGlassMaster($0) }).animation(Motion.snappy)) {
            Text("Liquid Glass")
            Text("macOS 26 glass on the elements you choose.").font(.caption)
        }
        if library.liquidGlass {
            ConfigureGroup {
                ForEach(LiquidGlassElement.allCases, id: \.self) { element in
                    ConfigureToggle(title: element.title, detail: detail(element), symbol: symbol(element), isOn: Binding(
                        get: { library.liquidGlassConfiguration.selectedElements.contains(element) },
                        set: { library.setLiquidGlass(element, enabled: $0) }
                    ))
                }
            }
        }
    }

    private func detail(_ element: LiquidGlassElement) -> String {
        switch element {
        case .activeTab: String(localized: "The tab you’re on, in the sidebar or the top bar.")
        case .addressBar: String(localized: "The address in the sidebar, and the floating one.")
        case .spaceSwitcher: String(localized: "The row of Spaces at the bottom of the sidebar.")
        case .pinnedTabs: String(localized: "The grid of icons at the top of the sidebar.")
        case .radar: String(localized: "The Radar card, and the agent card above it.")
        }
    }

    private func symbol(_ element: LiquidGlassElement) -> String {
        switch element {
        case .activeTab: "macwindow"
        case .addressBar: "link"
        case .spaceSwitcher: "square.stack"
        case .pinnedTabs: "square.grid.2x2"
        case .radar: "dot.radiowaves.left.and.right"
        }
    }
}

/// How Browsa looks, and where its tabs and address bar go.
private struct AppearanceSettings: View {
    @Environment(Library.self) private var browser
    @AppStorage(BrowsaAppearance.key) private var appearance = ""

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section("Look") {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Appearance")
                        Text("System follows your Mac. A Space can set its own.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    AppearanceCards(value: $appearance)
                }
                // Apply after the selection ring updates; changing every window in the same transaction
                // redraws Settings before the new state is visible.
                .onChange(of: appearance) {
                    let value = appearance
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { BrowsaAppearance.apply(value) }
                }
                LiquidGlassSettingsRow()
            }
            Section("Layout") {
                TabPlacementPicker(selection: $browser.tabLayout)
                if browser.tabLayout == .sidebar {
                    Picker("Sidebar", selection: $browser.tabDensity) {
                        Text("Expanded").tag(TabDensity.comfortable)
                        Text("Collapsed").tag(TabDensity.compact)
                    }
                    .pickerStyle(.segmented)
                }
                if addressPlacements.count == 1 {
                    LabeledContent("Address bar") {
                        Text(addressPlacements[0].title).foregroundStyle(.secondary)
                    }
                } else {
                    Picker("Address bar", selection: $browser.addressBarPlacement) {
                        ForEach(addressPlacements, id: \.self) { placement in
                            Text(placement.title).tag(placement)
                        }
                    }
                    .pickerStyle(.menu)
                }
                Text(addressPlacementDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if browser.addressBarPlacement == .floating {
                    Toggle(isOn: $browser.addressBarAutoHide) {
                        VStack(alignment: .leading) {
                            Text("Auto-hide the handle")
                            Text("It shows when you point at the top of the page, and leaves as you scroll down.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if browser.tabLayout == .sidebar {
                CollapsedSidebarSettings()
            }
        }
        .formStyle(.grouped)
    }

    private var addressPlacements: [AddressBarPlacement] { browser.addressBarPlacements }

    private var addressPlacementDetail: String {
        switch (browser.tabLayout, browser.addressBarPlacement) {
        case (.sidebar, .sidebar):
            String(localized: "Navigation and the address pill stay in the expanded sidebar.")
        case (.sidebar, .top):
            browser.tabDensity == .compact
                ? String(localized: "The collapsed rail keeps navigation and the address pill in the top bar. Choose Expanded above to restore the sidebar, or use its button to hide it.")
                : String(localized: "Navigation and the address pill sit in a top bar above the sidebar and page.")
        case (.top, .top):
            String(localized: "A navigation and address row sits below the tab chips, inside the same top bar.")
        case (.top, .tabBar):
            String(localized: "Press the current tab to edit or copy its address; there is no separate address pill.")
        case (_, .integrated):
            String(localized: "A plain bar across the top of the page, in the page's own colour, with the address and the page's title.")
        case (_, .floating):
            String(localized: "A small handle at the top of the page opens a glass address bar. Pulling the page down past its top does too.")
        default:
            String(localized: "Choose where navigation and the address pill live.")
        }
    }
}

/// How tabs open, age and switch, and what windows share.
private struct TabsSettings: View {
    @Environment(Library.self) private var browser
    @AppStorage(TidyPrompt.key) private var offersToTidy = true
    @AppStorage(Browser.recentTabsKey) private var controlTabRecentOrder = true
    @AppStorage(VideoPiP.autoKey) private var videoPiPOnTabSwitch = true
    @AppStorage(VideoPiP.spaceKey) private var videoPiPOnSpaceSwitch = true

    @AppStorage(AppPreview.key) private var previewsPinnedApps = false

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section("Tabs") {
                Picker("New tabs open", selection: $browser.settings.newTabsBelowCurrent) {
                    Text("At the top").tag(false)
                    Text("Below the current tab").tag(true)
                }
                Picker("Archive tabs after", selection: $browser.settings.archiveAfterHours) {
                    // The one list both apps offer (`ArchiveRules.periods`), so a synced choice is always one
                    // this Mac could have made.
                    ForEach(ArchiveRules.periods) { Text($0.title).tag($0.hours) }
                    // A value the list doesn't have (an older build's, or a later one's) is shown as it is, and
                    // left alone until another is picked.
                    if let other = GeneralSettings.unlistedArchivePeriod(browser.settings.archiveAfterHours) {
                        Text(other).tag(browser.settings.archiveAfterHours)
                    }
                }
                Toggle(isOn: $offersToTidy) {
                    VStack(alignment: .leading) {
                        Text("Offer to tidy old tabs")
                        Text("Once a day at most, when \(TidyPrompt.enough) or more tabs haven’t been used for three days.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $controlTabRecentOrder) {
                    VStack(alignment: .leading) {
                        Text("⌃Tab by recent use")
                        Text("Off, ⌃Tab moves down the sidebar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $browser.tabHoverPreviews) {
                    VStack(alignment: .leading) {
                        Text("Preview tabs on hover")
                        Text("Compact and top tabs start with this on. Rest the pointer briefly to see the page.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $previewsPinnedApps) {
                    VStack(alignment: .leading) {
                        Text("Glance at pinned web apps")
                        Text("Rest the pointer on a pinned or favourite mail, calendar or work app to see it as it is now. A calendar shows your next meeting.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Windows") {
                Toggle(isOn: $browser.windowsShareTabs) {
                    VStack(alignment: .leading) {
                        Text("Share tabs across windows")
                        Text("Every window lists the same Today tabs. A page shows in one window at a time.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Picture in picture") {
                Toggle(isOn: $videoPiPOnTabSwitch) {
                    VStack(alignment: .leading) {
                        Text("Pop out on tab switch")
                        Text("For video playing with sound. It goes back when you return. ⌥⌘P pops out any video.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $videoPiPOnSpaceSwitch) {
                    VStack(alignment: .leading) {
                        Text("Also on Space switch")
                        Text("Off, the video stays in its Space and keeps playing.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!videoPiPOnTabSwitch)
            }
        }
        .formStyle(.grouped)
    }
}

private struct SpacesSettings: View {
    @Environment(Library.self) private var browser
    /// The space being dragged by its handle, how far it has moved, and the slot it would drop into.
    @State private var dragging: UUID?
    @State private var dragOffset: CGFloat = 0
    @State private var target: Int?
    private static let rowHeight: CGFloat = 44

    var body: some View {
        // Reordering is by the handle only, so a click in the name field focuses it straight away (a List
        // makes the whole row draggable and holds every click while it decides). The dragged row lifts and
        // follows the pointer; the rows it passes slide out of its way.
        let spaces = browser.regularSpaces
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 0) {
                    ForEach(Array(spaces.enumerated()), id: \.element.id) { i, space in
                        let lifted = dragging == space.id
                        SpaceEditor(space: space,
                                    onDrag: { drag(space.id, from: i, by: $0, count: spaces.count) },
                                    onDrop: { drop(from: i) })
                            .padding(.horizontal, 12)
                            .frame(height: Self.rowHeight)
                            .background {
                                if lifted {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(.background)
                                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                                }
                            }
                            .offset(y: lifted ? dragOffset : shift(for: i))
                            .zIndex(lifted ? 1 : 0)
                    }
                }
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
                HStack {
                    Button("Export Spaces…", systemImage: "square.and.arrow.up") { browser.exportSpaces() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle)
                        .help("Save your Favourites and every Space as a bookmarks file that any browser can import.")
                    Spacer()
                    Button("Add Space", systemImage: "plus") { browser.addSpace() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.roundedRectangle)
                }
                SharedBetweenSpaces()
                    .padding(.top, 10)
                ProfilesSettings()
                    .padding(.top, 10)
            }
            .padding(20)
        }
    }

    /// How far a row slides to make room for the dragged one.
    private func shift(for i: Int) -> CGFloat {
        guard let id = dragging, let target, let from = browser.regularSpaces.firstIndex(where: { $0.id == id })
        else { return 0 }
        if from < target, i > from, i <= target { return -Self.rowHeight }
        if target < from, i >= target, i < from { return Self.rowHeight }
        return 0
    }

    private func drag(_ id: UUID, from: Int, by y: CGFloat, count: Int) {
        if dragging == nil { dragging = id }
        dragOffset = y
        let next = max(0, min(count - 1, from + Int((y / Self.rowHeight).rounded())))
        if next != target { withAnimation(Motion.snappy) { target = next } }
    }

    private func drop(from: Int) {
        let to = target ?? from
        // Settle the lifted row into its slot, then reorder without animation so nothing jumps.
        withAnimation(Motion.snappy) { dragOffset = CGFloat(to - from) * Self.rowHeight }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) {
                if to != from { browser.moveSpaces(fromOffsets: [from], toOffset: to > from ? to + 1 : to) }
                dragging = nil
                dragOffset = 0
                target = nil
            }
        }
    }
}

private struct SpaceEditor: View {
    @Environment(Library.self) private var browser
    @Bindable var space: Space
    /// The handle's drag: how far it has moved down (negative is up), then the drop.
    let onDrag: (CGFloat) -> Void
    let onDrop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 16, height: 26)
                .contentShape(.rect)
                .help("Drag to reorder")
                .accessibilityHidden(true)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { onDrag($0.translation.height) }
                    .onEnded { _ in onDrop() })
            SpaceIconPicker(symbol: $space.symbol) { browser.scheduleSave() }
            TextField("Name", text: $space.name, prompt: Text("Name"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onSubmit { browser.scheduleSave() }
            SpaceThemeButton(space: space) { browser.scheduleSave() }
                .padding(.horizontal, 4)
            SpaceProfileMenu(space: space)
            DeleteIconButton { browser.deleteSpace(space) }
                .accessibilityLabel("Delete \(space.name)")
                .disabled(browser.regularSpaces.count < 2)
                .help("Delete space and its tabs")
        }
        .onChange(of: space.name) { browser.scheduleSave() }
    }
}

/// A trash can that turns red under the pointer.
private struct DeleteIconButton: View {
    @Environment(\.isEnabled) private var enabled
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let lit = hovering && enabled
        Button(role: .destructive, action: action) {
            Image(systemName: "trash")
                .foregroundStyle(lit ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 26)
                .background(.red.opacity(lit ? 0.15 : 0), in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

/// Which profile's cookies and logins the space uses.
private struct SpaceProfileMenu: View {
    @Environment(Library.self) private var browser
    let space: Space

    var body: some View {
        Menu {
            Picker("Profile", selection: Binding(get: { space.profileID }, set: { browser.setProfile($0, for: space) })) {
                Text("Default").tag(UUID?.none)
                ForEach(browser.settings.profiles) { profile in
                    Text(profile.name).tag(UUID?.some(profile.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("New Profile", systemImage: "plus") {
                let id = browser.addProfile().id
                browser.setProfile(id, for: space)
                browser.renamingProfileID = id
            }
        } label: {
            Label(browser.profileName(space.profileID), systemImage: "person.crop.circle")
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
        .fixedSize()
        .help("Profile: which logins and cookies this space uses")
    }
}

/// What every Space shows, and what stays in one.
private struct SharedBetweenSpaces: View {
    @Environment(Library.self) private var browser
    @AppStorage("keepsFavouritesToSpace") private var keepsFavourites = false

    var body: some View {
        @Bindable var browser = browser
        VStack(alignment: .leading, spacing: 8) {
            Text("Shared between Spaces").font(.headline)
            VStack(spacing: 0) {
                row(String(localized: "Share pinned tabs across Spaces"),
                    String(localized: "Every Space has the same pinned tabs and folders, signed in with that Space's profile. Live Folders stay in their own Space."),
                    isOn: $browser.sharesPinnedTabs)
                Divider().padding(.leading, 12)
                row(String(localized: "Keep new favourites in the Space you add them in"),
                    String(localized: "Otherwise they show in every Space. Right-click a favourite to change one."),
                    isOn: $keepsFavourites)
            }
            .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
        }
    }

    private func row(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

/// Profiles: separate cookies and logins. Spaces pick one; spaces sharing a profile share logins.
private struct ProfilesSettings: View {
    @Environment(Library.self) private var browser
    @State private var deleting: SpaceProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Profiles").font(.headline)
            VStack(spacing: 0) {
                row(icon: "person.crop.circle", spaces: browser.spaces(using: nil)) {
                    Text("Default")
                }
                ForEach(browser.settings.profiles) { profile in
                    Divider().padding(.leading, 40)
                    row(icon: "person.crop.circle.fill", spaces: browser.spaces(using: profile.id)) {
                        ProfileNameField(profile: profile)
                    } trailing: {
                        Button("Delete", role: .destructive) { deleting = profile }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.roundedRectangle)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
            HStack(alignment: .top) {
                Text("Each profile keeps its own cookies, logins and site data, so you can be signed in to different accounts in different spaces. History, favourites, site permissions, Boosts and extensions are shared.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Add Profile", systemImage: "plus") { browser.renamingProfileID = browser.addProfile().id }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle)
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "profile")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Profile", role: .destructive) {
                if let id = deleting?.id { Task { await browser.deleteProfile(id) } }
                deleting = nil
            }
        } message: {
            Text("Its cookies, logins and site data are deleted. Spaces using it switch to the Default profile.")
        }
    }

    private func row<Name: View, Trailing: View>(icon: String, spaces: [Space], @ViewBuilder name: () -> Name,
                                                  @ViewBuilder trailing: () -> Trailing = { EmptyView() }) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            name()
            Spacer()
            Text(spaces.isEmpty ? String(localized: "No spaces") : spaces.map(\.name).joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
            trailing()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
    }
}

/// A profile's name, edited in place and saved as you type. Return leaves the field, so it's
/// clear the name took.
private struct ProfileNameField: View {
    @Environment(Library.self) private var library
    let profile: SpaceProfile
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: Binding(get: { profile.name }, set: { library.renameProfile(profile.id, to: $0) }),
                  prompt: Text("Name"))
            .textFieldStyle(.roundedBorder)
            .labelsHidden()
            .frame(maxWidth: 180)
            .focused($focused)
            .onSubmit { focused = false }
            // A profile just added starts with its name selected, to type over.
            .onAppear { if library.renamingProfileID == profile.id { startEditing() } }
            .onChange(of: library.renamingProfileID) { _, id in if id == profile.id { startEditing() } }
    }

    private func startEditing() {
        library.renamingProfileID = nil
        // After the row is on screen: focus the field, then select its text.
        DispatchQueue.main.async {
            focused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }
}

/// The space's icon as a small square well; clicking it opens a grid of icons to pick from.
private struct SpaceIconPicker: View {
    @Binding var symbol: String
    let onPick: () -> Void
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 26, height: 26)
                .background(.quaternary.opacity(hovering || open ? 1 : 0.6), in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Change icon")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 8), spacing: 4) {
                ForEach(SpacePalette.symbols, id: \.self) { s in
                    Button {
                        symbol = s
                        onPick()
                        open = false
                    } label: {
                        Image(systemName: s)
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                            .background(s == symbol ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.clear),
                                        in: .rect(cornerRadius: 6, style: .continuous))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            }
            .frame(width: 8 * 28 + 7 * 4 + 20, height: 280)
        }
    }
}

private struct PrivacySettings: View {
    @Environment(Library.self) private var browser
    @State private var clearing = false
    @State private var confirmsHistory = false
    @State private var confirmsData = false

    /// Something that's always on.
    private func protection(_ title: String, _ detail: String) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("On").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        @Bindable var browser = browser
        Form {
            Section {
                protection(String(localized: "Cross-site cookies and tracking"), String(localized: "WebKit blocks other sites’ cookies, and learns on this Mac which sites follow you."))
                Toggle(isOn: $browser.protectsPrivateWindows) {
                    VStack(alignment: .leading) {
                        Text("Extra protection in private windows")
                        Text("Always blocks known trackers and takes tracking codes out of links.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle(isOn: $browser.asksBeforeHTTP) {
                    VStack(alignment: .leading) {
                        Text("Ask before opening unencrypted sites")
                        Text("Browsa always tries a secure connection first.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker(selection: $browser.lookupService) {
                    Text("Off").tag(LookupService?.none)
                    Divider()
                    ForEach(LookupService.allCases) { Text($0.title).tag(LookupService?.some($0)) }
                } label: {
                    VStack(alignment: .leading) {
                        Text("Encrypted site lookups")
                        Text("Hides the sites you look up from your network. The service you pick sees them instead.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if browser.lookupService != nil {
                    Text("Sites that only open on a work or hotel network may not load. A VPN extension does its own lookups.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                protection(String(localized: "New extensions see nothing until you click them"), String(localized: "Change it for each extension in the Library."))
            } header: {
                Text("Protection")
            } footer: {
                Text("A blocked tracker is never contacted, so it doesn’t see your IP address. Sites you visit do.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Blocking") {
                Toggle("Block ads and trackers", isOn: $browser.settings.blockContent)
                if browser.settings.blockContent {
                    ForEach(FilterGroup.allCases) { group in
                        Toggle(isOn: Binding(
                            get: { browser.settings.filterGroups.contains(group) },
                            set: { on in
                                if on { browser.settings.filterGroups.insert(group) } else { browser.settings.filterGroups.remove(group) }
                            })) {
                            VStack(alignment: .leading) {
                                Text(group.title)
                                Text(group.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.leading, 12)
                    }
                    HStack(spacing: 12) {
                        Text("Filter lists")
                            .layoutPriority(2)
                        Spacer(minLength: 12)
                        if browser.filterStatus.isUpdating {
                            ProgressView().controlSize(.small)
                        } else if let date = browser.filterStatus.lastUpdated {
                            Text("\(browser.filterStatus.ruleCount.formatted()) rules, updated \(date.formatted(.relative(presentation: .named)))")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .layoutPriority(0)
                        } else {
                            Text("Starter list")
                                .foregroundStyle(.secondary)
                                .layoutPriority(0)
                        }
                        Button("Update Now") { Task { await browser.updateFilters(force: true) } }
                            .disabled(browser.filterStatus.isUpdating)
                            .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity)
                    if let error = browser.filterStatus.error {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                Toggle("Decline cookie banners", isOn: $browser.settings.declineCookieBanners)
                Toggle("Remove tracking from links", isOn: $browser.settings.cleanLinks)
                Toggle(isOn: $browser.globalPrivacyControl) {
                    VStack(alignment: .leading) {
                        Text("Global Privacy Control")
                        Text("Asks sites not to sell or share your data.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !browser.settings.blockingDisabledHosts.isEmpty {
                Section("Blockers off for") {
                    ForEach(browser.settings.blockingDisabledHosts.sorted(), id: \.self) { host in
                        HStack {
                            Text(host)
                            Spacer()
                            Button("Remove") { browser.settings.blockingDisabledHosts.remove(host) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            Section {
                SystemNotificationsRow()
            } header: {
                Text("Notifications")
            } footer: {
                Text("Sites ask first. macOS must also allow Browsa.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !browser.settings.sitePermissions.isEmpty {
                Section("Site permissions") {
                    ForEach(browser.settings.sitePermissions.keys.sorted(), id: \.self) { host in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(host)
                                Text(summary(browser.settings.sitePermissions[host] ?? [:]))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Forget") { browser.forgetPermissions(for: host) }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            Section {
                Toggle(isOn: $browser.settings.allowLocalCertificateErrors) {
                    VStack(alignment: .leading) {
                        Text("Allow local certificate errors")
                        Text("For routers and home devices with their own certificates: private addresses and .local names.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(browser.settings.certificateExceptions.keys.sorted(), id: \.self) { site in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(site.hasSuffix(":443") ? String(site.dropLast(4)) : site)
                            Text("Certificate trusted with Visit Anyway").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Forget") { browser.settings.certificateExceptions[site] = nil }
                            .buttonStyle(.borderless)
                    }
                }
            } header: {
                Text("Certificates")
            }
            Section {
                Toggle("Clear data on quit", isOn: $browser.clearDataOnQuit)
                Button("Clear History…", role: .destructive) { confirmsHistory = true }
                    .confirmationDialog("Clear your history?", isPresented: $confirmsHistory) {
                        Button("Clear History", role: .destructive) {
                            Task { await browser.clearHistory(bySettings: true); browser.activeWindow?.showToast(String(localized: "History cleared")) }
                        }
                    } message: {
                        Text(browser.syncCoordinator == nil ? String(localized: "Your archived tabs go too. This can’t be undone.") : String(localized: "Your archived tabs go too, here and on your other devices. This can’t be undone."))
                    }
                Button(clearing ? String(localized: "Clearing…") : String(localized: "Clear Cookies and Website Data…"), role: .destructive) { confirmsData = true }
                    .disabled(clearing)
                    .confirmationDialog("Clear all cookies and website data?", isPresented: $confirmsData) {
                        Button("Clear Website Data", role: .destructive) {
                            clearing = true
                            Task {
                                await browser.clearWebsiteData()
                                clearing = false
                                browser.activeWindow?.showToast(String(localized: "Website data cleared"))
                            }
                        }
                    } message: { Text("You’ll be signed out of every site. This can’t be undone.") }
            } header: {
                Text("Clear data")
            } footer: {
                Text("On quit, clears history and website data, which signs you out of sites.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private static func title(_ permission: EnginePermission) -> String {
        switch permission {
        case .camera: String(localized: "Camera")
        case .microphone: String(localized: "Microphone")
        case .cameraAndMicrophone: String(localized: "Camera and microphone")
        case .location: String(localized: "Location")
        case .notifications: String(localized: "Notifications")
        case .screen: String(localized: "Screen sharing")
        }
    }

    private func summary(_ perms: [String: Bool]) -> String {
        var perms = perms
        // A combined camera-and-mic answer covers the single ones saved alongside it.
        if let both = perms[EnginePermission.cameraAndMicrophone.rawValue] {
            for single in [EnginePermission.camera, .microphone] where perms[single.rawValue] == both {
                perms[single.rawValue] = nil
            }
        }
        var parts: [String] = perms.filter { !TabController.isOpenAppKey($0.key) }.sorted { $0.key < $1.key }.map { k, v in
            if k == Library.soundKey { return String(localized: "Sound off") }
            let name = EnginePermission(rawValue: k).map(Self.title) ?? k
            return "\(name): \(v ? String(localized: "Allowed") : String(localized: "Denied"))"
        }
        // Open-in-app answers: Always Open or Don't Open.
        for (scheme, open) in TabController.openAppAnswers(perms).sorted(by: { $0.key < $1.key }) {
            let app = TabController.appName(forScheme: scheme)
            parts.append(open ? String(localized: "Always opens in \(app)") : String(localized: "Doesn't open \(app)"))
        }
        return parts.isEmpty ? String(localized: "Asks before opening apps") : parts.joined(separator: ", ")
    }
}

/// The call audio part of Settings › Advanced. The Browsa Audio Engine is Browsa's own WebKit with call audio built in (echo removal, noise
/// reduction, a steady mic level), on by default where this Mac can run it (Mac/Sources/PatchedWebKit.swift). Off, or
/// where it can't run, calls use WebKit's default audio engine (Apple's, as in Safari). The engine is chosen when Browsa starts.
private struct CallAudioSections: View {
    /// What the next launch will do (the running one was decided at launch).
    @State private var engineOn = PatchedWebKit.enabled
    #if DEBUG || BROWSA_CALL_RECORDING
    @State private var recordCalls = CallRecordings.enabled
    @State private var recordingCount = 0
    @State private var confirmDelete = false
    #endif

    var body: some View {
        Group {
            Section {
                // Where it can't run, the switch shows off (greyed out) whatever the saved choice is.
                Toggle(isOn: PatchedWebKit.engineAvailable ? $engineOn : .constant(false)) {
                    HStack {
                        Text("Browsa Audio Engine")
                        Spacer()
                        Text("Model Intelligence v1.1")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                    .onChange(of: engineOn) { _, on in PatchedWebKit.enabled = on }
                    .disabled(!PatchedWebKit.engineAvailable)
                if let note = PatchedWebKit.engineNote(wantsOn: engineOn) {
                    Text(note).foregroundStyle(.secondary)
                }
            } header: {
                Text("Calls")
            } footer: {
                Text("Better echo and noise cancellation on calls. Off uses WebKit's own audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            #if DEBUG || BROWSA_CALL_RECORDING
            // Development and the local daily build only: compiled out of release builds.
            if PatchedWebKit.isActive {
                Section {
                    Toggle("Record calls for tuning", isOn: $recordCalls)
                        .onChange(of: recordCalls) { _, on in CallRecordings.enabled = on }
                    HStack {
                        Text(recordingCount == 0 ? String(localized: "No recordings") : recordingCount == 1 ? String(localized: "1 recording") : String(localized: "\(recordingCount) recordings"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show") { CallRecordings.reveal() }
                        Button("Delete…") { confirmDelete = true }.disabled(recordingCount == 0)
                    }
                } header: {
                    Text("Development")
                } footer: {
                    Text("Saves each call's audio on this Mac: your microphone, what the call played through your speakers and what Browsa sent, up to \(CallRecordings.minutesPerCall) minutes per call, the newest \(CallRecordings.keep) calls kept. For measuring echo and tuning; nothing is uploaded. Starts with the next launch of Browsa.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .confirmationDialog("Move all call recordings to the Trash?", isPresented: $confirmDelete) {
                    Button("Move to Trash", role: .destructive) { CallRecordings.deleteAll(); recordingCount = CallRecordings.recordings.count }
                }
            }
            #endif
        }
        #if DEBUG || BROWSA_CALL_RECORDING
        .onAppear { recordingCount = CallRecordings.recordings.count }
        #endif
    }
}

/// Settings › Advanced: which engine is running, and the switches only some people want.
private struct EngineSettings: View {
    @Environment(Library.self) private var browser

    @AppStorage(LocalSites.key) private var developerModeOnLocalhost = true

    var body: some View {
        let info = browser.engine.info
        Form {
            Section {
                LabeledContent("Web engine", value: "\(info.name) (\(info.version))")
            }
            if info.capabilities.contains(.webExtensions) {
                Section {
                    Toggle("Safari extensions", isOn: Bindable(browser).useSafariExtensions)
                } footer: {
                    Text("Experimental. Most need their app, which Browsa can't run. The Library has Chrome Web Store versions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if info.capabilities.contains(.developerTools) {
                Section {
                    Toggle("Show Inspect Element", isOn: Bindable(browser).developerTools)
                    Toggle(isOn: $developerModeOnLocalhost) {
                        VStack(alignment: .leading) {
                            Text("Developer mode on localhost")
                            Text("Sites on this Mac show their whole address, with developer tools beside it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("In the right-click menu on pages.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            CallAudioSections()
        }
        .formStyle(.grouped)
    }
}

// MARK: - Extensions

/// What an extension will be able to do, in plain words, before it runs. Laid out like a macOS
/// alert: icon and question centred, the details in a card that scrolls when they run long, and two
/// large rounded glass buttons side by side.
struct AddExtensionSheet: View {
    let preview: Library.ExtensionPreview
    let add: (ExtensionSiteAccess) -> Void
    let cancel: () -> Void
    /// Nothing until you click it, unless you say so here.
    @State private var access = ExtensionSiteAccess.whenClicked

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                ExtensionIcon(image: preview.icon, size: 64)
                    .padding(.bottom, 4)
                Text("Add \u{201C}\(preview.item.name)\u{201D} to Browsa?")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(preview.item.source.label) · Version \(preview.item.version)")
                    .font(.callout).foregroundStyle(.secondary)
                if preview.item.source.isFromStore { VerifiedTag(isVerified: preview.isVerified) }
            }
            if !preview.permissions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("It will be able to").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    ViewThatFits(in: .vertical) {
                        permissionList
                        ScrollView { permissionList }.scrollIndicators(.automatic)
                    }
                    .frame(maxHeight: 240)
                    .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
                }
            }
            if !preview.manifest.hostPermissions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Sites it can see") { SiteAccessPicker(access: $access) }
                    Text(access.detail + (access == .whenClicked ? String(localized: " Password managers and blockers need every site to work by themselves.") : ""))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
            if preview.item.id == OnePasswordSetup.catalogID { OnePasswordTip() }
            if preview.item.source.isFromStore {
                Text("Browsa keeps it up to date, and asks again if an update wants more.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button(action: cancel) { Text("Not Now").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button { add(access) } label: { Text("Add Extension").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
        }
        .padding(24)
        .frame(width: 400)
    }

    private var permissionList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(preview.permissions, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: line.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(line.text).fixedSize(horizontal: false, vertical: true)
                        if !line.sites.isEmpty {
                            Text(line.sites.joined(separator: "\n"))
                                .font(.caption).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An extension's own icon, or a puzzle piece while it has none.
struct ExtensionIcon: View {
    let image: NSImage?
    var size: CGFloat = 32

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: size * 0.5))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.quaternary, in: .rect(cornerRadius: size * 0.22))
        }
    }
}

/// "Works in Browsa" for extensions checked end to end, a quieter "Not tested in Browsa yet" otherwise.
struct VerifiedTag: View {
    let isVerified: Bool

    var body: some View {
        // Only the seal carries the colour; the words stay in the normal label colour on a neutral
        // capsule, so they read in light and dark mode (green on green didn't).
        Label {
            Text(isVerified ? String(localized: "Works in Browsa") : String(localized: "Not tested in Browsa yet"))
                .foregroundStyle(isVerified ? Color.primary : Color.secondary)
        } icon: {
            Image(systemName: isVerified ? "checkmark.seal.fill" : "questionmark.circle")
                .foregroundStyle(isVerified ? Color.green : Color.secondary)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(.quaternary, in: .capsule)
    }
}

// MARK: - Agents

/// Coding agents over MCP: on or off, how to connect, which sites they may act on.
/// Settings › AI: chat about the page you're on, then the coding agents that can use the browser.
private struct AISettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { AIFeature.anyOn(in: library) }, set: { AIFeature.setAll($0, in: library) })) {
                    Text("AI features")
                    Text(AIFeature.anyOn(in: library) ? String(localized: "Turn this off and nothing in Browsa uses AI.") : String(localized: "Everything that uses AI is off.")).font(.caption)
                }
                if AIFeature.anyOn(in: library) {
                    ConfigureGroup {
                        ForEach(AIFeature.allCases) { feature in
                            ConfigureToggle(title: feature.title, detail: feature.detail, symbol: feature.symbol,
                                            isOn: Binding(get: { feature.isOn(in: library) }, set: { feature.set($0, in: library) }))
                        }
                    }
                }
            }
            if AIFeature.agents.isOn(in: library) { AgentSettingsSections() }
        }
        .formStyle(.grouped)
        .animation(Motion.snappy, value: AIFeature.allCases.map { $0.isOn(in: library) })
        // What each agent has: added, with which token. Again when agents are turned on.
        .task(id: library.agents.isEnabled) { if library.agents.isEnabled { await library.agents.refreshSetup() } }
    }
}

private struct AgentSettingsSections: View {
    @Environment(Library.self) private var library
    @State private var revealToken = false
    private var agents: AgentBridge { library.agents }

    var body: some View {
        Group {
            Section {
                LabeledContent("Status", value: agents.problemDescription ?? (agents.isRunning ? String(localized: "Ready on port \(String(AgentBridge.port))") : String(localized: "Starting…")))
            } header: {
                Text("Coding agents")
            } footer: {
                Text("Claude Code, Codex, Grok Build and others connect over MCP, from this Mac only. They work in their own Agent space and ask before touching your tabs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if agents.isEnabled {
                Section {
                    if let at = agents.lastRejected { AgentRejectedNote(at: at) }
                    ForEach(AgentClient.allCases) { AgentSettingsRow(client: $0, agents: agents) }
                } header: {
                    Text("Connect your agent")
                } footer: {
                    Text("Add sets up the agent, token included. Connected ticks on its first session.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("URL") {
                        HStack(spacing: 8) {
                            Text(agents.endpoint).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            CopyCapsule(title: String(localized: "Copy"), text: agents.endpoint, systemStyle: true).controlSize(.small)
                        }
                    }
                    LabeledContent("Header") {
                        HStack(spacing: 8) {
                            // Shown, it takes as many lines as it needs: a token cut short is no use to read or select.
                            Text("Authorization: Bearer " + (revealToken ? agents.token : String(repeating: "•", count: 8)))
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(revealToken ? nil : 1)
                                .fixedSize(horizontal: !revealToken, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            Button(revealToken ? String(localized: "Hide") : String(localized: "Show")) { revealToken.toggle() }
                                .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle).controlSize(.small)
                                .fixedSize()
                            CopyCapsule(title: String(localized: "Copy"), text: "Authorization: Bearer \(agents.token)", systemStyle: true).controlSize(.small)
                        }
                    }
                } header: {
                    Text("Any other agent")
                } footer: {
                    HStack(spacing: 4) {
                        Text("Anything that speaks MCP over HTTP works, from this Mac only.")
                        Link("Help connecting", destination: URL(string: "https://browsa.app/mac/developers/#connect")!)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text(agents.allowedTabCount == 0 ? String(localized: "None of your tabs") : agents.allowedTabCount == 1 ? String(localized: "1 of your tabs") : String(localized: "\(agents.allowedTabCount) of your tabs"))
                    if agents.grants.contains(.yourTabs) { Text("The list of your open tabs") }
                    if !agents.grants.isEmpty { Button("Forget All") { agents.forgetGrants() }.buttonStyle(.glass).buttonBorderShape(.capsule) }
                } header: {
                    Text("Allowed until you quit")
                } footer: {
                    Text("The Agent space is the agent's own and never asks. Your own tabs ask first, in the Agents panel.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}


// MARK: - Shortcuts

/// Settings › Shortcuts: a preset (Browsa's keys or another browser's), then any key you like.
private struct ShortcutSettings: View {
    private var shortcuts: Shortcuts { Shortcuts.shared }
    /// What the last recording did to another action ("Taken from Pin Tab").
    @State private var notes: [ShortcutAction: String] = [:]

    var body: some View {
        // One scrolling form, so the pane fits the window at any height. The preset sits on its own
        // at the top, not boxed like a setting.
        Form {
            Section {
                VStack(spacing: 8) {
                    Picker("Preset", selection: Binding(get: { shortcuts.preset }, set: { p in
                        notes = [:]
                        shortcuts.usePreset(p)
                    })) {
                        ForEach(ShortcutPreset.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    // Large is the macOS 26 capsule in Liquid Glass; regular is the older squared control.
                    .controlSize(.large)
                    .fixedSize()
                    Text(shortcuts.preset.summary + String(localized: " Changing the preset clears the keys you've changed."))
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            ForEach(ShortcutAction.Group.allCases) { group in
                Section(group.title) {
                    ForEach(ShortcutAction.allCases.filter { $0.group == group }) { action in
                        row(action)
                    }
                }
            }
            Section {
                LabeledContent("Always") {
                    Text("⌘1–9 tabs · ⌃1–9 spaces · ⌃⇥ next tab · ⌘+ ⌘− ⌘0 zoom")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                HStack {
                    Text("Click a shortcut, then press the keys. Delete removes it, Esc cancels.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Preset") { notes = [:]; shortcuts.resetAll() }
                        .disabled(!shortcuts.hasChanges)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ action: ShortcutAction) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                ShortcutRecorder(action: action) { message in
                    notes = [:]
                    if let message { notes[action] = message }
                }
                Button { notes[action] = nil; shortcuts.reset(action) } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .help("Use the preset's key")
                .opacity(shortcuts.isCustom(action) ? 1 : 0)
                .disabled(!shortcuts.isCustom(action))
            }
        } label: {
            Text(action.title)
            if let note = notes[action] {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The key field: shows the action's keys, and records new ones while it's on.
private struct ShortcutRecorder: View {
    let action: ShortcutAction
    /// Called after recording, with a line to show under the row, if any.
    let recorded: (String?) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    private var shortcuts: Shortcuts { Shortcuts.shared }

    var body: some View {
        Button { recording ? stop() : start() } label: {
            Text(label)
                .foregroundStyle(recording || shortcuts.keys(for: action).isEmpty ? .secondary : .primary)
                .frame(minWidth: 96)
        }
        .buttonStyle(.bordered)
        .tint(recording ? .accentColor : nil)
        .accessibilityLabel("\(action.title) shortcut")
        .accessibilityValue(label)
        .onDisappear(perform: stop)
    }

    private var label: String {
        if recording { return String(localized: "Type Shortcut") }
        let keys = shortcuts.keys(for: action)
        return keys.isEmpty ? String(localized: "None") : keys.map(\.display).joined(separator: "  ")
    }

    private func start() {
        guard monitor == nil else { return }
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags.isEmpty, event.keyCode == 53 { stop(); return }                         // Esc
        if flags.isEmpty, event.keyCode == 51 || event.keyCode == 117 {                  // Delete
            shortcuts.set(action, to: nil)
            recorded(nil)
            stop()
            return
        }
        // A shortcut needs ⌘ or ⌃, so typing on a page never sets one off.
        guard let combo = KeyCombo(event: event),
              !combo.modifiers.isDisjoint(with: [.command, .control]) else { NSSound.beep(); return }
        if let owner = KeyCombo.reserved[combo] {
            recorded(String(localized: "\(combo.display) is kept for \(owner)"))
            stop()
            return
        }
        let taken = shortcuts.set(action, to: combo)
        recorded(taken.map { String(localized: "Taken from \($0.title)") })
        stop()
    }
}

/// Sizes a pane's scrolling form to its content, so the Settings window grows and shrinks with
/// each tab like Safari's does, and only scrolls once a pane is taller than most screens allow.
private struct FitsContent: ViewModifier {
    var maxHeight: CGFloat = 640
    @State private var height: CGFloat?

    func body(content: Content) -> some View {
        content
            // Content height only: the insets change as the window resizes, and counting them
            // fed each resize back into the next until AppKit gave up and crashed.
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height.rounded(.up) } action: { _, h in
                let next = min(max(h, 120), maxHeight)
                if abs(next - (height ?? 0)) > 1 { height = next }
            }
            .frame(height: height ?? 420)
    }
}

/// Whether macOS lets Browsa show notifications, with a way to turn them on: macOS asks only once, so someone
/// who missed or skipped that question can't turn sites' notifications on from Browsa alone.
private struct SystemNotificationsRow: View {
    private enum Status { case checking, notAsked, on, off }
    @State private var status = Status.checking

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("Notifications from Browsa")
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch status {
            case .checking:
                EmptyView()
            case .notAsked:
                Button("Turn On") {
                    Task { _ = await SiteNotifications.shared.askSystem(); await refresh() }
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
            case .off:
                Button("Open System Settings") { SiteNotifications.openSystemSettings() }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
            case .on:
                Button("System Settings") { SiteNotifications.openSystemSettings() }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
        }
        .task { await refresh() }
        // Back from System Settings: show the new answer.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var caption: String {
        switch status {
        case .checking: ""
        case .notAsked: String(localized: "Not turned on yet")
        case .on: String(localized: "On in macOS")
        case .off: String(localized: "Off in macOS, so sites you allow can't notify you")
        }
    }

    private func refresh() async {
        status = switch await SiteNotifications.shared.isAllowedBySystem() {
        case nil: .notAsked
        case true?: .on
        case false?: .off
        }
    }
}

extension GeneralSettings {
    /// The archive-after choices, the same on the Mac and iOS.
    static let listedArchiveHours: [Double] = ArchiveRules.periods.map(\.hours)

    /// A name for a synced archive-after value the Mac's list doesn't offer, or nil if the list has it.
    static func unlistedArchivePeriod(_ hours: Double) -> String? {
        guard !listedArchiveHours.contains(hours) else { return nil }
        if let period = ArchiveRules.periods.first(where: { $0.hours == hours }) { return period.title }
        guard let whole = ArchiveRules.wholeHours(hours) else { return String(localized: "Never") }
        return whole % 24 == 0 && whole >= 48 ? String(localized: "\(whole / 24) days") : (whole == 1 ? String(localized: "1 hour") : String(localized: "\(whole) hours"))
    }
}

/// What the collapsed sidebar (the rail) shows, chosen apart from the expanded sidebar: the rail is
/// narrow, so you may want only some of it there.
private struct CollapsedSidebarSettings: View {
    // Settings windows carry the Library, not a window's Browser.
    @Environment(Library.self) private var library
    @AppStorage(RailShows.favoritesKey) private var favorites = true
    @AppStorage(RailShows.agentKey) private var agent = true
    @AppStorage(RailShows.downloadsKey) private var downloads = true
    @AppStorage(RailShows.hiddenToolsKey) private var hiddenTools = ""

    var body: some View {
        Section {
            Toggle("Favourites", isOn: $favorites)
            Toggle("Agent controls", isOn: $agent)
            ForEach(library.workbench.sidebarTools) { tool in
                Toggle(tool.title, isOn: Binding(
                    get: { !RailShows.hidden(hiddenTools).contains(tool.id) },
                    set: { hiddenTools = RailShows.setting(tool.id, shown: $0, in: hiddenTools) }
                ))
            }
            Toggle("Side panel button", isOn: $downloads)
        } header: {
            Text("Collapsed sidebar shows")
        } footer: {
            Text("Separate from the expanded sidebar. Tools appear here only when they're in the sidebar.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
