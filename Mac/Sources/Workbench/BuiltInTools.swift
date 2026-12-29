import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine
import Suggest

/// Browsa's own tools, registered the way a plugin's will be.
@MainActor
enum BuiltInTools {
    static func register(in workbench: Workbench) {
        // This is the order in the panel and the Tools menu: everyday ones first, then what you do to a site, then development.
        workbench.register(Tool(
            id: "notes", title: String(localized: "Notes"), symbol: "text.bubble",
            summary: String(localized: "Notes on this page, for you and your agents"),
            panel: { AnyView(MarginPanel()) },
            commands: [
                ToolCommand(id: "copy", title: String(localized: "Copy Page Notes as Markdown"), symbol: "doc.on.doc", keywords: ["export", "issue"]) { browser in
                    guard let url = browser.currentTab?.url else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(browser.library.margin.markdown(for: url), forType: .string)
                    browser.showToast(String(localized: "Copied notes as Markdown"))
                },
            ]))

        workbench.register(Tool(
            id: "downloads", title: String(localized: "Downloads"), symbol: "arrow.down.circle",
            summary: String(localized: "Files you've downloaded, with Open and Show in Finder"),
            panel: { AnyView(DownloadsPanel()) }))

        workbench.register(Tool(
            id: "favorites", title: String(localized: "More Favourites"), symbol: "star",
            summary: String(localized: "Sites you like but use less, in folders, with tags and notes"),
            panel: { AnyView(SavedFavoritesPanel()) },
            commands: [
                ToolCommand(id: "add", title: String(localized: "Add to More Favourites"), symbol: "star", keywords: ["favorite", "bookmark", "save"]) { $0.keepForLater() },
            ],
            liveCommands: {
                SavedFavorites.shared.items.prefix(500).map { f in
                    ToolCommand(id: "open:" + f.id.uuidString, title: f.title, subtitle: f.note.isEmpty ? URLNormalizer.displayHost(f.url) : f.note, symbol: "star",
                                keywords: f.tags + [URLNormalizer.displayHost(f.url)] + f.note.split(separator: " ").map(String.init)) { $0.open(f) }
                }
            }))

        // Easels
        // Meetings
        workbench.register(Tool(
            id: "boosts", title: String(localized: "Boosts"), symbol: "paintbrush.pointed",
            summary: String(localized: "Your own font, colour and fewer distractions on this site"),
            panel: { AnyView(BoostPanel()) },
            commands: [
                ToolCommand(id: "zap", title: String(localized: "Zap Something on This Page"), symbol: "scope", keywords: ["boost", "hide", "remove", "distraction"]) { browser in
                    ZapPicker.zapOnCurrentPage(in: browser)
                },
                ToolCommand(id: "toggle", title: String(localized: "Turn Boost On or Off for This Site"), symbol: "paintbrush.pointed", keywords: ["boost", "style"]) { browser in
                    guard browser.currentTab?.isPrivate != true else {
                        browser.showToast(String(localized: "Boosts aren't changed from private tabs")); return
                    }
                    guard var boost = BoostStore.shared.boost(for: browser.currentTab?.url) else {
                        browser.showToast(String(localized: "This site has no Boost yet"))
                        return
                    }
                    boost.isOn.toggle()
                    BoostStore.shared.setOn(boost.id, boost.isOn)
                    if let page = browser.currentController?.page {
                        let updated = boost
                        Task { await BoostStore.shared.preview(updated, on: page) }
                    }
                    browser.showToast(boost.isOn ? String(localized: "Boost on") : String(localized: "Boost off"))
                },
            ]))

        workbench.register(Tool(
            id: "agents", title: String(localized: "Agents"), symbol: AgentIdentity.symbol,
            summary: String(localized: "What connected agents are doing, and Stop"),
            panel: { AnyView(AgentsPanel()) },
            commands: [
                ToolCommand(id: "stop", title: String(localized: "Stop All Agents"), symbol: "hand.raised", keywords: ["pause", "agent"]) { browser in
                    browser.library.agents.stopAll()
                    browser.showToast(String(localized: "Agents stopped"))
                },
                ToolCommand(id: "space", title: String(localized: "Go to Agent Space"), symbol: AgentIdentity.symbol, keywords: ["agent", "space"]) { browser in
                    browser.selectSpace(browser.library.agents.agentSpace)
                },
            ]))

        workbench.register(Tool(
            id: "radar", title: String(localized: "Radar"), symbol: "dot.radiowaves.left.and.right",
            summary: String(localized: "Dev servers on this Mac, by project and branch"),
            panel: { AnyView(RadarPanel()) },
            sidebar: { AnyView(RadarSidebarSection()) },
            sidebarSummary: { AnyView(RadarSummary()) },
            // The card shows while something's running, and slides in when a server starts.
            sidebarIsEmpty: { !RadarStore.shared.hasRunning },
            liveCommands: {
                RadarStore.shared.servers.filter(\.isUp).map { s in
                    ToolCommand(id: "open-\(s.port)", title: String(localized: "Open \(s.shortName)"),
                                subtitle: [s.isWorktree ? s.project : s.branch, "localhost:\(s.port)"].filter { !$0.isEmpty }.joined(separator: " · "),
                                symbol: "dot.radiowaves.left.and.right", keywords: ["localhost", "dev", "server", s.project, s.branch, s.framework]) { browser in
                        RadarOpen.open(s, in: browser)
                    }
                }
            }))

        workbench.register(Tool(
            id: "performance", title: String(localized: "Performance"), symbol: "gauge.with.dots.needle.33percent",
            summary: String(localized: "How hard Browsa is working, and which tabs are busy"),
            panel: { AnyView(PerformancePanel()) }))

    }

    /// An extension with a side panel becomes a panel tool, owned by that extension.
    static func sync(extensions: [EngineExtension], in workbench: Workbench) {
        for t in workbench.tools {
            if case .plugin(let id) = t.owner, !extensions.contains(where: { $0.id == id }) { workbench.unregister(owner: t.owner) }
        }
        for ext in extensions where ext.panelURL != nil { registerPanel(for: ext, in: workbench) }
    }

    static func registerPanel(for ext: EngineExtension, in workbench: Workbench) {
        workbench.register(Tool(
            id: "ext:" + ext.id, title: ext.name, symbol: "puzzlepiece.extension",
            summary: String(localized: "\(ext.name)'s side panel"), owner: .plugin(ext.id),
            panel: { AnyView(ExtensionPanelView(extensionID: ext.id)) }))
    }
}
