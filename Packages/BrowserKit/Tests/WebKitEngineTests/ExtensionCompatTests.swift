#if os(macOS)
import Foundation
import JavaScriptCore
import Testing
@testable import WebKitEngine

@Suite struct ExtensionCompatTests {
    @Test func classicWorkerEntrySitsBesideNestedWorker() throws {
        try withPreparedExtension(worker: "js/backgroundLoader.js") { target, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] as? String == "js/_browsa_background.js")
            let entry = try String(contentsOf: target.appending(path: "js/_browsa_background.js"), encoding: .utf8)
            #expect(entry.contains("'../_browsa_compat.js'"))
            #expect(entry.contains("'backgroundLoader.js'"))
            #expect(!entry.contains("'js/backgroundLoader.js'"))
            #expect(!FileManager.default.fileExists(atPath: target.appending(path: "_browsa_background.js").path))
        }
    }

    @Test func classicWorkerEntryUsesRelativePathsAtRootAndInDeepFolders() throws {
        try withPreparedExtension(worker: "background.js") { target, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] as? String == "_browsa_background.js")
            let entry = try String(contentsOf: target.appending(path: "_browsa_background.js"), encoding: .utf8)
            #expect(entry.contains("'_browsa_compat.js'"))
            #expect(entry.contains("'background.js'"))
            #expect(!entry.contains("'/"))
        }
        try withPreparedExtension(worker: "js/workers/background.js") { target, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] as? String == "js/workers/_browsa_background.js")
            let entry = try String(contentsOf: target.appending(path: "js/workers/_browsa_background.js"), encoding: .utf8)
            #expect(entry.contains("'../../_browsa_compat.js'"))
            #expect(entry.contains("'background.js'"))
            #expect(!entry.contains("'js/workers/background.js'"))
        }
    }

    @Test func moduleWorkerKeepsItsRootEntry() throws {
        try withPreparedExtension(worker: "js/background.js", type: "module") { target, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] as? String == "_browsa_background.js")
            let entry = try String(contentsOf: target.appending(path: "_browsa_background.js"), encoding: .utf8)
            #expect(entry.contains("import './_browsa_compat.js';"))
            #expect(entry.contains("import './js/background.js';"))
            #expect(!FileManager.default.fileExists(atPath: target.appending(path: "js/_browsa_background.js").path))
        }
    }

    /// NordPass: saving a key from a worker stops it for good in WebKit, so its background is a page.
    @Test func listedBackgroundRunsAsAPage() throws {
        let nordPass = "chrome:eiaeiblijfjekdanodkjadfinkhbfgcd"
        try withPreparedExtension(worker: "js/background.js", id: nordPass) { target, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] == nil)
            #expect(background["scripts"] as? [String] == [ExtensionCompat.compatFile, "js/background.js"])
            #expect(FileManager.default.fileExists(atPath: target.appending(path: ExtensionCompat.keepAlivePage).path))
        }
        // A module can't be listed among scripts, so one stays a worker.
        try withPreparedExtension(worker: "js/background.js", type: "module", id: nordPass) { _, manifest in
            let background = try #require(manifest["background"] as? [String: Any])
            #expect(background["service_worker"] as? String == "_browsa_background.js")
        }
    }

    @Test func contentScriptsGetOnlyTheIdleCallbackPrelude() throws {
        let contentScripts: [[String: Any]] = [
            ["matches": ["https://*/*"], "js": ["orchestrator.js"], "run_at": "document_end", "all_frames": true],
            ["matches": ["https://*/*"], "js": ["webauthn.js"], "run_at": "document_start", "world": "MAIN", "all_frames": false],
            ["matches": ["https://*/*"], "css": ["styles.css"]],
        ]
        try withPreparedExtension(worker: "background.js", contentScripts: contentScripts) { target, manifest in
            let prepared = try #require(manifest["content_scripts"] as? [[String: Any]])
            #expect(prepared.count == 3)
            #expect(prepared[0]["js"] as? [String] == [ExtensionCompat.contentCompatFile, "orchestrator.js"])
            #expect(prepared[0]["run_at"] as? String == "document_end")
            #expect(prepared[0]["all_frames"] as? Bool == true)
            #expect(prepared[0]["world"] == nil)
            #expect(prepared[1]["js"] as? [String] == [ExtensionCompat.contentCompatFile, "webauthn.js"])
            #expect(prepared[1]["world"] as? String == "MAIN")
            #expect(prepared[1]["run_at"] as? String == "document_start")
            #expect(prepared[2]["js"] == nil)
            #expect(prepared[2]["css"] as? [String] == ["styles.css"])

            let prelude = try String(contentsOf: target.appending(path: ExtensionCompat.contentCompatFile), encoding: .utf8)
            #expect(prelude.contains("globalThis.requestIdleCallback"))
            #expect(prelude.contains("globalThis.cancelIdleCallback"))
            #expect(!prelude.contains("sendNativeMessage"))
            #expect(!prelude.contains("browsa.offscreen"))
        }
    }

    @Test func contentCompatPreludeIsNotDuplicated() throws {
        let contentScripts: [[String: Any]] = [
            ["matches": ["https://*/*"], "js": [ExtensionCompat.contentCompatFile, "orchestrator.js"]],
        ]
        try withPreparedExtension(worker: "background.js", contentScripts: contentScripts) { _, manifest in
            let prepared = try #require(manifest["content_scripts"] as? [[String: Any]])
            #expect(prepared[0]["js"] as? [String] == [ExtensionCompat.contentCompatFile, "orchestrator.js"])
        }
    }

    @Test func contentCompatPreludeSchedulesAndCancelsIdleCallbacks() throws {
        let resource = try #require(Bundle.module.url(forResource: "extension-content-compat", withExtension: "js"))
        let prelude = try String(contentsOf: resource, encoding: .utf8)
        let context = try #require(JSContext())
        context.evaluateScript("""
        var __timers = new Map();
        var __nextTimer = 0;
        globalThis.setTimeout = (fn) => {
          const id = ++__nextTimer;
          __timers.set(id, () => { __timers.delete(id); fn(); });
          return id;
        };
        globalThis.clearTimeout = (id) => { __timers.delete(id); };
        """)
        context.evaluateScript(prelude)
        let result = context.evaluateScript("""
        (() => {
          const calls = [];
          const cancelled = requestIdleCallback(() => calls.push('cancelled'));
          cancelIdleCallback(cancelled);
          const kept = requestIdleCallback((deadline) => calls.push({
            didTimeout: deadline.didTimeout,
            remaining: deadline.timeRemaining(),
          }));
          const timer = __timers.get(kept);
          const timerExisted = typeof timer === 'function';
          if (timer) timer();
          return JSON.stringify({ calls, timerExisted, timersLeft: __timers.size });
        })()
        """)
        let data = try #require(result?.toString().data(using: .utf8))
        let value = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(value["timerExisted"] as? Bool == true)
        #expect(value["timersLeft"] as? Int == 0)
        let calls = try #require(value["calls"] as? [[String: Any]])
        #expect(calls.count == 1)
        #expect(calls[0]["didTimeout"] as? Bool == false)
        let remaining = try #require(calls[0]["remaining"] as? Double)
        #expect((0...50).contains(remaining))
    }

    private func withPreparedExtension(worker: String, type: String? = nil, id: String = "chrome:worker-path-test",
                                       contentScripts: [[String: Any]]? = nil,
                                       _ body: (URL, [String: Any]) throws -> Void) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "ExtensionCompatTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let source = root.appending(path: "source")
        let workerURL = source.appending(path: worker)
        try fm.createDirectory(at: workerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "// worker".write(to: workerURL, atomically: true, encoding: .utf8)
        var background: [String: Any] = ["service_worker": worker]
        if let type { background["type"] = type }
        var manifest: [String: Any] = [
            "manifest_version": 3,
            "name": "Worker path test",
            "description": "Worker path test",
            "version": "1.0",
            "background": background,
            "permissions": [],
        ]
        if let contentScripts { manifest["content_scripts"] = contentScripts }
        try JSONSerialization.data(withJSONObject: manifest).write(to: source.appending(path: "manifest.json"))
        let target = try ExtensionCompat.prepare(source, id: id, in: root.appending(path: "prepared"))
        let prepared = try JSONSerialization.jsonObject(with: Data(contentsOf: target.appending(path: "manifest.json")))
        try body(target, try #require(prepared as? [String: Any]))
    }
}
#endif
