import AppKit
import SwiftUI
import BrowserCore
import BrowserEngine
import Extensibility

/// A last look at each step before it happens, for callers that want one (Chat). Answers why not, or nil.
enum AgentConfirm {
    struct Step: Sendable { let kind: String, label: String?, submits: Bool, host: String }
    @TaskLocal static var current: (@MainActor @Sendable (Step) async -> String?)?
}

/// The tools Browsa itself gives agents: tabs, pages and Margin notes.
///
/// Made to be quick and cheap for an agent. A page comes back as text with everything usable marked and
/// numbered in place, only as much as is on screen when it's long. An action answers with what changed,
/// so there's no need to read the page again, and `page_do` takes a whole form in one call. Nothing waits
/// for a fixed time: each step goes on as soon as the page has settled.
@MainActor
enum BrowserAgentTools {
    static let world = AgentPageScript.world
    static let noTab = "No such tab. Open one with tab_open, or pass a tab id from tabs_list."

    static func register(in toolbox: AgentToolbox, bridge: AgentBridge) {
        let tabArg: JSONValue = ["type": "string", "description": "Tab id. Default: the newest tab in the Agent space."]
        let ref: JSONValue = ["type": "number", "description": "Number from the page"]
        let selector: JSONValue = ["type": "string", "description": "CSS selector, instead of ref"]

        toolbox.register(AgentTool(
            name: "tabs_list", title: "List tabs",
            description: """
            Tabs in the Agent space, which are yours to use. The user's own tabs (never private ones) are \
            listed too if they allow it; using one of those asks them first.
            """,
            readOnly: true
        ) { _, caller in
            let mine = bridge.allTabs.filter(bridge.isInAgentSpace)
            let others = bridge.allTabs.filter { !bridge.isInAgentSpace($0) }
            var seesYours = false
            if !others.isEmpty { seesYours = await bridge.ask(.yourTabs, caller: caller.name, action: "See your open tabs") }
            let tabs: [JSONValue] = (mine + (seesYours ? others : [])).map { t in
                var o: [String: JSONValue] = [
                    "id": .string(AgentBridge.shortID(t)),
                    "title": .string(t.title),
                    "url": .string(t.url?.absoluteString ?? ""),
                ]
                if !bridge.isInAgentSpace(t) { o["space"] = .string(bridge.space(of: t)?.name ?? ""); o["users"] = .bool(true) }
                let notes = openCount(t.url, bridge)
                if notes > 0 { o["openNotes"] = .number(Double(notes)) }
                if bridge.holds[t.id] != nil { o["userHasControl"] = .bool(true) }
                return .object(o)
            }
            if !others.isEmpty, !seesYours {
                return .json(["tabs": .array(tabs), "note": "The user didn't share their own tabs. These are the Agent space's."])
            }
            return .json(.array(tabs))
        })

        toolbox.register(AgentTool(
            name: "tab_open", title: "Open a page",
            description: "Opens a URL in a new tab in the Agent space, where the user can watch, and returns the page as page_read does.",
            inputSchema: ["type": "object", "required": ["url"], "properties": [
                "url": ["type": "string"],
                "read": ["type": "boolean", "description": "false: only open it."],
            ]],
            readOnly: false
        ) { args, caller in
            guard let url = webURL(args["url"]?.string) else { return .error("Give a full web address, like https://example.com") }
            let tab = bridge.openTab(url, show: args["show"]?.bool ?? true)
            bridge.prepare(tab)
            bridge.narrate(tab, caller: caller.name, tool: "tab_open", label: nil, url: url)
            await loaded(tab, bridge)
            return try await arrived(tab, bridge, read: args["read"]?.bool ?? true)
        })

        toolbox.register(AgentTool(
            name: "tab_close", title: "Close a tab",
            description: "Closes a tab in the Agent space that you no longer need.",
            inputSchema: ["type": "object", "required": ["tab"], "properties": ["tab": ["type": "string"]]],
            readOnly: false
        ) { args, _ in
            guard let id = args["tab"]?.string, let tab = bridge.tab(id) else { return .error(noTab) }
            guard bridge.isInAgentSpace(tab) else { return .error("That's the user's own tab. Only they close those.") }
            bridge.close(tab)
            return .text("Closed.")
        })

        toolbox.register(AgentTool(
            name: "page_navigate", title: "Navigate",
            description: "Goes to a URL in a tab, or back, forward or reload. Returns the page as page_read does.",
            inputSchema: ["type": "object", "properties": [
                "tab": tabArg,
                "url": ["type": "string"],
                "action": ["type": "string", "enum": ["back", "forward", "reload"]],
                "read": ["type": "boolean", "description": "false: only go there."],
            ]],
            readOnly: false
        ) { args, _ in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            let c = bridge.controller(for: tab)
            let action = args["action"]?.string
            let url = webURL(args["url"]?.string)
            guard url != nil || ["back", "forward", "reload"].contains(action) else {
                return .error("Give a web address (http or https) or an action.")
            }
            _ = try? await script("return B.leaving();", tab, bridge)
            bridge.leads(tab)
            switch action {
            case "back": c.page.goBack()
            case "forward": c.page.goForward()
            case "reload": c.page.reload()
            default: if let url { c.load(url, source: .link) }
            }
            await loaded(tab, bridge)
            return try await arrived(tab, bridge, read: args["read"]?.bool ?? true)
        })

        toolbox.register(AgentTool(
            name: "page_read", title: "Read the page",
            description: """
            The page as text in reading order. Things you can use are marked in place with a number: [12:More] \
            is a link, [13 button:Add], [14 field:Email ="a@b.c"], [15 checkbox:Agree (off)]. A long page gives \
            what's on screen and says how much more there is. Also lists open Margin notes: the user's feedback.
            """,
            inputSchema: ["type": "object", "properties": [
                "tab": tabArg,
                "find": ["type": "string", "description": "Only the lines with this text, and their neighbours. The cheapest way to look for something."],
                "selector": ["type": "string", "description": "Only this part of the page"],
                "scope": ["type": "string", "enum": ["auto", "view", "page"], "description": "view: what's on screen. page: all of it."],
                "links": ["type": "boolean", "description": "Include link addresses"],
                "offset": ["type": "number"],
                "maxCharacters": ["type": "number", "description": "Default 12000"],
            ]],
            readOnly: true
        ) { args, _ in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            var options: [String: JSONValue] = ["max": .number(max(200, args["maxCharacters"]?.double ?? 12000))]
            for key in ["find", "selector", "scope", "links", "offset"] { options[key] = args[key] }
            return try await read(tab, bridge, options: options)
        })

        toolbox.register(AgentTool(
            name: "page_screenshot", title: "Screenshot",
            description: "What the tab looks like now, for when looks matter; page_read is cheaper. Works for tabs nobody is watching.",
            inputSchema: ["type": "object", "properties": [
                "tab": tabArg, "detail": ["type": "boolean", "description": "Sharper, and costs more"],
            ]],
            readOnly: true
        ) { args, _ in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            // Before and after, so the picture is of a page the agent may see.
            _ = try await script("return true;", tab, bridge)
            let image = await bridge.controller(for: tab).page.snapshot()
            _ = try await script("return true;", tab, bridge)
            guard let image,
                  let data = jpeg(image, width: args["detail"]?.bool == true ? 1568 : 1000) else {
                return .error("Browsa can only take a screenshot of a tab that's showing. Open the Agent space in a window.")
            }
            return AgentTool.Result([.image(base64: data.base64EncodedString(), mimeType: "image/jpeg")])
        })

        toolbox.register(AgentTool(
            name: "page_click", title: "Click",
            description: "Clicks something, and returns what changed on the page, or the new page.",
            inputSchema: ["type": "object", "properties": [
                "tab": tabArg, "ref": ref, "selector": selector,
                "text": ["type": "string", "description": "Its exact name, instead of ref"],
            ]],
            readOnly: false
        ) { args, caller in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            var step = args.object ?? [:]
            step["do"] = "click"
            return try await perform([.object(step)], in: tab, bridge: bridge, caller: caller.name)
        })

        toolbox.register(AgentTool(
            name: "page_type", title: "Type",
            description: """
            Fills in a field, replacing what's there; also picks an option in a select, by name, and ticks a \
            checkbox with "on" or "off". Returns what changed.
            """,
            inputSchema: ["type": "object", "required": ["text"], "properties": [
                "tab": tabArg, "ref": ref, "selector": selector,
                "text": ["type": "string"],
                "submit": ["type": "boolean", "description": "Then press Return"],
            ]],
            readOnly: false
        ) { args, caller in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            var step = args.object ?? [:]
            step["do"] = "type"
            step["value"] = step.removeValue(forKey: "text") ?? ""
            return try await perform([.object(step)], in: tab, bridge: bridge, caller: caller.name)
        })

        toolbox.register(AgentTool(
            name: "page_do", title: "Do several things",
            description: """
            Takes several steps on a page in one call, stopping at the first that fails, and returns what \
            changed. Much quicker than a call per step: fill in a whole form with it. If a step leads to another \
            page, the steps after it can only use text or selector.
            """,
            inputSchema: ["type": "object", "required": ["steps"], "properties": [
                "tab": tabArg,
                "steps": ["type": "array", "items": ["type": "object", "required": ["do"], "properties": [
                    "do": ["type": "string", "enum": ["click", "type", "press", "scroll", "hover", "wait"]],
                    "ref": ["type": "number"], "selector": ["type": "string"],
                    "text": ["type": "string", "description": "Exact name of what to use, instead of ref. wait: text to wait for."],
                    "value": ["type": "string", "description": "type: what to type or pick"],
                    "submit": ["type": "boolean", "description": "type: then press Return"],
                    "key": ["type": "string", "description": "press: Enter, Escape, Tab, ArrowDown, a…"],
                    "direction": ["type": "string", "enum": ["down", "up", "top", "bottom"]],
                    "gone": ["type": "boolean", "description": "wait: until the text is gone"],
                    "seconds": ["type": "number", "description": "wait: at most this long. Default 10"],
                ]]],
            ]],
            readOnly: false
        ) { args, caller in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            guard let steps = args["steps"]?.array, !steps.isEmpty else { return .error("Give at least one step.") }
            guard steps.count <= 40 else { return .error("At most 40 steps in one call.") }
            return try await perform(steps, in: tab, bridge: bridge, caller: caller.name)
        })

        toolbox.register(AgentTool(
            name: "page_handoff", title: "Hand over to the user",
            description: """
            Gives the tab to the user for something only they should do: signing in, a code, a CAPTCHA, a payment. \
            It shows them what you need. Then tell them, and wait until they say it's done.
            """,
            inputSchema: ["type": "object", "required": ["reason"], "properties": [
                "tab": tabArg, "reason": ["type": "string", "description": "Short: \"Sign in to GitHub\""],
            ]],
            readOnly: false
        ) { args, caller in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            withAnimation(Motion.snappy) { bridge.takeOver(tab.id, caller: caller.name, reason: args["reason"]?.string) }
            return .text("The user has the tab now. Tell them what you need, and wait until they say to carry on.")
        })

        toolbox.register(AgentTool(
            name: "page_eval", title: "Run JavaScript",
            description: "Runs JavaScript in a page on your own dev server (localhost only) and returns the result. The body is an async function body: use return.",
            inputSchema: ["type": "object", "required": ["script"], "properties": ["tab": tabArg, "script": ["type": "string"]]],
            readOnly: false
        ) { args, _ in
            guard let tab = bridge.tab(args["tab"]?.string) else { return .error(noTab) }
            let host = tab.url?.host() ?? ""
            guard AgentAccess.isLoopback(host) else { return .error("page_eval only runs on localhost pages.") }
            _ = try await bridge.allowedSite(in: tab)
            // The page's own world, so it sees the app's globals. The page has to be the localhost one: while its
            // address is still loading, the page there is the one before it, on any site.
            let source = AgentPageScript.guarded(AgentAccess.site(host)) + (args["script"]?.string ?? "")
            let raw = JSONValue(any: try await bridge.controller(for: tab).page.evaluate(source, inWorld: "page"))
            if raw["__browsaElsewhere"] != nil { return .error("The localhost page hasn't loaded yet.") }
            return .json(raw)
        })

        registerNotes(in: toolbox, bridge: bridge)
    }

    // MARK: Reading

    private static func script(_ body: String, _ tab: BrowserTab, _ bridge: AgentBridge) async throws -> JSONValue {
        var site = try await bridge.allowedSite(in: tab)
        func run() async throws -> JSONValue {
            let source = AgentPageScript.call(body, start: bridge.nextNumber[tab.id] ?? 1, only: site)
            return JSONValue(any: try await bridge.controller(for: tab).page.evaluate(source, inWorld: world))
        }
        var value = try await run()
        // One of the user's tabs, on another site than its address said: that one needs their yes as well.
        for _ in 0..<3 {
            guard let here = value["__browsaElsewhere"]?.string else { break }
            site = try await bridge.allowedSite(in: tab, host: here)
            value = try await run()
        }
        if let here = value["__browsaElsewhere"]?.string { throw AgentBridge.Refused(site: here) }
        if let next = value["next"]?.double { bridge.nextNumber[tab.id] = Int(next) }
        return value
    }

    private static func json(_ value: JSONValue) -> String {
        (try? value.data()).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func read(_ tab: BrowserTab, _ bridge: AgentBridge, options: [String: JSONValue]) async throws -> AgentTool.Result {
        let page = try await script("return B.outline(\(json(.object(options))));", tab, bridge)
        if let error = page["error"]?.string { return .error(error) }
        var out = "tab: \(AgentBridge.shortID(tab))\n\(page["title"]?.string ?? "")\n\(page["url"]?.string ?? "")\n"
        if let text = page["text"]?.string, !text.isEmpty { out += "\n\(text)\n" }
        if let note = page["note"]?.string { out += "\n(\(note))\n" }
        if let url = tab.url {
            let notes = bridge.margin.notes(on: url).filter { note in note.status == .open }
            if !notes.isEmpty { out += "\nOpen notes from the user:\n" + json(.array(notes.map(\.agentJSON))) }
        }
        return .text(out)
    }

    /// The answer to going somewhere: the page, or why there isn't one.
    private static func arrived(_ tab: BrowserTab, _ bridge: AgentBridge, read wanted: Bool) async throws -> AgentTool.Result {
        if let error = tab.loadError { return .error("The page didn't load (tab \(AgentBridge.shortID(tab))): \(error.title). \(error.detail)") }
        if await probe(tab, bridge)?["blank"]?.bool == true {
            return .text("tab: \(AgentBridge.shortID(tab))\nThat address has no page to show. If it's a file, Browsa is downloading it for the user.")
        }
        guard wanted else {
            _ = try await script("return true;", tab, bridge)
            return .text("tab: \(AgentBridge.shortID(tab))\n\(tab.title)\n\(tab.url?.absoluteString ?? "")")
        }
        return try await read(tab, bridge, options: ["max": 12000])
    }

    // MARK: Acting

    private static func perform(_ steps: [JSONValue], in tab: BrowserTab, bridge: AgentBridge, caller: String) async throws -> AgentTool.Result {
        var said: [String] = []
        var moved = false
        let tabsBefore = Set(bridge.allTabs.map(\.id))
        _ = bridge.takeHeldBack(tab)
        _ = try await script("return B.begin();", tab, bridge)

        func report(failure: String?) async -> AgentTool.Result {
            var out = said.joined(separator: "\n")
            if let failure {
                out += (out.isEmpty ? "" : "\n") + (steps.count > 1 ? "Step \(said.count + 1) of \(steps.count) failed: " : "") + failure
            }
            for new in bridge.allTabs where !tabsBefore.contains(new.id) && bridge.isInAgentSpace(new) {
                out += "\nIt opened a new tab: \(AgentBridge.shortID(new)) \(new.url?.absoluteString ?? "")"
            }
            for what in bridge.takeHeldBack(tab) { out += "\n" + what }
            if moved {
                do {
                    if case .text(let page)? = try await arrived(tab, bridge, read: true).content.first { out += "\nNow on:\n" + page }
                } catch let refused as AgentBridge.Refused { out += "\n" + refused.localizedDescription } catch {}
            } else if let changes = try? await script("return B.changes(2500);", tab, bridge)["text"]?.string {
                // A failed first step changed nothing worth describing.
                if !changes.isEmpty { out += "\nChanged:\n" + changes } else if failure == nil { out += "\nNothing on the page changed." }
            }
            return AgentTool.Result([.text(out)], isError: failure != nil)
        }

        for step in steps {
            try Task.checkCancellation()
            if bridge.holds[tab.id] != nil { return await report(failure: AgentBridge.heldMessage) }
            let what = step["do"]?.string ?? ""
            let name = what == "type" ? "page_type" : what == "click" ? "page_click" : "page_" + what

            if what == "wait" {
                guard let text = step["text"]?.string else { return await report(failure: "wait needs the text to wait for.") }
                let gone = step["gone"]?.bool == true
                bridge.narrate(tab, caller: caller, tool: name, label: text)
                let limit = Date().addingTimeInterval(min(max(step["seconds"]?.double ?? 10, 0.1), 30))
                var there = false
                repeat {
                    there = (try? await script("return B.has(\(jsString(text)));", tab, bridge))?.bool ?? gone
                    if there != gone { break }
                    try await Task.sleep(for: .milliseconds(80))
                } while Date() < limit
                guard there != gone else { return await report(failure: "“\(text)” \(gone ? "is still there" : "didn't appear").") }
                said.append(gone ? "“\(text)” is gone." : "“\(text)” is there.")
                continue
            }
            guard ["click", "type", "press", "scroll", "hover"].contains(what) else { return await report(failure: "There is no step called “\(what)”.") }
            if what == "press", step["key"]?.string == nil { return await report(failure: "press needs a key.") }

            // Where it is first, so its name can show while the cursor travels there.
            var label: String?
            let target = json(step)
            if step["ref"] != nil || step["selector"] != nil || step["text"] != nil || what == "click" || what == "type" || what == "hover" {
                let aim = try await script("return B.aim(\(target));", tab, bridge)
                if let error = aim["error"]?.string { return await report(failure: error) }
                label = aim["label"]?.string
                bridge.narrate(tab, caller: caller, tool: name, label: label, text: aim["secret"]?.bool == true ? nil : step["value"]?.string, picks: what == "type" && aim["kind"]?.string == "select")
                if let r = aim["rect"]?.array?.compactMap(\.double), r.count == 4 {
                    await bridge.point(at: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]), in: tab, field: what == "type")
                }
                try Task.checkCancellation()
                if let why = await AgentConfirm.current?(AgentConfirm.Step(kind: what, label: label, submits: step["submit"]?.bool == true, host: tab.url?.host() ?? "")) {
                    return await report(failure: why)
                }
                if bridge.holds[tab.id] != nil { return await report(failure: AgentBridge.heldMessage) }
            } else {
                if let why = await AgentConfirm.current?(AgentConfirm.Step(kind: what, label: nil, submits: step["key"]?.string == "Enter", host: tab.url?.host() ?? "")) {
                    return await report(failure: why)
                }
                bridge.narrate(tab, caller: caller, tool: name, label: step["key"]?.string)
            }

            let from = tab.url, wasLoading = tab.isLoading
            if what == "click" { bridge.clicked(in: tab) }
            bridge.leads(tab)
            // A step that leaves the page can end the script before it answers. That's not a failure.
            let result: JSONValue?
            do { result = try await script("return B.act(\(target));", tab, bridge) }
            catch let refused as AgentBridge.Refused { return await report(failure: refused.localizedDescription) }
            catch { result = nil }
            if let error = result?["error"]?.string { return await report(failure: error) }
            let leads = what == "click" || what == "press" || step["submit"]?.bool == true
            if await settle(tab, bridge, from: from, wasLoading: wasLoading, leads: leads) { moved = true }

            let named = label.map { "“\($0)”" } ?? "it"
            var line = switch what {
            case "click": "Clicked \(named)."
            case "type": "Filled in \(named)."
            case "press": "Pressed \(step["key"]?.string ?? "")."
            case "hover": "Pointing at \(named)."
            default: "Scrolled."
            }
            if let note = result?["note"]?.string { line += " " + note }
            said.append(line)
        }
        return await report(failure: nil)
    }

    // MARK: Waiting

    private static func probe(_ tab: BrowserTab, _ bridge: AgentBridge) async -> JSONValue? {
        (try? await bridge.controller(for: tab).page.evaluate(AgentPageScript.probe, inWorld: world)).map { JSONValue(any: $0) }
    }

    /// Waits for the page to finish answering a step, and says whether it led to another page. It goes on as
    /// soon as the page has been quiet for a moment, so a plain click costs a few hundredths of a second.
    private static func settle(_ tab: BrowserTab, _ bridge: AgentBridge, from: URL?, wasLoading: Bool, leads: Bool) async -> Bool {
        let start = Date()
        func strip(_ u: URL?) -> String { u?.absoluteString.components(separatedBy: "#").first ?? "" }
        while !Task.isCancelled {
            let p = await probe(tab, bridge)
            if p?["fresh"]?.bool == true { await loaded(tab, bridge); return true }
            let elapsed = Date().timeIntervalSince(start)
            let quiet = (p?["quiet"]?.double ?? 0) / 1000, changed = p?["changed"]?.bool == true
            if tab.isLoading, !wasLoading || strip(tab.url) != strip(from) {
                // On its way to another page: worth waiting for. Only fetching something: not for long.
                if elapsed > (strip(tab.url) != strip(from) ? 15 : 2.5) { return false }
            } else if elapsed > 1.5 || (changed && quiet > 0.1) || (!changed && elapsed > (leads ? 0.3 : 0.05)) {
                return false
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    /// Waits until a page can be used: its text is there and has stopped moving. Not for every last picture
    /// and tracker, which on some sites never finish.
    static func loaded(_ tab: BrowserTab, _ bridge: AgentBridge) async {
        let start = Date()
        var usable: Date?
        while !Task.isCancelled, Date().timeIntervalSince(start) < 12 {
            if tab.loadError != nil { return }
            // On a site the user said no to: whoever asked for the page tells the agent.
            if !bridge.isInAgentSpace(tab) {
                do { _ = try await bridge.allowedSite(in: tab) } catch { return }
            }
            let elapsed = Date().timeIntervalSince(start)
            // An address that turned out to be a file: it downloads, and no page ever comes.
            if elapsed > 1.2, !tab.isLoading, await probe(tab, bridge)?["blank"]?.bool == true { return }
            if let p = await probe(tab, bridge), p["blank"]?.bool != true, p["state"]?.string != "loading" {
                if p["left"]?.bool == true {
                    // Still the old page. Going back within one page never leaves it.
                    if elapsed > 0.6, !tab.isLoading { _ = try? await script("window.__browsaLeft = false; return true;", tab, bridge); return }
                } else if p["fresh"]?.bool == true {
                    usable = Date()
                    _ = try? await script("return true;", tab, bridge)
                } else {
                    let since = usable.map { Date().timeIntervalSince($0) } ?? 0
                    if usable == nil { usable = Date() }
                    let quiet = (p["quiet"]?.double ?? 0) / 1000
                    if quiet > 0.15 || since > 1.5 {
                        let text = try? await script("return (document.body?.innerText || '').trim().length > 0;", tab, bridge)
                        if text?.bool == true || since > 3 { return }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    // MARK: Margin

    private static func registerNotes(in toolbox: AgentToolbox, bridge: AgentBridge) {
        toolbox.register(AgentTool(
            name: "notes_list", title: "List notes",
            description: """
            Margin notes: feedback the user pinned to pages ("make this button bigger"), with the quote or \
            element it's about. Your to-do list. Filter by URL prefix, e.g. http://localhost:3000. \
            To find the code for a note's element, in this order: open component.source (file:line) when \
            present; else search the code for component.name (component.chain lists the components around \
            it, nearest first), hooks.testID or hooks.text; else find the element on the page with \
            selectors (most reliable first; selector is the first of them). Component details come from \
            the page's own framework data in development builds: treat them as hints, and expect them to \
            be missing on production sites.
            """,
            inputSchema: ["type": "object", "properties": [
                "urlPrefix": ["type": "string"],
                "includeResolved": ["type": "boolean"],
            ]],
            readOnly: true
        ) { args, _ in
            let prefix = args["urlPrefix"]?.string
            let notes = args["includeResolved"]?.bool == true
                ? bridge.margin.notes.filter { note in prefix.map { p in note.url.hasPrefix(p) } ?? true }
                : bridge.margin.openNotes(under: prefix)
            return .json(.array(notes.map(\.agentJSON)))
        })

        toolbox.register(AgentTool(
            name: "notes_add", title: "Add a note",
            description: "Pins a note to a page for the user: a question, or what you changed and where to look.",
            inputSchema: ["type": "object", "required": ["url", "body"], "properties": [
                "url": ["type": "string"], "body": ["type": "string"],
                "quote": ["type": "string"], "selector": ["type": "string"],
                "selectors": ["type": "array", "items": ["type": "string"],
                              "description": "Other CSS selectors for the same element, most reliable first."],
            ]],
            readOnly: false
        ) { args, caller in
            guard let url = args["url"]?.string.flatMap(URL.init(string:)) else { return .error("Give the page's URL.") }
            let key = MarginStore.pageKey(url)
            // Only a page the agent may see: a note would tell it the title of one of the user's own tabs, and
            // whether it has some text on it.
            let open = bridge.allTabs.first(where: { tab in tab.url.map(MarginStore.pageKey) == key && bridge.maySee(tab) })
            let title = open?.title ?? ""
            // One selector, several, or both: the note keeps the full list, with `selector` first.
            let given = (args["selector"].map { [$0] } ?? []) + (args["selectors"]?.array ?? [])
            let selectors = MarginNote.Anchor.selectors(.array(given))
            let quote = args["quote"]?.string, selector = selectors.first
            // Where the anchor is now, in page coordinates, so the note keeps a pin even if the page later
            // changes and the quote or element is gone (a basket emptied on reload, say).
            var x: Double?, y: Double?
            if let open, selector != nil || quote != nil {
                let raw = try? await script("""
                    const sel = \(jsString(selector ?? "")), quote = \(jsString(quote ?? ""));
                    let r = null;
                    try { const el = sel ? document.querySelector(sel) : null; if (el) r = el.getBoundingClientRect(); } catch (e) {}
                    if (!r && quote && window.find) {
                      const s = getSelection(), saved = s.rangeCount ? s.getRangeAt(0) : null;
                      s.removeAllRanges();
                      if (window.find(quote, false, false, true)) r = s.getRangeAt(0).getBoundingClientRect();
                      s.removeAllRanges(); if (saved) s.addRange(saved);
                    }
                    return r && (r.width || r.height) ? [r.left + scrollX, r.top + scrollY] : null;
                    """, open, bridge)
                if let xy = raw?.array?.compactMap(\.double), xy.count == 2 { x = xy[0]; y = xy[1] }
            }
            let note = bridge.margin.add(MarginNote(
                url: url, pageTitle: title,
                anchor: .init(quote: quote, selector: selector, x: x, y: y,
                              selectors: selectors.count > 1 ? selectors : nil),
                body: args["body"]?.string ?? "", author: .agent(caller.name)))
            return .json(["id": .string(note.id.uuidString)])
        })

        toolbox.register(AgentTool(
            name: "notes_reply", title: "Reply to a note",
            description: "Replies on a note without resolving it, e.g. to ask the user something.",
            inputSchema: ["type": "object", "required": ["id", "body"], "properties": ["id": ["type": "string"], "body": ["type": "string"]]],
            readOnly: false
        ) { args, caller in
            guard let id = args["id"]?.string.flatMap(UUID.init(uuidString:)), bridge.margin.note(id) != nil else { return .error("No such note.") }
            bridge.margin.reply(to: id, author: .agent(caller.name), body: args["body"]?.string ?? "")
            return .text("Replied.")
        })

        toolbox.register(AgentTool(
            name: "notes_resolve", title: "Resolve a note",
            description: "Marks a note done, with a short comment on what you changed. The user can reopen it.",
            inputSchema: ["type": "object", "required": ["id"], "properties": ["id": ["type": "string"], "comment": ["type": "string"]]],
            readOnly: false
        ) { args, caller in
            guard let id = args["id"]?.string.flatMap(UUID.init(uuidString:)), bridge.margin.note(id) != nil else { return .error("No such note.") }
            bridge.margin.resolve(id, by: .agent(caller.name), comment: args["comment"]?.string)
            return .text("Resolved.")
        })
    }

    // MARK: Helpers

    /// Only the web: no file:, data: or javascript: pages for agents.
    static func webURL(_ s: String?) -> URL? {
        guard let url = s.flatMap(URL.init(string:)), url.scheme == "https" || url.scheme == "http", url.host() != nil else { return nil }
        return url
    }

    static func openCount(_ url: URL?, _ bridge: AgentBridge) -> Int {
        guard let url else { return 0 }
        return bridge.margin.notes(on: url).filter { note in note.status == .open }.count
    }

    nonisolated static func jsString(_ s: String) -> String {
        let data = (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8)
        return String(data: data, encoding: .utf8) ?? "\"\""
    }

    /// At most `width` pixels across. A Retina picture costs an agent several times more and is scaled down
    /// before the model sees it anyway.
    static func jpeg(_ image: CGImage, width: Int) -> Data? {
        var image = image
        if image.width > width {
            let height = Int((Double(image.height) * Double(width) / Double(image.width)).rounded())
            if let context = CGContext(data: nil, width: width, height: max(height, 1), bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: max(height, 1)))
                image = context.makeImage() ?? image
            }
        }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
    }
}
