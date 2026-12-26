import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BrowserCore
import BrowserEngine
import Suggest

/// Boosts' page in the Library, under its switch: Browsa's ready-made Boosts, then yours, each
/// opening its own editor. A new one starts from a site's address.
struct BoostsSettings: View {
    @Environment(Browser.self) private var browser
    /// Opens a page in the Library: "boost:<id>" or "boost-new:<host>".
    let open: (String) -> Void
    @State private var address = ""
    @State private var problem: String?

    private var store: BoostStore { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            LibraryGroup(title: String(localized: "Ready-Made"), detail: String(localized: "Made by Browsa for sites people use every day.")) {
                LibraryCard {
                    ForEach(Array(Boost.all.enumerated()), id: \.element.id) { i, style in
                        if i > 0 { Divider().padding(.leading, 58) }
                        LibraryToggleRow(icon: .site(URL(string: "https://\(style.hosts.first ?? "")")),
                                         title: "\(style.site): \(style.name)", detail: style.summary,
                                         isOn: Binding(get: { browser.library.boosts.contains(style.id) },
                                                       set: { browser.setBoost(style, on: $0) }))
                    }
                }
            }
            LibraryGroup(title: String(localized: "Your Boosts"), detail: String(localized: "A font, a tint, things zapped away, or your own CSS and script for a site.")) {
                LibraryCard {
                    ForEach(store.boosts) { boost in
                        BoostRow(boost: boost) { browser.editBoost(host: boost.host) } editCode: { open("boost:" + boost.id.uuidString) }
                        Divider().padding(.leading, 58)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField("Boost a site by its address, like news.ycombinator.com", text: $address)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(newBoost)
                            Button("New Boost", action: newBoost)
                                .buttonStyle(.glassProminent).buttonBorderShape(.capsule)
                                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                        Button { importBoost() } label: { Label("Import Boost…", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                        Text("A Boost opens beside its site, so you see each change on the real page. You can also Boost the site you're on from the puzzle piece in the address bar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(14)
                }
            }
        }
    }

    /// A Boost someone shared. It comes in off and opens on its own page, so you can see what it
    /// changes (and read any script) before turning it on.
    private func importBoost() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "browsaboost") ?? .json, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        guard let boost = BoostStore.importBoost(from: data) else {
            problem = String(localized: "That file isn't a Browsa Boost for one site.")
            return
        }
        if store.boosts.contains(where: { $0.host == boost.host }) {
            let alert = NSAlert()
            alert.messageText = String(localized: "Replace your Boost for \(boost.host)?")
            alert.informativeText = String(localized: "The one you're importing takes its place.")
            alert.addButton(withTitle: String(localized: "Replace"))
            alert.addButton(withTitle: String(localized: "Keep Mine"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        problem = nil
        store.add(imported: boost)
        open("boost:" + boost.id.uuidString)
        browser.showToast(boost.hasScript
                          ? String(localized: "Imported with a script. Browsa shows it to you before it runs")
                          : String(localized: "Imported. Turn it on when you're ready"))
    }

    private func newBoost() {
        guard let boost = store.newBoost(forAddress: address) else {
            let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = SiteBoost.key(for: URL(string: typed.contains("://") ? typed : "https://" + typed))
            problem = key.map { !SiteBoost.isSiteHost($0) } == true
                ? String(localized: "That's a whole domain ending. Pick one site, like example.com.")
                : String(localized: "That doesn't look like a web address.")
            return
        }
        problem = nil
        address = ""
        browser.editBoost(host: boost.host)
    }
}

/// One of your Boosts in the list. The whole row opens the site with the Boost panel beside it;
/// the switch turns it on and off, and the menu has the full-page code editor.
private struct BoostRow: View {
    let boost: SiteBoost
    let open: () -> Void
    let editCode: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            FaviconView(url: URL(string: "https://\(boost.host)")!, size: 16, chip: true).frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(boost.host).font(.system(size: 13, weight: .medium))
                Text(boost.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                .opacity(hovering ? 1 : 0)
            Toggle("", isOn: Binding(get: { boost.isOn }, set: { BoostStore.shared.setOn(boost.id, $0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.primary.opacity(hovering ? 0.03 : 0))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open Beside \(boost.host)", systemImage: "sidebar.trailing", action: open)
            Button("Edit CSS and Script…", systemImage: "chevron.left.forwardslash.chevron.right", action: editCode)
            Button("Export…", systemImage: "square.and.arrow.up") { exportBoost(boost) }
        }
        .help("Open \(boost.host) with its Boost beside it")
    }
}

/// One Boost's own page: everything it changes, with room to write or load CSS and a script.
struct BoostEditorPage: View {
    @Environment(Browser.self) private var browser
    @State private var draft: SiteBoost
    @State private var saveTask: Task<Void, Never>?
    let back: () -> Void

    private var store: BoostStore { .shared }

    init(boost: SiteBoost, back: @escaping () -> Void) {
        _draft = State(initialValue: boost)
        self.back = back
    }

    var body: some View {
        SteadyScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackButton(title: String(localized: "Boosts"), action: { flush(); back() })
                HStack(spacing: 16) {
                    FaviconView(url: siteURL, size: 40, chip: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.host).font(.system(size: 24, weight: .bold))
                        Text(draft.isEmpty ? String(localized: "Nothing changed yet. It's kept once it changes something.") : draft.summary)
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { draft.isOn }, set: { on in
                        // An imported script asks before it first runs.
                        if on, !BoostStore.approveScript(&draft) { return }
                        draft.isOn = on
                    })).toggleStyle(.switch).labelsHidden()
                        .disabled(draft.isEmpty)
                }
                LibraryGroup(title: String(localized: "Font"), detail: nil) {
                    GlassTabs(selection: $draft.font, options: SiteBoost.Font.allCases, size: .small) { $0.title }
                }
                LibraryGroup(title: String(localized: "Look"), detail: String(localized: "Dark turns the site dark and leaves photos and video as they are. Muted calms its colours.")) {
                    GlassTabs(selection: $draft.look, options: BoostColour.Look.allCases, size: .small) { $0.title }
                }
                LibraryGroup(title: String(localized: "Accent"), detail: String(localized: "Swaps the site's own brand colour (links, buttons, highlights) for this one. Greys, text and photos stay as they are.")) {
                    BoostTintPicker(tint: $draft.tint).frame(maxWidth: 420)
                }
                LibraryGroup(title: String(localized: "Zapped"), detail: draft.zaps.isEmpty ? String(localized: "Things you zap away on the page show here.") : nil) {
                    if !draft.zaps.isEmpty {
                        LibraryCard {
                            ForEach(Array(draft.zaps.enumerated()), id: \.element.id) { i, z in
                                if i > 0 { Divider().padding(.leading, 40) }
                                HStack(spacing: 10) {
                                    Image(systemName: "eye.slash").foregroundStyle(.secondary).frame(width: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(z.label).font(.system(size: 13)).lineLimit(1)
                                        Text(z.selector).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
                                    }
                                    Spacer()
                                    Button("Bring Back") { draft.zaps.removeAll { $0.id == z.id } }
                                        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                    }
                    Button { openSite(zapping: true) } label: { Label("Zap Something on \(draft.host)", systemImage: "scope") }
                        .buttonStyle(.glass).buttonBorderShape(.capsule)
                }
                codeGroup(title: "CSS", detail: String(localized: "Styles go in before the page draws."), text: $draft.css,
                          placeholder: "a { color: hotpink; }", type: UTType(filenameExtension: "css") ?? .plainText)
                codeGroup(title: String(localized: "Script"), detail: String(localized: "Runs after the page loads. It can read and change everything on this site, including what you type, but not the site's own JavaScript. Reload the site to run it."),
                          text: $draft.script, placeholder: "document.title = 'Focus'", type: .javaScript)
                HStack(spacing: 10) {
                    Button { openSite(zapping: false) } label: { Label("Open Beside \(draft.host)", systemImage: "sidebar.trailing") }
                        .buttonStyle(.glass).buttonBorderShape(.capsule)
                    Spacer()
                    if store.boosts.contains(where: { $0.id == draft.id }) {
                        Button { flush(); exportBoost(draft) } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(.glass).buttonBorderShape(.capsule)
                        Button(role: .destructive) {
                            saveTask?.cancel(); saveTask = nil
                            store.remove(draft.id)
                            back()
                        } label: { Label("Delete Boost", systemImage: "trash") }
                            .buttonStyle(.glass).buttonBorderShape(.capsule)
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: draft) { _, new in
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                store.save(new)
                saveTask = nil
            }
        }
        .onDisappear(perform: flush)
    }

    private var siteURL: URL { URL(string: "https://\(draft.host)") ?? URL(string: "https://example.com")! }

    private func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        store.save(draft)
    }

    private func codeGroup(title: String, detail: String, text: Binding<String>, placeholder: String, type: UTType) -> some View {
        LibraryGroup(title: title, detail: detail) {
            CodeField(text: text, placeholder: placeholder, minHeight: 140, maxHeight: 360)
            HStack(spacing: 8) {
                Button("Load from File…") { load(into: text, type: type) }
                    .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                if !text.wrappedValue.isEmpty {
                    Button("Clear") { text.wrappedValue = "" }
                        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                }
            }
        }
    }

    /// Reads a .css or .js file into the field, replacing what's there.
    private func load(into text: Binding<String>, type: UTType) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url,
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return }
        text.wrappedValue = contents
    }

    /// The site, in a tab. Zapping starts once it has loaded.
    private func openSite(zapping: Bool) {
        flush()
        browser.editBoost(host: draft.host, zap: zapping)
    }
}

// MARK: - Shared Library pieces

/// A titled group on a Library page.
struct LibraryGroup<Content: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
    }
}

/// The soft rounded card Library lists sit in.
struct LibraryCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.06)))
    }
}

/// A row with a title, a line saying what it does, and a switch. The whole row flips it.
struct LibraryToggleRow: View {
    enum Icon {
        case symbol(String)
        case site(URL?)
    }

    let icon: Icon
    let title: String
    let detail: String
    let isOn: Binding<Bool>

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch icon {
                case .symbol(let name):
                    Image(systemName: name).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
                case .site(let url):
                    if let url { FaviconView(url: url, size: 16, chip: true) } else { Image(systemName: "globe") }
                }
            }
            .frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .contentShape(.rect)
        .onTapGesture { isOn.wrappedValue.toggle() }
    }
}

extension Browser {
    /// Shows a site with its Boost panel beside it, so changes show on the real page as you make
    /// them. Goes to a tab already on the site, or opens one. `zap` starts zapping once it loads.
    func editBoost(host: String, zap: Bool = false) {
        guard let url = URL(string: "https://\(host)") else { return }
        let space = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        let existing = space.allTabs.first { tab in
            guard lists(tab), let h = SiteBoost.key(for: tab.url) else { return false }
            return h == host || h.hasSuffix("." + host)
        }
        let tab = existing ?? newTab(url: url, in: space)
        select(tab)
        showPanel("boosts")
        guard zap else { return }
        Task { @MainActor [weak self] in
            // Wait for the page to finish loading (up to 10 seconds).
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if !tab.isLoading, tab.url != nil { break }
            }
            guard let self, self.currentTab?.id == tab.id else { return }
            ZapPicker.zapOnCurrentPage(in: self)
        }
    }
}

/// Saves a Boost as a .browsaboost file to send to someone.
@MainActor func exportBoost(_ boost: SiteBoost) {
    guard let data = BoostStore.exportData(boost) else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = boost.host + ".browsaboost"
    panel.allowedContentTypes = [UTType(filenameExtension: "browsaboost") ?? .json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    try? data.write(to: url, options: .atomic)
}
