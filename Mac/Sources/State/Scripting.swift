import AppKit
import BrowserCore

/// What AppleScript, Shortcuts and Raycast can do with Browsa (Resources/Browsa.sdef). macOS asks the user before
/// another app may use it. Private tabs aren't listed, and there's no way to run code in a page or read what's on it.
extension AppDelegate {
    func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        ["scriptTabs", "scriptActiveTab", "scriptSpaceNames"].contains(key)
    }

    @objc var scriptTabs: [ScriptTab] { library.regularSpaces.flatMap { s in s.allTabs.map { ScriptTab($0, in: s) } } }
    @objc var scriptSpaceNames: [String] { library.regularSpaces.map(\.name) }
    @objc var scriptActiveTab: ScriptTab? {
        guard let tab = library.activeWindow?.currentTab, !tab.isPrivate, let space = library.space(containing: tab), !space.isPrivate else { return nil }
        return ScriptTab(tab, in: space)
    }
    @objc(valueInScriptTabsWithUniqueID:) func scriptTab(id: String) -> ScriptTab? { scriptTabs.first { $0.uniqueID == id } }
}

@objc(BrowsaScriptTab) @MainActor
final class ScriptTab: NSObject {
    let tab: BrowserTab
    @objc nonisolated let uniqueID: String
    @objc let title: String, address: String, space: String
    @objc let pinned: Bool, playing: Bool

    init(_ tab: BrowserTab, in s: Space) {
        self.tab = tab
        (uniqueID, title, address, space) = (tab.id.uuidString, tab.displayTitle, tab.url?.absoluteString ?? "", s.name)
        (pinned, playing) = (tab.isPinned, tab.media.isAudible)
    }

    // MARK: What a script can tell a tab to do

    @objc(scriptSwitchTo:) func switchTo(_ command: NSScriptCommand) {
        guard let library = scriptLibrary, let browser = library.activeWindow else {
            _ = command.answer("Browsa has no window open.")
            return
        }
        // Another window's tab opens over there, and this one stays on its Space.
        browser.select(tab)
        NSApp.activate()
        library.window(showing: tab)?.nsWindow?.makeKeyAndOrderFront(nil)
    }
    @objc(scriptClose:) func close(_ command: NSScriptCommand) { scriptLibrary?.close(tab) }
    @objc(scriptReload:) func reload(_ command: NSScriptCommand) { scriptLibrary?.existingController(for: tab)?.page.reload() }

    override nonisolated var objectSpecifier: NSScriptObjectSpecifier? {
        guard let app = NSScriptClassDescription(for: NSApplication.self) else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: app, containerSpecifier: nil, key: "scriptTabs", uniqueID: uniqueID)
    }
}

/// Scripts arrive on the main thread, one at a time. `work` gives back what went wrong, if anything did.
extension NSScriptCommand {
    func answer(_ problem: String?) -> Any? {
        guard let problem else { return nil }
        scriptErrorNumber = errOSAGeneralError
        scriptErrorString = problem
        return nil
    }
}

@MainActor var scriptLibrary: Library? { AppDelegate.current?.library }

@objc(BrowsaOpenCommand)
final class ScriptOpenCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let text = directParameter as? String ?? "", name = evaluatedArguments?["space"] as? String
        return answer(MainActor.assumeIsolated { Self.open(text, inSpace: name) })
    }

    @MainActor private static func open(_ text: String, inSpace name: String?) -> String? {
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
            return "Give an address that starts with https:// or http://."
        }
        guard let library = scriptLibrary else { return "Browsa is still starting." }
        guard let name else { library.openExternal(url); return nil }
        guard let space = library.regularSpaces.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            return "There’s no Space named “\(name)”."
        }
        guard let browser = library.activeWindow else { return "Browsa has no window open." }
        browser.selectSpace(space)
        browser.newTab(url: url)
        NSApp.activate()
        return nil
    }
}
