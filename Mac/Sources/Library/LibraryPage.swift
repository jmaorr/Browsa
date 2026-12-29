import SwiftUI
import AppKit
import BrowserCore
import Extensibility
import BrowserEngine

/// The Library: everything you can add to Browsa, in one native page in a tab. Browsa's own
/// plugins (Notes, Agents, Radar, and the privacy features), the extensions you've added, verified
/// extensions to add in one click, and packs that switch on a set at once. Search first, toggles
/// everywhere, and the whole page works from the keyboard, like Raycast's Store.
enum LibraryPage {
    static let url = URL(string: "browsa://library")!
    /// The height of Verified and Add Extension cards: room for a name and three lines. A card with more to say
    /// (the Safari-only note, in a narrow window) grows rather than being cut off.
    static let extensionCardHeight: CGFloat = 96
    /// The Agent Pack banner, once closed, stays closed. The pack is then listed with the other packs.
    static let heroDismissedKey = "libraryHeroDismissed"
    /// browsa://library, or a page in it: browsa://library/agent-pack, browsa://library/notes, or an
    /// added extension by its Chrome Web Store id.
    static func isLibrary(_ url: URL?) -> Bool { url?.scheme == "browsa" && url?.host() == "library" }
    static func target(_ url: URL) -> String? {
        let path = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? nil : path
    }
}

extension Browser {
    /// Opens the Library tab, or goes to the one already open, at a page in it if given.
    func openLibrary(_ target: String? = nil) {
        libraryTarget = target
        libraryRequest += 1
        let space = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        if let existing = space.allTabs.first(where: { lists($0) && LibraryPage.isLibrary($0.url) }) {
            select(existing)
        } else {
            // Like the welcome tab: no web page is made for it.
            let tab = library.insertTab(url: nil, in: space, for: self)
            tab.url = LibraryPage.url
            tab.title = String(localized: "Library")
            select(tab)
        }
    }
}

// MARK: - Catalog

/// A Browsa plugin as the Library shows it. Built-in today; the same shape will describe plugins
/// from a manifest's `browsa` block, when that's opened up (see docs/library.md).
struct PluginInfo: Identifiable, Hashable {
    enum Kind: Hashable {
        /// A workbench tool: panel, sidebar card, ⌘K rows.
        case tool
        /// Privacy and Performance: built-in features that work under the hood, listed in their own section.
        case privacy
    }

    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let blurb: String
    /// Where it shows up: "Panel", "Sidebar", "⌘K", "Agent tools".
    let surfaces: [String]
    var kind = Kind.tool
    /// For the plugin's page: what it does, a sentence or two more than the blurb.
    var about = ""
    /// Who made it. Every plugin is part of the app and checked by Browsa, whoever that is.
    var author = "Browsa"
    /// What it does while it's on: listed on its page, and on the sheet that asks before adding someone else's.
    var abilities: [PermissionSummary] = []

    var isByBrowsa: Bool { author == "Browsa" }
    var byline: String { String(localized: "By \(author)") }
}

/// A set of plugins switched on together.
struct PluginPack: Identifiable {
    let id: String
    let title: String
    let blurb: String
    let plugins: [String]
    /// For the pack's page.
    var about = ""
}

/// An extension we've tested, from `verified-extensions.json`.
struct VerifiedExtension: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let blurb: String
    let category: String
    let tint: String
    let tested: String

    /// Its store icon, bundled as `ext-<id>.png`.
    var icon: NSImage? { Bundle.main.image(forResource: "ext-\(id)") }

    var storeURL: URL { URL(string: "https://chromewebstore.google.com/detail/\(id)")! }
    var color: Color {
        let hex = Int(tint.dropFirst(), radix: 16) ?? 0x888888
        return Color(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

@MainActor
enum LibraryCatalog {
    /// The verified listing an added extension came from, if any.
    static func verified(for item: InstalledExtension) -> VerifiedExtension? {
        verified.first { item.source.key.lowercased().contains($0.id) }
    }

    static let plugins: [PluginInfo] = [
        .init(id: "notes", title: String(localized: "Notes"), symbol: "text.bubble.fill", tint: Color(red: 0.96, green: 0.71, blue: 0.04),
              blurb: String(localized: "Notes on any page, for you and your agents."),
              surfaces: [String(localized: "Panel"), "⌘K", String(localized: "Agent tools")],
              about: String(localized: "Highlight text or pick anything on a page to leave a note. Notes stay with the page, show as pins while the panel is open, and connected agents can read, reply to and resolve them."),
              abilities: [.init(symbol: "text.bubble", text: String(localized: "Keep your notes on pages, on this Mac"), sites: []),
                          .init(symbol: "rectangle.righthalf.inset.filled", text: String(localized: "Add a panel, a right-click command and ⌘K commands"), sites: []),
                          .init(symbol: "sparkles", text: String(localized: "Let agents you connect read and answer your notes"), sites: [])]),
        .init(id: "agents", title: String(localized: "Agents"), symbol: AgentIdentity.symbol, tint: .orange,
              blurb: String(localized: "Let your coding agents use Browsa."),
              surfaces: [String(localized: "Panel"), "⌘K", "MCP"],
              about: String(localized: "Turns on Browsa's MCP server on this Mac. Agents open pages in their own Agent space, ask before touching your tabs, and stop when you press Stop."),
              abilities: [.init(symbol: "globe", text: String(localized: "Let agents on this Mac open pages, read them, click and type, signed in as you"), sites: []),
                          .init(symbol: "hand.raised", text: String(localized: "Ask you before an agent uses one of your own tabs"), sites: []),
                          .init(symbol: "network", text: String(localized: "Run a server that only this Mac can reach"), sites: [])]),
        .init(id: "radar", title: String(localized: "Radar"), symbol: "dot.radiowaves.left.and.right", tint: .green,
              blurb: String(localized: "Your local dev servers, one click away."),
              surfaces: [String(localized: "Sidebar"), String(localized: "Panel"), "⌘K"],
              about: String(localized: "Finds the dev servers running on this Mac, names them by project and branch, and reloads a tab by itself when its server comes back."),
              abilities: [.init(symbol: "dot.radiowaves.left.and.right", text: String(localized: "See which dev servers are running on this Mac, and their projects"), sites: []),
                          .init(symbol: "arrow.clockwise", text: String(localized: "Reload a tab when its server comes back"), sites: []),
                          .init(symbol: "stop.circle", text: String(localized: "Restart or stop a server when you ask"), sites: [])]),
        .init(id: "boosts", title: String(localized: "Boosts"), symbol: "paintbrush.pointed.fill", tint: .pink,
              blurb: String(localized: "Make any site look the way you like."),
              surfaces: [String(localized: "Puzzle piece"), String(localized: "Panel"), "⌘K"],
              about: String(localized: "Turn on Browsa's ready-made Boosts, or make your own for any site: a font, a tint, things zapped away, or your own CSS and script. Boosts change how a site looks, never what it sends, and stay on this Mac."),
              abilities: [.init(symbol: "paintbrush.pointed", text: String(localized: "Change how the sites you choose look"), sites: []),
                          .init(symbol: "curlybraces", text: String(localized: "Run scripts you write for those sites"), sites: []),
                          .init(symbol: "internaldrive", text: String(localized: "Keep your Boosts on this Mac"), sites: [])]),
        .init(id: "space-routing", title: String(localized: "Space Routing"), symbol: "arrow.triangle.branch", tint: .cyan,
              blurb: String(localized: "Sites open in the Space they belong to."),
              surfaces: [String(localized: "New tabs"), String(localized: "Links from other apps"), "⌘K"],
              about: String(localized: "New tabs for a site, and links to it from other apps, go to its Space: work tools in Work, the rest in Personal. A link can open in a little window instead. Links you follow inside a tab stay put, and private tabs and Favourites never move."),
              abilities: [.init(symbol: "arrow.triangle.branch", text: String(localized: "Open sites you choose in their own Space, from new tabs and other apps"), sites: []),
                          .init(symbol: "macwindow", text: String(localized: "Open links in a little window when you say so"), sites: []),
                          .init(symbol: "pin", text: String(localized: "Leave private tabs and Favourites where they are"), sites: [])]),
        .init(id: "live-folders", title: String(localized: "Live Folders"), symbol: "folder.fill.badge.gearshape", tint: .purple,
              blurb: String(localized: "Sidebar folders that keep themselves up to date."),
              surfaces: [String(localized: "Sidebar"), "⌘K", String(localized: "Site menu")],
              about: String(localized: "Your GitHub pull requests and GitLab merge requests appear in their own folders, read with the account you're signed in to in each Space. Follow a site and its new posts appear in a folder too. Nothing checks while Live Folders is off."),
              abilities: [.init(symbol: "folder.badge.gearshape", text: String(localized: "Add folders to your sidebar that fill themselves"), sites: []),
                          .init(symbol: "arrow.triangle.2.circlepath", text: String(localized: "Check GitHub, GitLab and sites you follow for anything new"), sites: []),
                          .init(symbol: "person.crop.circle", text: String(localized: "Use the accounts you’re signed in to in each Space"), sites: [])]),
        .init(id: "smart-folders", title: String(localized: "Smart Folders"), symbol: "folder.fill", tint: .mint,
              blurb: String(localized: "Folders that name themselves, and tabs sorted by topic."),
              surfaces: [String(localized: "Sidebar"), "⌘K"],
              about: String(localized: "Uses Apple Intelligence, on this Mac only: page titles and site names are read here and sent nowhere. New folders get a name and an icon, and Tidy Tabs sorts by topic instead of by site. Browsa doesn't use Apple Intelligence for anything while this is off."), author: "Leon",
              abilities: [.init(symbol: "apple.intelligence", text: String(localized: "Read page titles and site names with Apple Intelligence, on this Mac only"), sites: []),
                          .init(symbol: "folder", text: String(localized: "Give new folders a name and an icon"), sites: []),
                          .init(symbol: "rectangle.3.group", text: String(localized: "Sort tabs by topic when you use Tidy Tabs"), sites: [])]),
        .init(id: "scratchpad", title: String(localized: "Scratchpad"), symbol: "square.and.pencil", tint: .brown,
              blurb: String(localized: "A blank page to write on, beside what you’re reading."),
              surfaces: [String(localized: "Tabs"), String(localized: "File menu"), "⌘K"],
              about: String(localized: "Opens a page of plain text as a tab, or next to the page you’re on in Split View, where it offers links to related pages you have open or visited. What you write is saved as you type and stays on this Mac."), author: "Leon",
              abilities: [.init(symbol: "square.and.pencil", text: String(localized: "Open a page of plain text as a tab"), sites: []),
                          .init(symbol: "link", text: String(localized: "Suggest links from your open tabs and history"), sites: []),
                          .init(symbol: "internaldrive", text: String(localized: "Save what you write on this Mac"), sites: [])]),
        .init(id: "performance", title: String(localized: "Performance Monitor"), symbol: "gauge.with.dots.needle.33percent", tint: .red,
              blurb: String(localized: "See which tabs are slowing Browsa down."),
              surfaces: [String(localized: "Panel"), "⌘K"],
              about: String(localized: "Shows CPU and memory for every tab and the helpers they share over the last five minutes, and points out a tab that's stuck so you can reload or close it."),
              abilities: [.init(symbol: "gauge.with.dots.needle.33percent", text: String(localized: "Measure the CPU and memory each tab uses"), sites: []),
                          .init(symbol: "exclamationmark.triangle", text: String(localized: "Point out a tab that’s stuck"), sites: [])]),
        // Easels
        // Developer
        .init(id: "developer", title: String(localized: "Developer"), symbol: "hammer.fill", tint: .blue,
              blurb: String(localized: "Inspect, tweak and understand any page."),
              surfaces: [String(localized: "Panel"), "⌘K"],
              about: String(localized: "SEO insights, design attributes, a color picker, CSS inspection with live tweaking, a media gallery and responsive previews, all for the page in this tab. Hover any element to inspect it, click to pin, and tweak styles live."),
              abilities: [.init(symbol: "doc.text.magnifyingglass", text: String(localized: "Read the page in front: its styles, headings, media and size"), sites: []),
                          .init(symbol: "paintbrush.pointed", text: String(localized: "Change its styles while you try things, until you reload"), sites: []),
                          .init(symbol: "link", text: String(localized: "Visit the page’s links when you check for broken ones"), sites: [])]),
        .init(id: "privacy-blocking", title: String(localized: "Ad & Tracker Blocker"), symbol: "hand.raised.fill", tint: .blue,
              blurb: String(localized: "Blocks ads and trackers on every site."),
              surfaces: [String(localized: "Every page")], kind: .privacy,
              about: String(localized: "Uses well-known filter lists, updated in the background. Turn it off for a single site from the site menu in the address bar."),
              abilities: [.init(symbol: "hand.raised", text: String(localized: "Block ads and trackers as pages load"), sites: []),
                          .init(symbol: "arrow.down.circle", text: String(localized: "Keep its filter lists up to date in the background"), sites: []),
                          .init(symbol: "slider.horizontal.3", text: String(localized: "Leave out the sites you turn it off for"), sites: [])]),
        .init(id: "privacy-cookies", title: String(localized: "Cookie Banner Decliner"), symbol: "checkmark.shield.fill", tint: .indigo,
              blurb: String(localized: "Says no to cookie banners for you."),
              surfaces: [String(localized: "Every page")], kind: .privacy,
              about: String(localized: "Uses DuckDuckGo's open-source Autoconsent to pick the most private choice on cookie banners and dismiss them."),
              abilities: [.init(symbol: "checkmark.shield", text: String(localized: "Answer cookie banners with the most private choice"), sites: []),
                          .init(symbol: "cursorarrow.click", text: String(localized: "Click a banner’s own buttons on the page to do it"), sites: [])]),
        .init(id: "privacy-links", title: String(localized: "Clean Links"), symbol: "link", tint: .teal,
              blurb: String(localized: "Removes tracking from links you open."),
              surfaces: [String(localized: "Every link")], kind: .privacy,
              about: String(localized: "Removes known tracking parameters before a page loads, so sites can't follow you from link to link."),
              abilities: [.init(symbol: "link", text: String(localized: "Take known tracking codes off links before they load"), sites: [])]),
        .init(id: "site-optimisations", title: String(localized: "Site Optimisations"), symbol: "bolt.fill", tint: .yellow,
              blurb: String(localized: "Small fixes that make some sites run faster."),
              surfaces: [String(localized: "Some sites")], kind: .privacy,
              about: String(localized: "Browsa carries small fixes for sites that run slowly in WebKit, such as typing on ElevenLabs. They change how a page runs, never what it shows or sends. Turning this on or off applies to tabs you open next."),
              abilities: [.init(symbol: "bolt", text: String(localized: "Change how some slow sites run, never what they show or send"), sites: []),
                          .init(symbol: "macwindow", text: String(localized: "Apply to tabs you open after switching it"), sites: [])]),
    ]

    static var toolPlugins: [PluginInfo] { plugins.filter { $0.kind == .tool } }
    static var privacyPlugins: [PluginInfo] { plugins.filter { $0.kind == .privacy } }
    static func plugin(_ id: String) -> PluginInfo? { plugins.first { $0.id == id } }
    static func pack(_ id: String) -> PluginPack? { packs.first { $0.id == id } }

    static let agentPack = PluginPack(
        id: "agent-pack", title: String(localized: "Agent Pack"),
        blurb: String(localized: "Build with an AI agent beside you."),
        plugins: ["radar", "notes", "agents"],
        about: String(localized: "Radar finds your dev servers, Notes holds your feedback on pages, and Agents lets Claude Code, Codex or Cursor work through Browsa while you watch."))

    static let developerPack = PluginPack(
        id: "developer-pack", title: String(localized: "Developer Pack"),
        blurb: String(localized: "Inspect any page, and keep an eye on your servers."),
        plugins: ["radar", "developer", "performance"],
        about: String(localized: "Radar finds the dev servers on this Mac and reloads their tabs when they come back. Developer shows a page's colours, fonts, CSS, media and SEO, and Performance Monitor shows which tabs work the hardest."))

    static let packs = [agentPack, developerPack]

    /// Bundled today; the same file can come from browsa.app later, so the list grows without an update.
    static let verified: [VerifiedExtension] = {
        struct File: Decodable { let extensions: [VerifiedExtension] }
        guard let url = Bundle.main.url(forResource: "verified-extensions", withExtension: "json"),
              let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        return file.extensions
    }()
}

// MARK: - Turning things on and off

@MainActor
enum LibraryActions {
    static func isOn(_ id: String, in browser: Browser) -> Bool {
        let library = browser.library
        switch id {
        case "privacy-blocking": return library.settings.blockContent
        case "privacy-cookies": return library.settings.declineCookieBanners
        case "privacy-links": return library.settings.cleanLinks
        case "site-optimisations": return SiteOptimisationsSwitch.shared.isOn
        case "live-folders": return library.liveFoldersOn
        case "space-routing": return SpaceRouter.shared.isEnabled
        case SmartFolders.id: return SmartFolders.shared.isOn
        case Scratchpad.id: return Scratchpad.shared.isOn
        case "agents": return library.agents.isEnabled   // Whether agents can connect, not just whether the panel shows.
        default: return library.workbench.isEnabled(id)
        }
    }

    // MARK: Asking first

    /// Plugins that have been on, so only the first time asks.
    private static let addedKey = "libraryAddedPlugins"
    private static var added: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: addedKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: addedKey) }
    }

    /// Whether turning it on should say what it does first: only for a plugin someone else made. Ours say it on their pages.
    private static func asksFirst(_ id: String, in browser: Browser) -> Bool {
        LibraryCatalog.plugin(id)?.isByBrowsa == false && !added.contains(id) && !isOn(id, in: browser)
    }

    /// A switch in the Library or ⌘K. The first time someone else's plugin is turned on, a sheet says what it does and asks.
    static func flip(_ id: String, on: Bool, in browser: Browser) {
        guard on, asksFirst(id, in: browser), let plugin = LibraryCatalog.plugin(id) else {
            return withAnimation(Motion.snappy) { set(id, on: on, in: browser) }
        }
        ask(id, in: browser) { AddPluginSheet(plugin: plugin, answer: $0) } then: { set(id, on: true, in: browser) }
    }

    static func flipPack(_ pack: PluginPack, on: Bool, in browser: Browser) {
        guard on, pack.plugins.contains(where: { asksFirst($0, in: browser) }) else { return togglePack(pack, on: on, in: browser) }
        ask(pack.id, in: browser) { AddPackSheet(pack: pack, answer: $0) } then: { togglePack(pack, on: true, in: browser) }
    }

    private static func ask<Sheet: View>(_ id: String, in browser: Browser, @ViewBuilder _ sheet: @escaping (@escaping (Bool) -> Void) -> Sheet,
                                         then add: @escaping () -> Void) {
        guard browser.addingToLibrary == nil else { return }
        browser.addingToLibrary = id
        Task {
            let yes = await AskSheet.ask(in: browser.nsWindow, sheet)
            withAnimation(Motion.snappy) {
                if yes { add() }
                browser.addingToLibrary = nil
            }
        }
    }

    // MARK: Switching

    static func set(_ id: String, on: Bool, in browser: Browser, announce: Bool = true) {
        added.insert(id)
        let library = browser.library
        switch id {
        case "privacy-blocking": library.settings.blockContent = on
        case "privacy-cookies": library.settings.declineCookieBanners = on
        case "privacy-links": library.settings.cleanLinks = on
        case "site-optimisations": SiteOptimisationsSwitch.shared.isOn = on
        case SmartFolders.id: SmartFolders.shared.isOn = on
        case Scratchpad.id: Scratchpad.shared.isOn = on
        case "space-routing":
            SpaceRouter.shared.spacesProvider = { [library] in library.regularSpaces }
            SpaceRouter.shared.isEnabled = on
        case "live-folders":
            let space = browser.currentSpace.isPrivate ? browser.regularSpaces[0] : browser.currentSpace
            withAnimation(Motion.snappy) { library.setLiveFolders(on, in: space) }
        default:
            library.workbench.setEnabled(id, on)
            if id == "agents" { library.agents.isEnabled = on }   // Agents is the MCP endpoint itself.
            if id == "radar", on, !library.workbench.sidebarToolIDs.contains("radar") { library.workbench.toggleSidebar("radar") }
            if !on, browser.panel == id { browser.panel = nil }
        }
        guard announce, let p = LibraryCatalog.plugin(id) else { return }
        if on, id == SmartFolders.id, let problem = AppleModel.problem { return browser.showToast(problem) }
        browser.showToast(on ? String(localized: "\(p.title) is on") : String(localized: "\(p.title) is off"))
    }

    /// The Agent Pack, for onboarding and the Library's pack card.
    static func setAgentPack(_ on: Bool, in browser: Browser) { setPack(LibraryCatalog.agentPack, on: on, in: browser) }

    static func setPack(_ pack: PluginPack, on: Bool, in browser: Browser) {
        // Packs share plugins (Radar): turning one off leaves what another pack that's on still needs.
        let needed = on ? [] : Set(LibraryCatalog.packs.filter { $0.id != pack.id && isPackOn($0, in: browser) }.flatMap(\.plugins))
        for id in pack.plugins where !needed.contains(id) { set(id, on: on, in: browser, announce: false) }
    }

    static func togglePack(_ pack: PluginPack, on: Bool, in browser: Browser) {
        setPack(pack, on: on, in: browser)
        browser.showToast(on ? String(localized: "Turned on the \(pack.title)") : String(localized: "Turned off the \(pack.title)"))
    }

    static func isPackOn(_ pack: PluginPack, in browser: Browser) -> Bool {
        pack.plugins.allSatisfy { isOn($0, in: browser) }
    }
}

// MARK: - Page

/// One thing the keyboard can land on, in page order.
enum LibraryItem: Hashable {
    case pack(String)
    case plugin(String)
    case verified(String)
    case installed(String)
}

struct LibraryView: View {
    @Environment(Browser.self) private var browser
    /// A Space set to Light or Dark holds the window's content to it. A sheet would follow the Mac instead.
    @Environment(\.colorScheme) private var scheme
    @State private var search = ""
    @State private var filter: LibraryFilter = .all
    /// The page open over the list: a plugin's or a pack's id.
    @State private var detail: String?
    /// The pack a plugin's page was opened from, so Back returns there.
    @State private var parentPack: String?
    @State private var focused: LibraryItem?
    @State private var addingChrome = false
    @State private var importing = false
    @State private var preview: Library.ExtensionPreview?
    @State private var problem: String?
    @FocusState private var searchFocused: Bool
    @State private var keys = LibraryKeys()
    /// Set by "Manage Extensions…"; the list scrolls to the Extensions section once it's laid out.
    @State private var scrollsToExtensions = false

    /// `Browser.openLibrary(_:)` target for the Extensions section.
    static let extensionsTarget = "extensions"
    private static let extensionsSectionID = "library-extensions-section"

    private var library: Library { browser.library }

    private func matches(_ text: String...) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || text.contains { $0.lowercased().contains(q) }
    }

    private var packs: [PluginPack] { LibraryCatalog.packs.filter { matches($0.title, $0.blurb, "pack") } }
    private var tools: [PluginInfo] {
        let extra = ["live-folders": "github gitlab pull requests merge requests rss feed follow", "boosts": "site styles css script zap font",
                     "space-routing": "routing rules work personal air traffic control little window links", "smart-folders": "apple intelligence ai model tidy sort name",
                     "scratchpad": "notes write text jot document",
                     "developer": "inspect seo css design color picker media responsive devtools elements hover tweak localhost"]
        return LibraryCatalog.toolPlugins.filter { matches($0.title, $0.blurb, extra[$0.id] ?? "") }
    }
    private var privacy: [PluginInfo] { LibraryCatalog.privacyPlugins.filter { matches($0.title, $0.blurb, "privacy performance speed") } }
    private var installed: [InstalledExtension] { library.extensionCatalog.items.filter { item in
        let v = LibraryCatalog.verified(for: item)
        return matches(item.name, item.source.label, v?.blurb ?? "", v?.category ?? "")
    } }
    private var verified: [VerifiedExtension] { LibraryCatalog.verified.filter { matches($0.name, $0.blurb, $0.category) } }
    /// Safari extensions running from apps on this Mac; they aren't in the catalog.
    private var safari: [EngineExtension] {
        let catalogued = Set(library.extensionCatalog.items.map(\.id))
        return library.useSafariExtensions ? library.extensions.filter { !catalogued.contains($0.id) && matches($0.name) } : []
    }

    // What the filter shows. The hero is the featured pack, so it isn't listed again under All.
    private var heroPack: PluginPack { LibraryCatalog.agentPack }
    @AppStorage(LibraryPage.heroDismissedKey) private var heroDismissed = false
    private var showsHero: Bool { filter == .all && !isSearching && !heroDismissed }
    private var shownPacks: [PluginPack] {
        switch filter {
        case .all: packs.filter { !showsHero || $0.id != heroPack.id }
        case .packs: packs
        case .on: packs.filter { LibraryActions.isPackOn($0, in: browser) }
        default: []
        }
    }
    private var shownTools: [PluginInfo] {
        switch filter {
        case .all, .plugins: tools
        case .on: tools.filter { LibraryActions.isOn($0.id, in: browser) }
        default: []
        }
    }
    private var shownPrivacy: [PluginInfo] {
        switch filter {
        case .all, .privacy: privacy
        case .on: privacy.filter { LibraryActions.isOn($0.id, in: browser) }
        default: []
        }
    }
    private var showsExtensions: Bool { filter == .all || filter == .extensions || filter == .on }
    /// Verified extensions not added yet; added ones are listed under Added with the rest.
    private var shownVerified: [VerifiedExtension] {
        (filter == .on ? [] : verified).filter { v in
            !library.extensionCatalog.items.contains { $0.source.key.lowercased().contains(v.id) }
        }
    }
    private var shownInstalled: [InstalledExtension] {
        filter == .on ? installed.filter(\.isEnabled) : installed
    }
    private func count(_ f: LibraryFilter) -> Int? {
        switch f {
        case .all: nil
        case .plugins: tools.count
        case .packs: packs.count
        case .privacy: privacy.count
        case .extensions: installed.count + verified.filter { v in !installed.contains { $0.source.key.lowercased().contains(v.id) } }.count
        case .on: (tools + privacy).filter { LibraryActions.isOn($0.id, in: browser) }.count + installed.filter(\.isEnabled).count
        }
    }

    /// Everything the arrow keys move through, in reading order.
    private var order: [LibraryItem] {
        shownPacks.map { .pack($0.id) } + shownTools.map { .plugin($0.id) } + shownPrivacy.map { .plugin($0.id) }
            + (showsExtensions ? shownInstalled.map { .installed($0.id) } + shownVerified.map { .verified($0.id) } : [])
    }

    var body: some View {
        Group {
            if let detail, let item = extensionItem(detail) {
                ExtensionDetail(item: item) { close() }
            } else if let detail, let pack = LibraryCatalog.pack(detail) {
                PackDetail(pack: pack) { id in parentPack = pack.id; self.detail = id } back: { close() }
            } else if let detail, let boost = boostForEditor(detail) {
                BoostEditorPage(boost: boost) { self.detail = "boosts" }.id(detail)
            } else if let detail, let plugin = LibraryCatalog.plugin(detail) {
                PluginDetail(plugin: plugin, backTitle: parentPack.flatMap { LibraryCatalog.pack($0)?.title } ?? "Library",
                             open: { self.detail = $0 },
                             back: {
                                 self.detail = parentPack
                                 parentPack = nil
                             })
            } else {
                list
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: browser.libraryRequest, initial: true) {
            // "add:<id>" comes from ⌘K's Library: ask to add that verified extension, from the list.
            if let target = browser.libraryTarget, target.hasPrefix("add:"),
               let v = LibraryCatalog.verified.first(where: { $0.id == String(target.dropFirst(4)) }) {
                detail = nil
                fetch(v.storeURL.absoluteString)
            } else if browser.libraryTarget == Self.extensionsTarget {
                // "Manage Extensions…": the list, scrolled to its Extensions section.
                detail = nil
                if !showsExtensions { filter = .all }
                scrollsToExtensions = true
            } else {
                detail = browser.libraryTarget
            }
            parentPack = nil
            browser.libraryTarget = nil
        }
        .sheet(isPresented: $addingChrome) {
            AddChromeExtensionSheet(problem: problem) { link in fetch(link) } openStore: {
                addingChrome = false
                browser.newTab(url: URL(string: "https://chromewebstore.google.com"))
            } done: { addingChrome = false }
        }
        .sheet(item: $preview) { p in
            AddExtensionSheet(preview: p) { library.install(p, siteAccess: $0); preview = nil } cancel: { preview = nil }
                .preferredColorScheme(scheme)
        }
    }

    /// An extension's page: "ext:<catalog id>" from the list, or a bare Chrome Web Store id from a link.
    private func extensionItem(_ target: String) -> InstalledExtension? {
        target.hasPrefix("ext:") ? library.extensionCatalog[String(target.dropFirst(4))] : library.extensionCatalog["chrome:" + target]
    }

    /// "boost:<id>" opens one of your Boosts; "boost-new:<host>" a new one for a site.
    private func boostForEditor(_ target: String) -> SiteBoost? {
        if target.hasPrefix("boost:"), let id = UUID(uuidString: String(target.dropFirst(6))) {
            return BoostStore.shared.boosts.first { $0.id == id }
        }
        if target.hasPrefix("boost-new:") { return SiteBoost(host: String(target.dropFirst(10))) }
        return nil
    }

    private func close() {
        detail = nil
        parentPack = nil
    }

    private var list: some View {
        ScrollViewReader { proxy in
            SteadyScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    if showsHero {
                        LibraryHero(pack: heroPack, dismiss: { withAnimation(Motion.snappy) { heroDismissed = true } }) { detail = heroPack.id }
                            .transition(.opacity)
                    }
                    GlassTabs(selection: $filter.animation(Motion.snappy), options: LibraryFilter.shown,
                              title: \.title, count: { count($0) })
                    pluginArtGrid(shownTools)
                    ForEach(shownPacks) { pack in
                        PackCard(pack: pack, isFocused: focused == .pack(pack.id)) { detail = pack.id }.id(LibraryItem.pack(pack.id))
                    }
                    pluginGrid(title: String(localized: "Privacy and Performance"), detail: String(localized: "Built in, and on from the start."), plugins: shownPrivacy)
                    if showsExtensions, !isSearching || !(verified.isEmpty && installed.isEmpty && safari.isEmpty) {
                        extensionsSection.id(Self.extensionsSectionID)
                    }
                    if isSearching { storeSearch }
                    if order.isEmpty, !isSearching {
                        Text(filter == .on ? String(localized: "Nothing is on yet. Turn something on and it shows up here.") : String(localized: "Nothing here yet."))
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 1040, alignment: .leading)
                .padding(.horizontal, 40)
                .padding(.vertical, 36)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: focused) { _, item in
                guard let item else { return }
                withAnimation(Motion.snappy) { proxy.scrollTo(item, anchor: .center) }
            }
            // Initial too: a Library tab opened by "Manage Extensions…" asks before its list exists.
            .onChange(of: scrollsToExtensions, initial: true) { _, wanted in
                guard wanted else { return }
                // One turn later, once a fresh list (or the filter change) has laid out.
                DispatchQueue.main.async {
                    withAnimation(Motion.snappy) { proxy.scrollTo(Self.extensionsSectionID, anchor: .top) }
                    scrollsToExtensions = false
                }
            }
        }
        .onAppear {
            searchFocused = true
            keys.start { handle($0) }
        }
        .onDisappear { keys.stop() }
    }

    // MARK: Keyboard

    /// Arrows move through the page while you can still type in search, like Raycast. Space and
    /// Return act on the selection; Escape goes back to search.
    private func handle(_ event: NSEvent) -> Bool {
        guard detail == nil, !addingChrome, preview == nil, browser.addingToLibrary == nil,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 125: return move(+1) == .handled                      // down
        case 126: return move(-1) == .handled                      // up
        case 124: return focused != nil && move(ReadingDirection.isRightToLeft ? -1 : 1) == .handled    // right
        case 123: return focused != nil && move(ReadingDirection.isRightToLeft ? 1 : -1) == .handled    // left
        case 49: return focused != nil && toggleFocused() == .handled   // space
        case 36, 76: return focused != nil && openFocused() == .handled // return
        case 53:                                                     // escape
            guard focused != nil else { return false }
            focused = nil
            searchFocused = true
            return true
        default:
            // Typing goes back to search.
            if focused != nil, let c = event.characters, !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                focused = nil
                searchFocused = true
            }
            return false
        }
    }

    /// Down from the search field lands on the first item; up from the first goes back to search.
    private func move(_ step: Int) -> KeyPress.Result {
        let items = order
        guard !items.isEmpty else { return .ignored }
        guard let current = focused, let i = items.firstIndex(of: current) else {
            guard step > 0 else { return .ignored }
            focused = items[0]
            return .handled
        }
        let next = i + step
        if next < 0 {
            focused = nil
            searchFocused = true
            return .handled
        }
        focused = items[min(next, items.count - 1)]
        return .handled
    }

    private func toggleFocused() -> KeyPress.Result {
        switch focused {
        case .pack(let id):
            guard let pack = LibraryCatalog.packs.first(where: { $0.id == id }) else { return .ignored }
            let on = LibraryActions.isPackOn(pack, in: browser)
            LibraryActions.flipPack(pack, on: !on, in: browser)
        case .plugin(let id):
            LibraryActions.flip(id, on: !LibraryActions.isOn(id, in: browser), in: browser)
        case .installed(let id):
            if let item = library.extensionCatalog.items.first(where: { $0.id == id }) { library.setExtension(id, enabled: !item.isEnabled) }
        case .verified(let id):
            if let v = LibraryCatalog.verified.first(where: { $0.id == id }) { fetch(v.storeURL.absoluteString) }
        case nil: return .ignored
        }
        return .handled
    }

    private func openFocused() -> KeyPress.Result {
        switch focused {
        case .plugin(let id), .pack(let id):
            detail = id
            return .handled
        case .installed(let id):
            detail = "ext:" + id
            return .handled
        default: break
        }
        return toggleFocused()
    }

    // MARK: Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Library")).font(.system(size: 30, weight: .bold))
                    Text("Add to Browsa: plugins, and extensions from the Chrome Web Store.")
                        .font(.system(size: 14)).foregroundStyle(.secondary)
                }
                Spacer()
                // Bringing things over from another browser lives here too, as well as in Settings.
                Button("Import from Another Browser…", systemImage: "square.and.arrow.down") { importing = true }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .sheet(isPresented: $importing) { ImportSheet().environment(browser.library) }
            }
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search plugins and extensions", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .focused($searchFocused)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 14).frame(height: 38)
                .glassEffect(.regular, in: .capsule)
                Button { problem = nil; addingChrome = true } label: { Label("Add Extension", systemImage: "plus") }
                    .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                    .help("Add an extension from the Chrome Web Store")
            }
        }
    }

    /// Browsa's plugins as art cards.
    @ViewBuilder private func pluginArtGrid(_ plugins: [PluginInfo]) -> some View {
        if !plugins.isEmpty {
            CardGrid(minimum: 280, spacing: 18) {
                ForEach(plugins) { p in
                    PluginArtCard(plugin: p, isFocused: focused == .plugin(p.id)) { detail = p.id }
                        .id(LibraryItem.plugin(p.id))
                }
            }
        }
    }

    @ViewBuilder private func pluginGrid(title: String, detail: String, plugins: [PluginInfo]) -> some View {
        if !plugins.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: title, detail: detail)
                CardGrid(minimum: 240, spacing: 14) {
                    ForEach(plugins) { p in
                        PluginCard(plugin: p, isFocused: focused == .plugin(p.id)) {
                            self.detail = p.id
                        }
                        .id(LibraryItem.plugin(p.id))
                    }
                }
            }
        }
    }

    private var extensionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: String(localized: "Extensions"), detail: String(localized: "From the Chrome Web Store. Most run in Browsa; the verified ones are tested by us."))
            if let problem, !addingChrome { Text(problem).font(.caption).foregroundStyle(.red) }
            if !shownInstalled.isEmpty || !safari.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Added").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    CardGrid(minimum: 300, spacing: 14) {
                        ForEach(shownInstalled) { item in
                            AddedExtensionCard(item: item, isFocused: focused == .installed(item.id)) { detail = "ext:" + item.id }
                                .id(LibraryItem.installed(item.id))
                        }
                        ForEach(safari, id: \.id) { ext in SafariExtensionCard(ext: ext) }
                    }
                }
            } else if filter == .on {
                Text("No extensions are on.").font(.callout).foregroundStyle(.secondary)
            }
            if filter != .on, !isSearching || !shownVerified.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Verified to work in Browsa").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    CardGrid(minimum: 300, spacing: 14) {
                        ForEach(shownVerified) { v in
                            VerifiedCard(ext: v, isFocused: focused == .verified(v.id)) { fetch(v.storeURL.absoluteString) }
                                .id(LibraryItem.verified(v.id))
                        }
                        if !isSearching { AddExtensionSlot { problem = nil; addingChrome = true } }
                    }
                }
            }
            HStack(spacing: 14) {
                Button("Check for Updates") { Task { await library.updateExtensions(force: true) } }
                Button("Add Unpacked Folder…", action: pickFolder)
            }
            .buttonStyle(.link).font(.caption)
        }
    }

    /// Opens a Chrome Web Store search for these words in a new tab.
    private func openStoreSearch(_ q: String) {
        var c = URLComponents(string: "https://chromewebstore.google.com/search/")!
        c.path += q
        browser.newTab(url: c.url)
    }

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    /// When searching: the same words in the Chrome Web Store.
    private var storeSearch: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        // Of what this tab shows: a plugin that matches doesn't show under Extensions.
        let nothing = order.isEmpty && (!showsExtensions || safari.isEmpty)
        return VStack(alignment: .leading, spacing: 10) {
            if nothing {
                (filter == .extensions ? Text("No extensions match “\(q)”") : Text("Nothing in the Library matches “\(q)”."))
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            Button { openStoreSearch(q) } label: { Label("Search the Chrome Web Store for “\(q)”", systemImage: "magnifyingglass") }
                .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
        }
    }

    private func fetch(_ link: String) {
        problem = nil
        Task {
            do {
                let p = try await library.previewExtension(link: link.trimmingCharacters(in: .whitespacesAndNewlines))
                addingChrome = false
                preview = p
            } catch { problem = error.localizedDescription }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choose a folder with a manifest.json")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { preview = try library.previewExtension(folder: url) }
        catch { problem = String(localized: "That folder has no extension manifest.") }
    }
}

/// A key monitor for the Library while it's on screen, in the key window only.
@MainActor
final class LibraryKeys {
    private var monitor: Any?
    /// The Library on screen, for SpikeBrowsa's harness, which hands keys straight to the window
    /// while it's in the background (past the monitor).
    private(set) static var current: ((NSEvent) -> Bool)?

    func start(_ handle: @escaping (NSEvent) -> Bool) {
        stop()
        Self.current = handle
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window?.isKeyWindow ?? true, event.window?.attachedSheet == nil else { return event }
            return MainActor.assumeIsolated { handle(event) } ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if monitor != nil { Self.current = nil }
        monitor = nil
    }
}

private struct SectionTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(.secondary)
        }
    }
}

/// A plugin's icon: a neutral glyph on Browsa's white (or black) base, with soft blurred colour at
/// its edges. Each plugin gets its own arrangement, led by its tint.
struct PluginIcon: View {
    let symbol: String
    let tint: Color
    let seed: Int
    var size: CGFloat = 40
    @Environment(\.colorScheme) private var scheme

    init(plugin: PluginInfo, size: CGFloat = 40) {
        symbol = plugin.symbol; tint = plugin.tint; self.size = size
        seed = plugin.id.unicodeScalars.reduce(0) { $0 + Int($1.value) }
    }
    init(symbol: String, tint: Color, seed: Int = 0, size: CGFloat = 40) {
        self.symbol = symbol; self.tint = tint; self.seed = seed; self.size = size
    }

    private static let palette: [Color] = [.orange, .yellow, .pink, .mint, .purple, .red, .teal]
    /// Corners and edges a blob can sit on, as unit offsets from the centre.
    private static let spots: [CGPoint] = [.init(x: -0.5, y: -0.5), .init(x: 0.5, y: 0.5), .init(x: 0.5, y: -0.5),
                                           .init(x: -0.5, y: 0.5), .init(x: 0, y: 0.6), .init(x: 0.6, y: 0)]

    private var blobs: [(Color, CGPoint)] {
        let second = Self.palette[seed % Self.palette.count]
        let third = Self.palette[(seed / 3 + 2) % Self.palette.count]
        return [(tint, Self.spots[seed % 4]),
                (second, Self.spots[(seed + 1) % Self.spots.count]),
                (third, Self.spots[(seed / 5 + 3) % Self.spots.count])]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        ZStack {
            shape.fill(scheme == .dark ? Color.black : Color.white)
            ZStack {
                ForEach(Array(blobs.enumerated()), id: \.offset) { i, blob in
                    Circle().fill(blob.0)
                        .frame(width: size * (i == 0 ? 1.1 : 0.85), height: size * (i == 0 ? 1.1 : 0.85))
                        .offset(x: blob.1.x * size * 0.8, y: blob.1.y * size * 0.8)
                }
            }
            .frame(width: size, height: size)
            .blur(radius: size * 0.3)
            .opacity(scheme == .dark ? 0.32 : 0.24)
            .drawingGroup()
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

/// The keyboard's ring, in the system accent like its focus ring.
struct FocusRing: ViewModifier {
    let on: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if on {
                RoundedRectangle(cornerRadius: radius + 4, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .padding(-4)
                    .transition(.opacity)
            }
        }
        .animation(Motion.snappy, value: on)
    }
}

// MARK: - Cards

/// Cards in as many equal columns as fit, each row as tall as its tallest card. Not a `LazyVGrid`: that guesses
/// the height of cards you haven't reached, and moved the page under you when it found out. There are few enough
/// cards here to lay out at once.
struct CardGrid: Layout {
    let minimum: CGFloat
    let spacing: CGFloat

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int((width + spacing) / (minimum + spacing)))
        return (count, max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count)))
    }

    /// The rows measured last, kept until a card changes: scrolling asks for them again and again.
    struct Measured { var width: CGFloat = -1; var rows: [CGFloat] = [] }
    func makeCache(subviews: Subviews) -> Measured { Measured() }

    private func rowHeights(_ subviews: Subviews, count: Int, width: CGFloat, cache: inout Measured) -> [CGFloat] {
        if cache.width == width { return cache.rows }
        let rows = stride(from: 0, to: subviews.count, by: count).map { start in
            subviews[start..<min(start + count, subviews.count)].map { $0.sizeThatFits(.init(width: width, height: nil)).height }.max() ?? 0
        }
        cache = Measured(width: width, rows: rows)
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: minimum, height: 0)).width
        guard width.isFinite else { return CGSize(width: minimum, height: 0) }
        let column = columns(width), rows = rowHeights(subviews, count: column.count, width: column.width, cache: &cache)
        return CGSize(width: width, height: rows.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) {
        let column = columns(bounds.width)
        var y = bounds.minY
        for (row, height) in rowHeights(subviews, count: column.count, width: column.width, cache: &cache).enumerated() {
            for i in row * column.count..<min((row + 1) * column.count, subviews.count) {
                let x = bounds.minX + CGFloat(i % column.count) * (column.width + spacing)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: .init(width: column.width, height: height))
            }
            y += height + spacing
        }
    }
}

/// The switch for a plugin or a pack. It stays on while the sheet asks, and goes back if the answer is no.
struct LibrarySwitch: View {
    @Environment(Browser.self) private var browser
    let id: String

    private var isOn: Bool {
        if browser.addingToLibrary == id { return true }
        if let pack = LibraryCatalog.pack(id) { return LibraryActions.isPackOn(pack, in: browser) }
        return LibraryActions.isOn(id, in: browser)
    }

    var body: some View {
        Toggle("", isOn: Binding(get: { isOn }, set: { on in
            if let pack = LibraryCatalog.pack(id) { LibraryActions.flipPack(pack, on: on, in: browser) }
            else { LibraryActions.flip(id, on: on, in: browser) }
        }))
        .toggleStyle(.switch).labelsHidden()
        .accessibilityLabel(LibraryCatalog.pack(id)?.title ?? LibraryCatalog.plugin(id)?.title ?? "")
    }
}

private struct PackCard: View {
    @Environment(Browser.self) private var browser
    let pack: PluginPack
    let isFocused: Bool
    let open: () -> Void
    @State private var hovering = false
    private var on: Bool { LibraryActions.isPackOn(pack, in: browser) }

    var body: some View {
        HStack(alignment: .center, spacing: 22) {
            PackFan(pack: pack, size: 50)
            VStack(alignment: .leading, spacing: 1) {
                Text(pack.title).font(.system(size: 18, weight: .semibold))
                Text(pack.blurb).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            LibrarySwitch(id: pack.id)
        }
        .padding(20)
        .background { ZStack { Color(nsColor: .textBackgroundColor); PackGlow(pack: pack) } }
        .clipShape(.rect(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .background(CardShadow(radius: 20, hovering: hovering))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .modifier(FocusRing(on: isFocused, radius: 20))
    }
}

/// A pack's plugins, fanned like a hand of cards.
struct PackFan: View {
    let pack: PluginPack
    var size: CGFloat = 50

    var body: some View {
        ZStack {
            ForEach(Array(pack.plugins.compactMap { LibraryCatalog.plugin($0) }.enumerated()), id: \.element.id) { i, p in
                PluginIcon(plugin: p, size: size)
                    .rotationEffect(.degrees(Double(i - 1) * 9))
                    .offset(x: CGFloat(i - 1) * size * 0.55, y: i == 1 ? -size * 0.07 : size * 0.04)
                    .zIndex(i == 1 ? 1 : 0)
            }
        }
        .frame(width: size * 2.4, height: size * 1.5)
    }
}

/// The pack card's base: its plugins' colours, spread softly across the whole card.
struct PackGlow: View {
    let pack: PluginPack
    var body: some View {
        GeometryReader { g in
            let tints = pack.plugins.compactMap { LibraryCatalog.plugin($0)?.tint }
            ZStack {
                ForEach(Array(tints.enumerated()), id: \.offset) { i, t in
                    Ellipse().fill(t)
                        .frame(width: g.size.width * 0.55, height: g.size.height * 1.4)
                        .position(x: g.size.width * (0.1 + CGFloat(i) * 0.4), y: g.size.height * (i.isMultiple(of: 2) ? 0.2 : 0.8))
                }
            }
            .blur(radius: 60)
            .opacity(0.13)
        }
        .drawingGroup()
    }
}

private struct PluginCard: View {
    @Environment(Browser.self) private var browser
    let plugin: PluginInfo
    let isFocused: Bool
    let open: () -> Void
    @State private var hovering = false
    private var on: Bool { LibraryActions.isOn(plugin.id, in: browser) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                PluginIcon(plugin: plugin)
                Spacer()
                LibrarySwitch(id: plugin.id).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(plugin.title).font(.system(size: 15, weight: .semibold))
                Text(plugin.blurb).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(plugin.byline).font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .background(CardShadow(radius: 16, hovering: hovering))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .modifier(FocusRing(on: isFocused, radius: 16))
    }
}

private struct VerifiedCard: View {
    @Environment(Browser.self) private var browser
    let ext: VerifiedExtension
    let isFocused: Bool
    let add: () -> Void

    private var library: Library { browser.library }
    /// Added from the Chrome Web Store: the version we tested.
    private var added: Bool { library.extensionCatalog.items.contains { $0.source.key.lowercased().contains(ext.id) } }
    /// Running only as the Safari extension from its app, which can't reach the app from Browsa.
    private var safariOnly: Bool {
        !added && library.useSafariExtensions && library.extensions.contains { $0.name.localizedCaseInsensitiveContains(ext.name) }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon = ext.icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 40, height: 40)
            } else {
                Text(String(ext.name.prefix(1)))
                    .font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(ext.color.gradient, in: .rect(cornerRadius: 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(ext.name).font(.system(size: 15, weight: .semibold))
                Text(safariOnly ? String(localized: "Using the Safari version, which can't unlock with the app.") : ext.blurb)
                    .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Button { browser.newTab(url: ext.storeURL) } label: {
                    Label("View in Chrome Web Store", systemImage: "arrow.up.forward.app").labelStyle(.iconOnly)
                }
                .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.circle)
                .help("View in Chrome Web Store")
                if !added {
                    Button(safariOnly ? String(localized: "Use Chrome Version") : String(localized: "Add"), action: add)
                        .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                }
            }
            .fixedSize()
        }
        .padding(14)
        .frame(minHeight: LibraryPage.extensionCardHeight)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .modifier(FocusRing(on: isFocused, radius: 14))
    }
}

/// An added extension, from the Chrome Web Store or a folder: on or off, and its page on a click.
/// A verified one shows the description and icon we list it with.
private struct AddedExtensionCard: View {
    @Environment(Browser.self) private var browser
    let item: InstalledExtension
    let isFocused: Bool
    let open: () -> Void
    @State private var hovering = false
    private var library: Library { browser.library }

    var body: some View {
        let verified = LibraryCatalog.verified(for: item)
        let engineIcon = library.extensions.first { $0.id == item.id }?.icon.map { NSImage(cgImage: $0, size: .zero) }
        HStack(alignment: .center, spacing: 12) {
            ExtensionIcon(image: verified?.icon ?? engineIcon, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if verified != nil {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                            .help("Verified to work in Browsa")
                    }
                }
                Text(verified?.blurb ?? "\(item.source.label) · \(item.version)")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if let pending = item.pendingUpdate {
                    Button("Update to \(pending.version): it asks for more") { open() }
                        .buttonStyle(.link).font(.caption)
                }
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(get: { item.isEnabled }, set: { library.setExtension(item.id, enabled: $0) }))
                .toggleStyle(.switch).labelsHidden()
                .help(item.isEnabled ? String(localized: "Turn \(item.name) off") : String(localized: "Turn \(item.name) on"))
                .accessibilityLabel(item.name)
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(hovering ? 0.16 : 0.08)))
        .modifier(FocusRing(on: isFocused, radius: 14))
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens its settings")
    }
}

/// A Safari extension from an app on this Mac. It comes and goes with the app and the
/// Safari setting, so there's nothing to turn off here.
private struct SafariExtensionCard: View {
    let ext: EngineExtension

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ExtensionIcon(image: ext.icon.map { NSImage(cgImage: $0, size: .zero) }, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(ext.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text("Safari extension from its app · \(ext.version)")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }
}

// MARK: - Add Chrome Extension

/// How to add any Chrome extension: go to the store, copy the link, paste it here. With an honest
/// note on support, since only verified ones are tested.
private struct AddChromeExtensionSheet: View {
    let problem: String?
    let add: (String) -> Void
    let openStore: () -> Void
    let done: () -> Void
    @State private var link = ""

    private var canAdd: Bool { !link.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                PluginIcon(symbol: "puzzlepiece.extension.fill", tint: .blue, seed: 4, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add a Chrome Extension").font(.system(size: 17, weight: .semibold))
                    Text("Most Chrome extensions run in Browsa.").font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                step(1, String(localized: "Find the extension in the Chrome Web Store.")) {
                    Button(action: openStore) { Label("Open the Chrome Web Store", systemImage: "arrow.up.forward.app") }
                        .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                }
                step(2, String(localized: "On its page, copy the address from the address bar.")) { EmptyView() }
                step(3, String(localized: "Paste it here.")) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField("https://chromewebstore.google.com/detail/…", text: $link)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(.primary.opacity(0.06), in: .capsule)
                                .onSubmit { if canAdd { add(link) } }
                            Button("Add") { add(link) }
                                .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                                .disabled(!canAdd)
                        }
                        if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
            Text("Tip: on an extension's page in Browsa, an Add to Browsa bar appears at the top, so you can skip the copying.")
                .font(.caption).foregroundStyle(.secondary)
            Label {
                Text("Browsa runs Chrome extensions on Apple's WebKit, through a compatibility layer. The ones marked Verified are tested by us. Others usually work, but some features may not: unlocking with a desktop app, developer tools panels, or anything that controls Chrome itself.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "info.circle") }
                .font(.caption).foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.04), in: .rect(cornerRadius: 8, style: .continuous))
            HStack {
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 480)
    }

    private func step<Content: View>(_ n: Int, _ text: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(verbatim: "\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Color.accentColor, in: .circle)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 13))
                content()
            }
        }
    }
}

// MARK: - A plugin's page

/// Everything about one plugin: what it does, and a switch for each place it shows up.
private struct PluginDetail: View {
    @Environment(Browser.self) private var browser
    let plugin: PluginInfo
    var backTitle = String(localized: "Library")
    /// Opens another page in the Library, such as one Boost's editor.
    var open: (String) -> Void = { _ in }
    let back: () -> Void
    private var workbench: Workbench { browser.library.workbench }
    private var on: Bool { LibraryActions.isOn(plugin.id, in: browser) }

    /// Above a page's greyed-out settings while it's off.
    private var offNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye").foregroundStyle(.secondary)
            Text("A preview of what \(plugin.title) adds. Turn it on to use it.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Turn On") { LibraryActions.flip(plugin.id, on: true, in: browser) }
                .buttonStyle(.glassProminent).buttonBorderShape(.capsule).controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
    }

    var body: some View {
        if plugin.id == "space-routing" {
            // Its sets and rules are a settings form, at its full height: the page scrolls, not a strip under the header.
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 24) {
                        BackButton(title: backTitle, action: back)
                        header
                        DetailArt(id: plugin.id, height: 220)
                        Text(plugin.about).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                        PluginAbilities(plugin: plugin)
                        if !on { offNote }
                    }
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 40)
                    .frame(maxWidth: .infinity)
                    // Off, still shown (greyed) so you can see what you'd be turning on.
                    SpaceRoutingSettings(showsSwitch: false)
                        .environment(browser.library)
                        .scrollDisabled(true)
                        .scrollContentBackground(.hidden)
                        .fixedSize(horizontal: false, vertical: true)
                        .disabled(!on)
                        .opacity(on ? 1 : 0.5)
                        // The form insets its groups by 20, which lines them up with the text above.
                        .frame(maxWidth: 760)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity)
                }
                .padding(.vertical, 32)
            }
        } else {
            page
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            PluginIcon(plugin: plugin, size: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.title).font(.system(size: 26, weight: .bold))
                Text(plugin.blurb).font(.system(size: 14)).foregroundStyle(.secondary)
                Text(plugin.byline).font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 2)
            }
            Spacer()
            LibrarySwitch(id: plugin.id)
        }
    }

    private var page: some View {
        SteadyScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackButton(title: backTitle, action: back)
                header
                DetailArt(id: plugin.id)
                if !on { offNote }
                Text(plugin.about).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                PluginAbilities(plugin: plugin)
                if plugin.id == SmartFolders.id, let problem = AppleModel.problem {
                    Label(problem, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                }
                if plugin.id == "live-folders" {
                    LiveFoldersSettings()
                        .disabled(!on)
                        .opacity(on ? 1 : 0.5)
                } else if plugin.id == "boosts" {
                    BoostsSettings(open: open)
                        .disabled(!on)
                        .opacity(on ? 1 : 0.5)
                } else {
                if plugin.id == "agents" { AgentsSettings(isOn: on) }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Where it shows up").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                            if i > 0 { Divider().padding(.leading, 44) }
                            row
                        }
                    }
                    .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                    .disabled(!on)
                    .opacity(on ? 1 : 0.5)
                }
                }
                FeatureDataRow(id: plugin.id, title: plugin.title, isOn: on)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var rows: [AnyView] {
        switch plugin.id {
        case "radar":
            return [
                row("sidebar.leading", String(localized: "Sidebar card"), String(localized: "Lights for each server, under your tabs."),
                    isOn: Binding(get: { workbench.sidebarToolIDs.contains("radar") }, set: { _ in workbench.toggleSidebar("radar") })),
                row("rectangle.righthalf.inset.filled", String(localized: "Panel"), String(localized: "Every server by project, with Restart."), isOn: nil),
                commandsRow,
            ]
        case "notes":
            return [
                row("rectangle.righthalf.inset.filled", String(localized: "Panel"), String(localized: "Notes on this page and across the site."), isOn: nil),
                row("cursorarrow.click.2", String(localized: "Add Note on right-click"), String(localized: "In every page's menu."), isOn: nil),
                commandsRow,
            ]
        case SmartFolders.id:
            return [
                row("folder.badge.plus", String(localized: "New folders"), String(localized: "Named, with an icon, when you put tabs together. A name you type stays."), isOn: nil),
                row("rectangle.3.group", String(localized: "Tidy Tabs"), String(localized: "Sorts loose tabs by topic. In the sidebar's menu and ⌘K."), isOn: nil),
                row("character.cursor.ibeam", String(localized: "Suggest Name and Icon"), String(localized: "In a folder's right-click menu."), isOn: nil),
            ]
        case Scratchpad.id:
            return [
                row("menubar.rectangle", String(localized: "New Scratchpad"), String(localized: "In the File menu and ⌘K."), isOn: nil),
                row("rectangle.split.2x1", String(localized: "Scratchpad Beside This Page"), String(localized: "Opens in Split View. In ⌘K."), isOn: nil),
            ]
        case "agents":
            return [
                row("rectangle.righthalf.inset.filled", String(localized: "Panel"), String(localized: "What agents are doing, asks waiting for you, and Stop."), isOn: nil),
                row("network", String(localized: "MCP server"), String(localized: "On this Mac only, at 127.0.0.1:\(String(AgentBridge.port))."), isOn: nil),
                commandsRow,
            ]
        case "developer":
            return [
                row("rectangle.righthalf.inset.filled", String(localized: "Panel"), String(localized: "SEO, Design, Inspect, Media and Responsive tools for this page."), isOn: nil),
                row("cursorarrow.motionlines", String(localized: "Hover Inspector"), String(localized: "Hover any element to see its styles, click to pin and tweak live."), isOn: nil),
                commandsRow,
            ]
        default:
            return [row("globe", String(localized: "Every site"), String(localized: "Turn it off for one site from the site menu in the address bar."), isOn: nil)]
        }
    }

    private var commandsRow: AnyView {
        row("command", String(localized: "⌘K commands"), String(localized: "Its rows in the command bar."),
            isOn: Binding(get: { workbench.showsCommands(plugin.id) }, set: { workbench.setShowsCommands(plugin.id, $0) }))
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, isOn: Binding<Bool>?) -> AnyView {
        AnyView(HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let isOn {
                Toggle("", isOn: isOn).toggleStyle(.switch).labelsHidden().controlSize(.small)
            } else {
                Text("With the plugin").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10))
    }
}

/// What a plugin does while it's on, on its page: the same lines its add sheet would show.
private struct PluginAbilities: View {
    let plugin: PluginInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What it can do").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(plugin.abilities, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: line.symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                        Text(line.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
        }
    }
}

struct BackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        // A glass capsule like the rest of Browsa's buttons, big enough to hit easily.
        Button(action: action) {
            Label(title, systemImage: "chevron.backward")
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 4)
                .contentShape(.capsule)
        }
        .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
        .keyboardShortcut(.escape, modifiers: [])
    }
}

// MARK: - A pack's page

/// A pack: what's in it, with a switch for the whole pack and one for each plugin.
private struct PackDetail: View {
    @Environment(Browser.self) private var browser
    let pack: PluginPack
    let open: (String) -> Void
    let back: () -> Void
    private var on: Bool { LibraryActions.isPackOn(pack, in: browser) }

    var body: some View {
        SteadyScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackButton(title: String(localized: "Library"), action: back)
                HStack(alignment: .center, spacing: 18) {
                    PackFan(pack: pack, size: 62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pack.title).font(.system(size: 26, weight: .bold))
                        Text(pack.blurb).font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    LibrarySwitch(id: pack.id)
                }
                DetailArt(id: pack.id)
                Text(pack.about).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("In this pack").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        ForEach(Array(pack.plugins.compactMap { LibraryCatalog.plugin($0) }.enumerated()), id: \.element.id) { i, p in
                            if i > 0 { Divider().padding(.leading, 62) }
                            PackRow(plugin: p) { open(p.id) }
                        }
                    }
                    .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct PackRow: View {
    @Environment(Browser.self) private var browser
    let plugin: PluginInfo
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            PluginIcon(plugin: plugin, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(plugin.title).font(.system(size: 13, weight: .medium))
                Text(plugin.blurb).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.forward").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                .opacity(hovering ? 1 : 0)
            LibrarySwitch(id: plugin.id).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
    }
}

// MARK: - An extension's page

/// One added extension: on or off, in the address bar or not, its own settings, what it can do,
/// and Remove.
private struct ExtensionDetail: View {
    @Environment(Browser.self) private var browser
    let item: InstalledExtension
    let back: () -> Void
    @State private var confirmingRemove = false
    @State private var inPrivate: Bool?
    @State private var siteAccess: ExtensionSiteAccess?
    @State private var allowed: Set<String>?

    /// What an update adds, in words; by name when Browsa wouldn't usually mention it, so the list is never empty.
    private static func added(_ new: Set<String>) -> [PermissionSummary] {
        let sites = new.filter { $0 == "<all_urls>" || $0.contains("://") }
        let lines = ExtensionManifest.summary(permissions: new.subtracting(sites), sites: sites)
        return lines.isEmpty ? new.sorted().map { .init(symbol: "checkmark.shield", text: $0, sites: []) } : lines
    }

    private var library: Library { browser.library }
    private var running: EngineExtension? { library.extensions.first { $0.id == item.id } }
    private var manifest: ExtensionManifest? {
        // An unpacked extension is remembered by a bookmark to its folder.
        var stale = false
        let unpacked = item.folderBookmark.flatMap { try? URL(resolvingBookmarkData: $0, options: .withSecurityScope, bookmarkDataIsStale: &stale) }
        guard let folder = unpacked ?? item.folderPath.map({ URL(filePath: $0) }) else { return nil }
        return (try? Data(contentsOf: folder.appending(path: "manifest.json"))).flatMap { try? ExtensionManifest(data: $0) }
    }
    private var storeURL: URL? {
        if case .chromeWebStore(let id) = item.source { return URL(string: "https://chromewebstore.google.com/detail/\(id)") }
        return nil
    }
    private var isVerified: Bool { LibraryCatalog.verified.contains { item.source.key.lowercased().contains($0.id) } }

    var body: some View {
        SteadyScrollView {
            VStack(alignment: .leading, spacing: 24) {
                BackButton(title: String(localized: "Library"), action: back)
                HStack(alignment: .center, spacing: 18) {
                    ExtensionIcon(image: running?.icon.map { NSImage(cgImage: $0, size: .zero) }, size: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.system(size: 26, weight: .bold))
                        Text(isVerified ? String(localized: "\(item.source.label) · \(item.version) · Verified to work in Browsa") : "\(item.source.label) · \(item.version)")
                            .font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { item.isEnabled }, set: { library.setExtension(item.id, enabled: $0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
                if let pending = item.pendingUpdate {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Version \(pending.version) also wants to:").font(.system(size: 13, weight: .medium))
                            ForEach(Self.added(pending.newPermissions), id: \.self) { line in
                                Label(line.text, systemImage: line.symbol).font(.system(size: 13))
                                if !line.sites.isEmpty { Text(line.sites.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        Spacer()
                        Button("Allow and Update") { library.approveUpdate(id: item.id) }
                            .buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
                    }
                    .padding(12)
                    .background(.primary.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
                }
                if item.id == OnePasswordSetup.catalogID { OnePasswordTip() }
                HStack(spacing: 10) {
                    if let options = running?.optionsURL {
                        Button { browser.newTab(url: options) } label: { Label("Settings", systemImage: "gearshape") }
                            .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                    }
                    if let storeURL {
                        Button { browser.newTab(url: storeURL) } label: { Label("Chrome Web Store", systemImage: "arrow.up.forward.app") }
                            .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule)
                    }
                    Spacer()
                    Button("Remove…", role: .destructive) { confirmingRemove = true }
                        .buttonStyle(.glass).controlSize(.large).buttonBorderShape(.capsule).tint(.red)
                }
                if let running, running.hasAction {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Image(systemName: "pin").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Show in the address bar").font(.system(size: 13, weight: .medium))
                                Text("Otherwise it's in the extensions menu.").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(get: { library.isPinned(running) }, set: { library.setPinned(running, $0) }))
                                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                    .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                }
                HStack(spacing: 12) {
                    Image(systemName: "eye.slash").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Allow in private windows").font(.system(size: 13, weight: .medium))
                        Text("It could see what you do there. Off unless you need it, like a password manager.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { inPrivate ?? library.isAllowedInPrivate(item.id) },
                                             set: { inPrivate = $0; library.setAllowedInPrivate(item.id, $0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                HStack(spacing: 12) {
                    Image(systemName: "globe").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Sites it can see").font(.system(size: 13, weight: .medium))
                        Text((siteAccess ?? library.siteAccess(item.id)).detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SiteAccessPicker(access: Binding(get: { siteAccess ?? library.siteAccess(item.id) },
                                                     set: { siteAccess = $0; library.setSiteAccess(item.id, $0) }))
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                if let lines = manifest?.permissionSummary, !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What it can do").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        VStack(spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                                if i > 0 { Divider().padding(.leading, 44) }
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: line.symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(line.text).font(.system(size: 13))
                                        if !line.sites.isEmpty {
                                            Text(line.sites.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 12).padding(.vertical, 10)
                            }
                        }
                        .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
                    }
                }
                optionalRows
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Remove \(item.name)?", isPresented: $confirmingRemove) {
            Button("Remove", role: .destructive) {
                library.removeExtension(id: item.id)
                back()
            }
        } message: { Text("Browsa deletes its copy. You can add it again from the Library.") }
    }

    /// What it may ask for, and sites you let it see since: each with a switch, so a Yes can be taken back.
    @ViewBuilder private var optionalRows: some View {
        let manifest = manifest
        let on = allowed ?? library.optionalAccess(item.id)
        let permissions = (manifest?.optionalPermissions ?? []).sorted().filter { describePermission($0) != nil }
        let sites = on.filter { $0 == "<all_urls>" || $0.contains("://") }.sorted()
        if !permissions.isEmpty || !sites.isEmpty || !(manifest?.optionalHostPermissions ?? []).isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Only if you allow it").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(Array((permissions + sites).enumerated()), id: \.element) { i, name in
                        if i > 0 { Divider().padding(.leading, 44) }
                        optionalRow(name, isOn: on.contains(name))
                    }
                    if sites.isEmpty, let line = ExtensionManifest.summary(permissions: [], sites: manifest?.optionalHostPermissions ?? []).first {
                        if !permissions.isEmpty { Divider().padding(.leading, 44) }
                        HStack(spacing: 12) {
                            Image(systemName: line.symbol).font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
                            Text(line.text).font(.system(size: 13))
                            Spacer()
                            Text("Not allowed").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                    }
                }
                .background(.primary.opacity(0.035), in: .rect(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func optionalRow(_ name: String, isOn: Bool) -> some View {
        let site = name == "<all_urls>" || name.contains("://")
        let line = ExtensionManifest.summary(permissions: site ? [] : [name], sites: site ? [name] : []).first
        return HStack(spacing: 12) {
            Image(systemName: line?.symbol ?? "globe").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 20)
            Text(line?.text ?? name).font(.system(size: 13))
            Spacer()
            Toggle(line?.text ?? name, isOn: Binding(get: { isOn }, set: {
                library.setOptionalAccess(item.id, [name], allowed: $0)
                allowed = library.optionalAccess(item.id)
            }))
            .toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

extension ExtensionSiteAccess {
    var title: String { self == .everySite ? String(localized: "Every Site It Asks For") : String(localized: "When You Click It") }
    var detail: String {
        self == .everySite ? String(localized: "It can read the pages it asks for as you browse.")
            : String(localized: "It sees nothing until you click its button. Then that one site, until tomorrow.")
    }
}

struct SiteAccessPicker: View {
    @Binding var access: ExtensionSiteAccess
    var body: some View {
        Picker("Sites it can see", selection: $access) {
            Text(ExtensionSiteAccess.whenClicked.title).tag(ExtensionSiteAccess.whenClicked)
            Text(ExtensionSiteAccess.everySite.title).tag(ExtensionSiteAccess.everySite)
        }
        .labelsHidden().fixedSize()
    }
}

/// Site Optimisations' switch. The engine reads the `siteOptimisations` default when it makes a page; this
/// keeps the Library's card in step with it.
@MainActor @Observable
final class SiteOptimisationsSwitch {
    static let shared = SiteOptimisationsSwitch()
    var isOn: Bool = UserDefaults.standard.object(forKey: "siteOptimisations") as? Bool ?? true {
        didSet { UserDefaults.standard.set(isOn, forKey: "siteOptimisations") }
    }
}

/// A card's shadow, drawn by a plain shape behind it. A shadow on the card itself is worked out from
/// everything inside it, art and glass included, on every frame of a scroll.
struct CardShadow: View {
    let radius: CGFloat
    let hovering: Bool
    var lift: CGFloat = 1

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor))
            .shadow(color: .black.opacity(hovering ? 0.08 * lift : 0.04 * lift), radius: hovering ? 8 * lift : 3 * lift, y: lift)
    }
}
