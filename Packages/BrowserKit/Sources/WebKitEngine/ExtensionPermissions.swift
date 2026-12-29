#if os(macOS)
import Foundation
import WebKit
import BrowserEngine

/// What an extension's own manifest asks for: what it needs from the start, and what it may ask for later.
struct DeclaredPermissions: Equatable {
    var required: Set<String> = [], optional: Set<String> = []
    var requiredSites: Set<String> = [], optionalSites: Set<String> = []

    static func isSite(_ p: String) -> Bool { p == "<all_urls>" || p.contains("://") }

    init(manifest: [String: Any]) {
        func strings(_ key: String) -> [String] { manifest[key] as? [String] ?? [] }
        // Manifest V2 mixes sites in with permissions; V3 keeps them apart.
        let needs = strings("permissions"), may = strings("optional_permissions")
        required = Set(needs.filter { !Self.isSite($0) })
        optional = Set(may.filter { !Self.isSite($0) }).subtracting(required)
        let scripts = (manifest["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
        requiredSites = Set(needs.filter(Self.isSite) + strings("host_permissions") + scripts)
        optionalSites = Set(may.filter(Self.isSite) + strings("optional_host_permissions")).subtracting(requiredSites)
    }

    init?(folder: URL) {
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.init(manifest: manifest)
    }
}

/// What you said yes to after adding an extension, by catalog id: permission names and site patterns.
/// Nothing here means it has only what the add sheet listed.
enum ExtensionGrants {
    static let key = "extensions.optionalGrants"
    private static var all: [String: [String]] { UserDefaults.standard.dictionary(forKey: key) as? [String: [String]] ?? [:] }

    static func of(_ id: String) -> Set<String> { Set(all[id] ?? []) }
    static func set(_ id: String, _ grants: Set<String>) {
        var all = all
        all[id] = grants.isEmpty ? nil : grants.sorted()
        UserDefaults.standard.set(all, forKey: key)
    }
}

/// `chrome.permissions`, answered by Browsa. WebKit's own can't be: it knows only some of Chrome's permissions,
/// and Browsa adds nativeMessaging to every extension for its bridges, so WebKit calls that one granted whether
/// or not you were asked. The compat script sends every call to `browsa.permissions`; extensions that run without
/// that script (Safari's) reach `ask` through WebKit's prompts instead.
@available(macOS 15.4, *)
extension WebKitExtensions {
    static let permissionsBridge = "browsa.permissions"

    struct PermissionProblem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    func declaredPermissions(_ id: String, _ context: WKWebExtensionContext) -> DeclaredPermissions {
        declared[id] ?? DeclaredPermissions(manifest: context.webExtension.manifest)
    }

    /// Whether it has `permission` now: needed from the start and so on the add sheet, or allowed since.
    func holds(_ permission: String, _ id: String) -> Bool {
        guard let asked = declared[id] else { return false }
        return asked.required.contains(permission) || (asked.optional.contains(permission) && ExtensionGrants.of(id).contains(permission))
    }

    static func pattern(_ site: String) -> WKWebExtension.MatchPattern? {
        site == "<all_urls>" ? everyWebsite : try? WKWebExtension.MatchPattern(string: site)
    }

    static func covers(_ sites: some Sequence<String>, _ site: String) -> Bool {
        guard let wanted = pattern(site), !reachesExtensionPages(wanted) else { return false }
        return sites.contains { pattern($0)?.matches(wanted, options: [.ignorePaths]) ?? false }
    }

    /// The sites you allowed since, that its manifest still names.
    func allowedSites(_ id: String, _ context: WKWebExtensionContext) -> [WKWebExtension.MatchPattern] {
        let asked = declaredPermissions(id, context), named = asked.requiredSites.union(asked.optionalSites)
        return ExtensionGrants.of(id).filter { DeclaredPermissions.isSite($0) && Self.covers(named, $0) }.compactMap(Self.pattern)
    }

    private func canReach(_ site: String, _ context: WKWebExtensionContext) -> Bool {
        guard let wanted = Self.pattern(site) else { return false }
        return context.currentPermissionMatchPatterns.contains { $0.matches(wanted, options: [.ignorePaths]) }
    }

    /// An extension wants something it doesn't have. True once it may: it had it, or you said yes just now.
    /// Nothing outside its manifest can be asked for, and a No holds for half a minute, so it can't nag.
    func ask(_ context: WKWebExtensionContext, permissions: Set<String>, sites: Set<String>, gesture: Bool) async throws -> Bool {
        let id = catalogID(for: context), asked = declaredPermissions(id, context)
        let named = asked.requiredSites.union(asked.optionalSites)
        guard permissions.isSubset(of: asked.required.union(asked.optional)), sites.allSatisfy({ Self.covers(named, $0) }) else {
            throw PermissionProblem("Only permissions specified in the manifest may be requested.")
        }
        // One question at a time: two at once would cover each other.
        let before = asking[id]
        let answer = Task { @MainActor [weak self] () -> Bool in
            _ = await before?.value
            guard let self else { return false }
            let held = ExtensionGrants.of(id)
            let newPermissions = permissions.subtracting(asked.required).subtracting(held)
            let newSites = sites.filter { !self.canReach($0, context) }
            if newPermissions.isEmpty, newSites.isEmpty { return true }
            if let no = self.refused[id], Date.now.timeIntervalSince(no) < 30 { return false }
            let justPressed = self.pressed[id].map { Date.now.timeIntervalSince($0) < 60 } ?? false
            guard gesture || justPressed, let host = self.host else { return false }
            guard await host.allowExtension(id: id, name: context.webExtension.displayName ?? id,
                                            permissions: newPermissions, sites: newSites) else {
                self.refused[id] = .now
                return false
            }
            // Kept before the extension hears: its popup may have closed under the question.
            ExtensionGrants.set(id, ExtensionGrants.of(id).union(newPermissions).union(newSites))
            self.grant(context, id: id)
            return true
        }
        asking[id] = answer
        return await answer.value
    }

    func handlePermissions(_ message: Any, for context: WKWebExtensionContext, reply: @escaping (Any?, (any Error)?) -> Void) {
        let body = message as? [String: Any] ?? [:]
        let id = catalogID(for: context), asked = declaredPermissions(id, context)
        let permissions = Set(body["permissions"] as? [String] ?? []), sites = Set(body["origins"] as? [String] ?? [])
        switch body["action"] as? String {
        case "contains":
            reply(permissions.allSatisfy { holds($0, id) } && sites.allSatisfy { canReach($0, context) }, nil)
        case "getAll":
            let every = asked.requiredSites.union(asked.optionalSites).contains("<all_urls>")
            reply(["permissions": asked.required.union(asked.optional).filter { holds($0, id) }.sorted(),
                   "origins": context.currentPermissionMatchPatterns.map { every && $0.matchesAllHosts ? "<all_urls>" : $0.string }.sorted()], nil)
        case "request":
            Task {
                do { reply(try await ask(context, permissions: permissions, sites: sites, gesture: body["gesture"] as? Bool ?? false), nil) }
                catch { reply(nil, error) }
            }
        case "remove":
            guard permissions.isDisjoint(with: asked.required), !sites.contains(where: { Self.covers(asked.requiredSites, $0) }) else {
                return reply(nil, PermissionProblem("You cannot remove required permissions."))
            }
            setOptional(id, permissions.union(sites), allowed: false)
            reply(true, nil)
        default:
            reply(nil, PermissionProblem("Unknown permissions action"))
        }
    }

    /// The switches on the extension's page, and an extension giving something back.
    func setOptional(_ id: String, _ items: Set<String>, allowed: Bool) {
        let now = ExtensionGrants.of(id)
        ExtensionGrants.set(id, allowed ? now.union(items) : now.subtracting(items))
        refused[id] = nil
        guard let context = contexts[id] else { return }
        grant(context, id: id)
        guard !allowed else { return }
        // What was running on the strength of it stops now, not at the next launch.
        if items.contains("nativeMessaging") { ExtensionNativeHosts.stopAll(for: id) }
        if items.contains("tabCapture") { ExtensionTabAudio.stop(for: id) }
        if items.contains("proxy") { ExtensionProxy.release(id) }
    }
}
#endif
