#if os(macOS)
import Foundation
import CryptoKit

/// Prepares an unpacked extension built for Chrome to run in WebKit: copies it into Browsa's own
/// folder and puts compat scripts in front of its background, extension pages and manifest content
/// scripts (see those files). The source folder isn't changed.
enum ExtensionCompat {
    static let compatFile = "_browsa_compat.js"
    static let contentCompatFile = "_browsa_content_compat.js"
    static let entryFile = "_browsa_background.js"
    static let diagnosticsFile = "_browsa_diagnostics.js"
    static let keepAlivePage = "_browsa_keepalive.html"

    /// Extensions whose background runs as a hidden page rather than a service worker. WebKit runs an
    /// extension's worker on its web process's main thread, and saving a CryptoKey (to IndexedDB) from a
    /// worker waits for that same thread, so the background stops for good and its popup never loads.
    /// From a page the save doesn't wait. NordPass saves one as it starts. Only for a background that
    /// is one plain script and uses nothing a page lacks (importScripts, clients, skipWaiting).
    static let backgroundAsPage: Set<String> = [
        "chrome:eiaeiblijfjekdanodkjadfinkhbfgcd", // NordPass
    ]

    /// The prepared copy of `source`, under `root`. Re-made each time, so it follows the source.
    static func prepare(_ source: URL, id: String, in root: URL) throws -> URL {
        let fm = FileManager.default
        let target = root.appending(path: folderName(for: id), directoryHint: .isDirectory)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: target)

        let manifestURL = target.appending(path: "manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] else {
            return target
        }
        guard let compat = Bundle.module.url(forResource: "extension-compat", withExtension: "js"),
              let contentCompat = Bundle.module.url(forResource: "extension-content-compat", withExtension: "js") else { return target }
        try fm.copyItem(at: compat, to: target.appending(path: compatFile))
        try fm.copyItem(at: contentCompat, to: target.appending(path: contentCompatFile))
        var preludes = [compatFile]
        #if DEBUG
        if ProcessInfo.processInfo.environment["BROWSA_EXT_DIAGNOSTICS"] != nil,
           let diagnostics = Bundle.module.url(forResource: "extension-diagnostics", withExtension: "js") {
            try fm.copyItem(at: diagnostics, to: target.appending(path: diagnosticsFile))
            preludes.append(diagnosticsFile)
        }
        #endif

        // Content scripts get only the small API prelude, never the background's native bridges. Proton's
        // detector calls requestIdleCallback, which WebKit lacks. Scripts it injects later with
        // scripting.executeScript inherit the same isolated or MAIN world, covering client.js/elements.js.
        if var contentScripts = manifest["content_scripts"] as? [[String: Any]] {
            for index in contentScripts.indices {
                guard let files = contentScripts[index]["js"] as? [String],
                      !files.isEmpty, !files.contains(contentCompatFile) else { continue }
                contentScripts[index]["js"] = [contentCompatFile] + files
            }
            manifest["content_scripts"] = contentScripts
        }

        // The extension's own pages (popup, options, onboarding) get the compat script too: they use the
        // same missing APIs and user-agent checks as the background.
        if let files = fm.enumerator(at: target, includingPropertiesForKeys: nil) {
            for case let file as URL in files where file.pathExtension.lowercased() == "html" {
                guard var html = try? String(contentsOf: file, encoding: .utf8), !html.contains(compatFile) else { continue }
                let tag = preludes.map { "<script src=\"/\($0)\"></script>" }.joined()
                if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                    html.insert(contentsOf: tag, at: head.upperBound)
                } else {
                    html = tag + html
                }
                try? html.write(to: file, atomically: true, encoding: .utf8)
            }
        }
        // A hidden extension page Browsa keeps open (see WebKitExtensions.startKeepAlive). Its script is a
        // separate file because extension pages may not run inline scripts.
        if manifest["background"] != nil {
            try """
            <!doctype html><meta charset="utf-8"><title>Browsa keep-alive</title><script src="_browsa_keepalive.js"></script>
            """.write(to: target.appending(path: keepAlivePage), atomically: true, encoding: .utf8)
            try """
            // Called by Browsa every 20 s, and on its own here: an incoming event keeps the background
            // from being unloaded as idle (WebKit stops a service worker that gets no events, and once
            // stopped its own timers never run again). A worker's first seconds are when it's likeliest
            // to be stopped (Proton Pass's was, before its own 10 s heartbeat), so this page also pings
            // at once and every 5 s for the first minute, then leaves it to Browsa's timer.
            function ping() { try { chrome.runtime.sendMessage({ name: 'browsa-keepalive' }).catch(() => {}); } catch (e) {} return Date.now(); }
            ping();
            const early = setInterval(ping, 5000);
            setTimeout(() => clearInterval(early), 60000);
            """.write(to: target.appending(path: "_browsa_keepalive.js"), atomically: true, encoding: .utf8)
        }
        if var background = manifest["background"] as? [String: Any] {
            if let worker = background["service_worker"] as? String, isSafePath(worker) {
                let module = (background["type"] as? String) == "module"
                if backgroundAsPage.contains(id), !module {
                    background = ["scripts": preludes + [worker]]
                } else if module {
                    // Module specifiers resolve against the importing file, so the entry can sit at the root.
                    let entry = (preludes + [worker]).map { "import './\($0)';\n" }.joined()
                    try entry.write(to: target.appending(path: entryFile), atomically: true, encoding: .utf8)
                    background["service_worker"] = entryFile
                } else {
                    // A classic worker's importScripts paths resolve against the entry's URL. Put the entry
                    // beside the original worker so its own relative imports keep working, and import that
                    // worker by its sibling name: "js/backgroundLoader.js" from inside js/ would resolve as
                    // js/js/backgroundLoader.js (Save to Cosmos's loader then fails and no click handler runs).
                    let dir = (worker as NSString).deletingLastPathComponent
                    let up = dir.isEmpty ? "" : String(repeating: "../", count: dir.components(separatedBy: "/").filter { !$0.isEmpty }.count)
                    let entryDir = dir.isEmpty ? target : target.appending(path: dir)
                    try fm.createDirectory(at: entryDir, withIntermediateDirectories: true)
                    let sibling = (worker as NSString).lastPathComponent
                    let entry = "importScripts(\((preludes.map { "\(up)\($0)" } + [sibling]).map { "'\($0)'" }.joined(separator: ", ")));\n"
                    try entry.write(to: entryDir.appending(path: entryFile), atomically: true, encoding: .utf8)
                    background["service_worker"] = dir.isEmpty ? entryFile : dir + "/" + entryFile
                }
            } else if let scripts = background["scripts"] as? [String] {
                background["scripts"] = preludes + scripts
            }
            manifest["background"] = background
        }
        // The compat script's WebSocket stand-in talks to Browsa over native messaging.
        var permissions = (manifest["permissions"] as? [String]) ?? []
        if manifest["background"] != nil, !permissions.contains("nativeMessaging") {
            permissions.append("nativeMessaging")
            manifest["permissions"] = permissions
        }
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: manifestURL)
        return target
    }

    /// A folder name for an extension id. Ids can hold anything (a folder extension's is its path), so
    /// readable characters are kept and a hash keeps names apart.
    static func folderName(for id: String) -> String {
        let readable = String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }.suffix(40))
        let hash = SHA256.hash(data: Data(id.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return "\(readable)-\(hash)"
    }

    /// Paths written into the generated entry: plain relative file paths only.
    private static func isSafePath(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("..") && path.allSatisfy { $0.isLetter || $0.isNumber || "._/-".contains($0) }
    }
}
#endif
