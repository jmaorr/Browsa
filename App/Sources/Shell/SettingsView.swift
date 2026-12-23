import SwiftUI
import BrowserCore
import Suggest
import Account
import SyncWiring

struct SettingsView: View {
    @Environment(BrowserState.self) private var browser
    @Environment(AccountManager.self) private var account
    @Environment(SyncCoordinator.self) private var sync: SyncCoordinator?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppearanceChoice.key) private var appearance = AppearanceChoice.automatic
    @State private var braveKey = ""
    @State private var confirmClearHistory = false
    @State private var confirmClearWebsiteData = false

    private func groupBinding(_ group: FilterGroup) -> Binding<Bool> {
        Binding {
            browser.settings.filterGroups.contains(group)
        } set: { on in
            if on { browser.settings.filterGroups.insert(group) } else { browser.settings.filterGroups.remove(group) }
        }
    }

    @ViewBuilder private var filterStatusRow: some View {
        let status = browser.filterStatus
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if status.isUpdating {
                    Text("Updating filters…")
                } else if let last = status.lastUpdated {
                    Text("\(status.ruleCount.formatted()) rules")
                    Text("Updated \(last.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Using the built-in starter list")
                    Text("Full filters download on Wi-Fi or cellular in the background.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error = status.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if status.isUpdating {
                ProgressView()
            } else {
                Button("Update") { Task { await browser.updateFilters() } }
                    .buttonStyle(.borderless)
            }
        }
    }

    private enum EngineChoice: String, CaseIterable, Identifiable {
        case google = "Google", duckDuckGo = "DuckDuckGo", brave = "Brave"
        var id: String { rawValue }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        @Bindable var browser = browser
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("Automatic follows your device. Websites with a dark mode follow this too.")
                }

                Section {
                    Picker("Search engine", selection: engineBinding) {
                        ForEach(EngineChoice.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if case .brave = browser.settings.searchEngine {
                        SecureField("Brave Search API key", text: $braveKey)
                            .onSubmit { browser.settings.searchEngine = .brave(apiKey: braveKey) }
                    }
                    Toggle("Search suggestions", isOn: $browser.settings.remoteSuggestions)
                } header: {
                    Text("Search")
                } footer: {
                    Text("Outside private tabs, search suggestions send what you type to \(SuggestEngine.defaultSources(for: browser.settings.searchEngine).map(\.displayName).formatted(.list(type: .and))). Favourites, history, open tabs and the built-in list of popular sites are always matched on the device.")
                }

                LayoutSettings()

                Section {
                    Toggle("Desktop sites when unfolded", isOn: $browser.settings.desktopSitesWhenUnfolded)
                    if browser.adaptiveDarkModeAvailable {
                        Toggle("Adaptive Dark Mode", isOn: $browser.settings.adaptiveDarkMode)
                    }
                    NavigationLink("Website settings") { WebsiteSettingsView() }
                } header: {
                    Text("Websites")
                } footer: {
                    Text("On the inner display, pages ask for the desktop version like iPad Safari. Folded, they get the mobile version. On an iPhone that folds, the page you're on loads again to match, unless you're typing, on a call or playing something."
                         + (browser.adaptiveDarkModeAvailable ? " Adaptive Dark Mode shows light websites in dark colours when Browsa is dark, as Safari does. Sites with their own dark mode are left alone." : ""))
                }

                Section("Tabs") {
                    Picker("Archive today tabs after", selection: $browser.settings.archiveAfterHours) {
                        ForEach(ArchiveRules.periods) { Text($0.title).tag($0.hours) }
                    }
                    Picker("New tabs open", selection: $browser.settings.newTabsBelowCurrent) {
                        Text("At the top").tag(false)
                        Text("Below the current tab").tag(true)
                    }
                    Picker("Links from other apps open in", selection: $browser.settings.externalLinksSpaceID) {
                        Text("Current space").tag(UUID?.none)
                        ForEach(browser.regularSpaces) { s in Text(s.name).tag(Optional(s.id)) }
                    }
                }

                Section {
                    Toggle("Block ads and trackers", isOn: $browser.settings.blockContent)
                    if browser.settings.blockContent {
                        ForEach(FilterGroup.allCases) { group in
                            Toggle(isOn: groupBinding(group)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                    Text(group.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        filterStatusRow
                    }
                    Toggle("Decline cookie banners", isOn: $browser.settings.declineCookieBanners)
                    Toggle("Remove tracking from links", isOn: $browser.settings.cleanLinks)
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Uses AdGuard's filter lists, refreshed every few days, and DuckDuckGo's cookie-banner engine, which picks \"reject\" for you. Removing tracking strips tags like utm_source and fbclid from links you open and copy. Switch everything off for one site from its page menu.")
                }

                Section {
                    ForEach(browser.regularSpaces) { space in
                        NavigationLink { SpaceSettingsPage(space: space) } label: {
                            Label {
                                Text(space.name)
                            } icon: {
                                Image(systemName: space.symbol).foregroundStyle(SpacePalette.color(for: space))
                            }
                        }
                    }
                    .onMove { browser.moveSpaces(fromOffsets: $0, toOffset: $1) }
                    Button("Add Space", systemImage: "plus") { browser.addSpace() }
                    Toggle("Hide Private when empty", isOn: $browser.settings.hidesEmptyPrivateSpace)
                } header: {
                    Text("Spaces")
                } footer: {
                    Text("Drag to reorder. Private always comes last. Hidden, it comes back while you have private tabs open.")
                }

                Section {
                    Button("Clear History", role: .destructive) { confirmClearHistory = true }
                    Button("Clear Cookies and Site Data", role: .destructive) { confirmClearWebsiteData = true }
                } footer: {
                    Text("Clearing cookies and site data signs you out of websites.")
                }

                // Only in a build that can sign in: a Release build without account keys shows no trace of Sync.
                if account.isAvailable {
                    Section {
                        NavigationLink {
                            SyncSettingsView().environment(account)
                        } label: {
                            LabeledContent("Sync", value: SyncSettingsView.summary(account.status))
                        }
                    }
                }

                Section("About") {
                    Link("Privacy Policy", destination: URL(string: "https://browsa.app/privacy/")!)
                    Link("Contact", destination: URL(string: "mailto:hello@orriginal.me")!)
                    LabeledContent("Version", value: Self.version)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Clear all browsing history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) {
                    Task {
                        await browser.history.clearAll()
                        // With Sync on, the other devices clear theirs too. Nil with Sync off.
                        sync?.historyCleared()
                    }
                }
            }
            .confirmationDialog("Clear all cookies and site data?", isPresented: $confirmClearWebsiteData, titleVisibility: .visible) {
                Button("Clear Cookies and Site Data", role: .destructive) { Task { await browser.clearWebsiteData() } }
            } message: {
                Text("This signs you out of websites. Your tabs, history and favourites stay.")
            }
            .onAppear {
                if case .brave(let key) = browser.settings.searchEngine { braveKey = key }
            }
        }
    }

    private var engineBinding: Binding<EngineChoice> {
        Binding {
            switch browser.settings.searchEngine {
            case .google: .google
            case .duckDuckGo: .duckDuckGo
            case .brave: .brave
            }
        } set: { choice in
            switch choice {
            case .google: browser.settings.searchEngine = .google
            case .duckDuckGo: browser.settings.searchEngine = .duckDuckGo
            case .brave: browser.settings.searchEngine = .brave(apiKey: braveKey)
            }
        }
    }
}

/// One Space's settings: name, colour, icon, and deleting it. The colours are the Mac's eight hue
/// presets and the icons the Mac's list (`SpaceSymbols`), so a Space looks the same on both. A hue or
/// light/dark look picked on the Mac's free strip is kept until you pick a preset here.
private struct SpaceSettingsPage: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let space: Space
    @State private var name = ""
    @State private var confirmDelete = false
    @ScaledMetric(relativeTo: .body) private var cell: CGFloat = 44

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit(commitName)
            }
            Section("Colour") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 8)], spacing: 8) {
                    ForEach(SpaceColors.presets, id: \.name) { preset in
                        let selected = SpacePresets.selected(for: space) == preset.hue
                        Button { browser.setHue(preset.hue, of: space) } label: {
                            Circle().fill(SpacePresets.color(preset))
                                .frame(width: cell * 0.64, height: cell * 0.64)
                                .overlay { if selected { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white) } }
                                .frame(width: cell, height: cell)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            Section("Icon") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 4)], spacing: 4) {
                    ForEach(SpaceSymbols.all, id: \.self) { symbol in
                        let selected = symbol == space.symbol
                        Button { browser.setSymbol(symbol, of: space) } label: {
                            Image(systemName: symbol)
                                .frame(width: cell, height: cell)
                                .foregroundStyle(selected ? SpacePalette.color(for: space) : .primary)
                                .background(selected ? AnyShapeStyle(SpacePalette.color(for: space).opacity(0.18)) : AnyShapeStyle(.clear),
                                            in: .rect(cornerRadius: 10, style: .continuous))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SpaceSymbols.spokenName(symbol))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            if browser.regularSpaces.count > 1 {
                Section {
                    Button("Delete Space", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(space.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = space.name }
        .onDisappear(perform: commitName)
        .confirmationDialog("Delete \(space.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Space", role: .destructive) {
                browser.deleteSpace(space)
                dismiss()
            }
        } message: {
            let count = space.allTabs.count
            Text(count == 0 ? "It has no tabs." : "Its \(count == 1 ? "tab" : "\(count) tabs") will close.")
        }
    }

    /// A blank name is ignored and the old one stays.
    private func commitName() {
        guard browser.spaces.contains(where: { $0.id == space.id }) else { return }
        browser.renameSpace(space, to: name)
    }
}

/// Every site with a remembered permission or a desktop/mobile choice. Swipe to forget.
struct WebsiteSettingsView: View {
    @Environment(BrowserState.self) private var browser

    private var hosts: [String] {
        Set(browser.settings.sitePermissions.keys).union(browser.settings.siteDesktopOverrides.keys)
            .union(browser.settings.blockingDisabledHosts).union(browser.settings.siteZoom.keys)
            .union(browser.settings.siteFullWidth.keys).sorted()
    }

    private var certificateSites: [String] { browser.settings.certificateExceptions.keys.sorted() }

    var body: some View {
        @Bindable var browser = browser
        List {
            if hosts.isEmpty {
                ContentUnavailableView("No website settings", systemImage: "globe",
                                       description: Text("Permissions you grant, sites you switch to desktop or mobile, sites you zoom or give their own layout, and sites with blockers off show up here."))
            }
            ForEach(hosts, id: \.self) { host in
                VStack(alignment: .leading, spacing: 4) {
                    Text(host).font(.body.weight(.medium))
                    Text(summary(for: host)).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .onDelete { idx in
                for host in idx.map({ hosts[$0] }) {
                    browser.forgetPermissions(for: host)
                    browser.settings.siteDesktopOverrides[host] = nil
                    browser.settings.blockingDisabledHosts.remove(host)
                    browser.setZoom(1, for: host)
                    browser.settings.siteFullWidth[host] = nil
                }
            }
            Section {
                Toggle("Allow local certificate errors", isOn: $browser.settings.allowLocalCertificateErrors)
                ForEach(certificateSites, id: \.self) { site in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(site.hasSuffix(":443") ? String(site.dropLast(4)) : site).font(.body.weight(.medium))
                        Text("Certificate trusted with Visit Anyway").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .onDelete { idx in
                    for site in idx.map({ certificateSites[$0] }) { browser.settings.certificateExceptions[site] = nil }
                }
            } header: {
                Text("Certificates")
            } footer: {
                Text("For routers and home devices with their own certificates: private addresses and .local names.")
            }
        }
        .navigationTitle("Website Settings")
        .toolbar { EditButton() }
    }

    private func summary(for host: String) -> String {
        var parts: [String] = []
        if let d = browser.settings.siteDesktopOverrides[host] { parts.append(d ? "Desktop site" : "Mobile site") }
        if let zoom = browser.settings.siteZoom[host] { parts.append("Zoom \(PageZoom.percent(zoom))") }
        if let full = browser.settings.siteFullWidth[host] { parts.append(full ? "Full width" : "Side controls") }
        if browser.settings.blockingDisabledHosts.contains(host) { parts.append("Blockers off") }
        for (perm, allowed) in (browser.settings.sitePermissions[host] ?? [:]).sorted(by: { $0.key < $1.key }) {
            let name = SitePermission(rawValue: perm).map { p in
                switch p {
                case .camera: "Camera"
                case .microphone: "Microphone"
                case .cameraAndMicrophone: "Camera and microphone"
                case .motion: "Motion"
                }
            } ?? perm
            parts.append("\(name): \(allowed ? "Allow" : "Deny")")
        }
        return parts.joined(separator: " · ")
    }
}
