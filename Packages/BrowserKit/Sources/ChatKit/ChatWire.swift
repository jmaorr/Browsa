import Foundation
import Extensibility

/// A tool the AI may call, in no company's own format.
public struct ChatToolSpec: Sendable, Equatable {
    public let name: String
    public let description: String
    public let schema: JSONValue
    public init(name: String, description: String, schema: JSONValue) {
        self.name = name; self.description = description; self.schema = schema
    }
}

/// One call the AI made. `problem` is set when its arguments can't be used: the call must not run, and the AI
/// gets `problem` back as the result.
public struct ChatToolCall: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let arguments: JSONValue
    public let problem: String?
    public init(id: String, name: String, arguments: JSONValue, problem: String? = nil) {
        self.id = id; self.name = name; self.arguments = arguments; self.problem = problem
    }
}

public struct ChatToolResult: Sendable, Equatable {
    public struct Image: Sendable, Equatable {
        public let base64: String, mimeType: String
        public init(base64: String, mimeType: String) { self.base64 = base64; self.mimeType = mimeType }
    }
    public let id: String
    public let name: String
    public let text: String
    public let images: [Image]
    public let isError: Bool
    public init(id: String, name: String, text: String, images: [Image] = [], isError: Bool = false) {
        self.id = id; self.name = name; self.text = text; self.images = images; self.isError = isError
    }
}

/// What the AI answered in one go: its words, the tools it wants, and the reply exactly as the company sent it.
/// The last part goes back unchanged on the next step: it holds signed notes the company checks.
public struct ChatReply: Sendable, Equatable {
    public enum Stop: Sendable, Equatable { case done, tools, cutOff, paused, failed(String) }
    public var text: String
    public var calls: [ChatToolCall]
    public var raw: [JSONValue]
    public var stop: Stop
}

/// One entry of the conversation. Only ever added to while an answer is being made.
public enum ChatEntry: Sendable, Equatable {
    case user(String)
    /// An earlier answer, as words.
    case assistant(String)
    /// An answer from this same turn, as the company sent it.
    case reply(ChatReply)
    case results([ChatToolResult])
}

/// The four ways AIs are talked to. Local servers (oMLX, LM Studio, llama.cpp, Ollama) use `chatCompletions`,
/// and so does Mistral.
public enum ChatDialect: Sendable, Equatable {
    case anthropic, responses, gemini, chatCompletions

    // MARK: Asking

    /// The body of a streamed request. Gemini has the model in its address instead.
    public func body(model: String, instructions: String, entries: [ChatEntry], tools: [ChatToolSpec]) -> JSONValue {
        var o: [String: JSONValue] = [:]
        switch self {
        case .anthropic:
            o = ["model": .string(model), "max_tokens": 32_000, "stream": true, "system": .string(instructions),
                 "messages": .array(entries.flatMap(anthropic)),
                 // Steps of one answer repeat everything before them: this makes the repeats cheap.
                 "cache_control": ["type": "ephemeral"]]
            if Self.hasFallback(model) { o["fallbacks"] = "default" }
            if !tools.isEmpty {
                o["tools"] = .array(tools.map { ["name": .string($0.name), "description": .string($0.description),
                                                 "input_schema": $0.schema, "eager_input_streaming": true] })
            }
        case .responses:
            // store: false asks OpenAI not to keep the conversation; its own notes then have to travel along.
            o = ["model": .string(model), "stream": true, "store": false, "instructions": .string(instructions),
                 "input": .array(entries.flatMap(responses))]
            if !tools.isEmpty {
                o["include"] = ["reasoning.encrypted_content"]
                o["tools"] = .array(tools.map { ["type": "function", "name": .string($0.name), "description": .string($0.description),
                                                 "parameters": $0.schema, "strict": false] })
            }
        case .gemini:
            o = ["systemInstruction": ["parts": [["text": .string(instructions)]]], "contents": .array(entries.map(gemini))]
            if !tools.isEmpty {
                o["tools"] = [["functionDeclarations": .array(tools.map {
                    ["name": .string($0.name), "description": .string($0.description), "parametersJsonSchema": $0.schema]
                })]]
            }
        case .chatCompletions:
            o = ["model": .string(model), "stream": true,
                 "messages": .array([["role": "system", "content": .string(instructions)]] + entries.flatMap(completions))]
            if !tools.isEmpty {
                o["tools"] = .array(tools.map { ["type": "function", "function": [
                    "name": .string($0.name), "description": .string($0.description), "parameters": $0.schema]] })
            }
        }
        return .object(o)
    }

    /// Models whose safety checks can turn down an ordinary question. Anthropic then answers with another of
    /// its models, inside the same request.
    public static func hasFallback(_ model: String) -> Bool {
        ["claude-fable-5-1", "claude-fable-5-2", "claude-opus-5", "claude-opus-5-5", "claude-opus-5-6",
         "claude-sonnet-5-5", "claude-sonnet-5-6"].contains(model)
    }
    public static let fallbackHeader = "server-side-fallback-2026-07-01"

    private func anthropic(_ e: ChatEntry) -> [JSONValue] {
        switch e {
        case .user(let s): [["role": "user", "content": .string(s)]]
        case .assistant(let s): [["role": "assistant", "content": .string(s)]]
        case .reply(let r): [["role": "assistant", "content": .array(r.raw)]]
        case .results(let list):
            [["role": "user", "content": .array(list.map { r in
                var content: [JSONValue] = [["type": "text", "text": .string(r.text.isEmpty ? "(empty)" : r.text)]]
                content += r.images.map { ["type": "image", "source": [
                    "type": "base64", "media_type": .string($0.mimeType), "data": .string($0.base64)]] }
                return ["type": "tool_result", "tool_use_id": .string(r.id), "content": .array(content), "is_error": .bool(r.isError)]
            })]]
        }
    }

    private func responses(_ e: ChatEntry) -> [JSONValue] {
        switch e {
        case .user(let s): [["role": "user", "content": .string(s)]]
        case .assistant(let s): [["role": "assistant", "content": .string(s)]]
        case .reply(let r): r.raw
        case .results(let list): list.map { ["type": "function_call_output", "call_id": .string($0.id), "output": .string(Self.words($0))] }
        }
    }

    private func gemini(_ e: ChatEntry) -> JSONValue {
        switch e {
        case .user(let s): ["role": "user", "parts": [["text": .string(s)]]]
        case .assistant(let s): ["role": "model", "parts": [["text": .string(s)]]]
        case .reply(let r): ["role": "model", "parts": .array(r.raw)]
        case .results(let list):
            ["role": "user", "parts": .array(list.map { r in
                var f: [String: JSONValue] = ["name": .string(r.name), "response": [r.isError ? "error" : "result": .string(r.text)]]
                // Ids Browsa made up itself (older models send none) mean nothing to Google.
                if !r.id.hasPrefix(Self.ownID) { f["id"] = .string(r.id) }
                return ["functionResponse": .object(f)]
            })]
        }
    }

    private func completions(_ e: ChatEntry) -> [JSONValue] {
        switch e {
        case .user(let s): [["role": "user", "content": .string(s)]]
        case .assistant(let s): [["role": "assistant", "content": .string(s)]]
        case .reply(let r): r.raw
        case .results(let list):
            list.map { ["role": "tool", "tool_call_id": .string($0.id), "name": .string($0.name), "content": .string(Self.words($0))] }
        }
    }

    private static func words(_ r: ChatToolResult) -> String { r.isError ? "Error: " + r.text : r.text }
    static let ownID = "browsa_"
}

// MARK: - Reading a streamed answer

/// Puts a streamed answer together, one "data:" line at a time.
public struct ChatDecoder: Sendable {
    public let dialect: ChatDialect
    public private(set) var text = ""
    private var stop: ChatReply.Stop?
    /// Anthropic: content blocks by index. OpenAI: finished items. Gemini: parts.
    private var blocks: [Int: [String: JSONValue]] = [:]
    private var partial: [Int: String] = [:]
    private var items: [JSONValue] = []
    /// Chat completions: calls being written, by index.
    private var pending: [Int: (id: String, name: String, arguments: String)] = [:]

    public init(_ dialect: ChatDialect) { self.dialect = dialect }

    /// True when the words changed. Anything unknown is skipped: companies add kinds of events.
    public mutating func feed(_ payload: String) -> Bool {
        if payload == "[DONE]" { if stop == nil { stop = pending.isEmpty ? .done : .tools }; return false }
        guard let o = try? JSONValue(data: Data(payload.utf8)) else { return false }
        let before = text.count
        switch dialect {
        case .anthropic: anthropic(o)
        case .responses: responses(o)
        case .gemini: gemini(o)
        case .chatCompletions: completions(o)
        }
        return text.count != before
    }

    private static func said(_ o: JSONValue) -> String? { o["error"]?["message"]?.string ?? o["error"]?.string }

    private mutating func anthropic(_ o: JSONValue) {
        let i = o["index"]?.int ?? 0
        switch o["type"]?.string {
        case "content_block_start":
            blocks[i] = o["content_block"]?.object ?? [:]
            if let t = blocks[i]?["text"]?.string { text += t }
        case "content_block_delta":
            guard let d = o["delta"] else { return }
            func add(_ key: String, _ s: String?) {
                guard let s else { return }
                blocks[i, default: [:]][key] = .string((blocks[i]?[key]?.string ?? "") + s)
            }
            switch d["type"]?.string {
            case "text_delta": add("text", d["text"]?.string); text += d["text"]?.string ?? ""
            case "thinking_delta": add("thinking", d["thinking"]?.string)
            case "signature_delta": add("signature", d["signature"]?.string)
            case "input_json_delta": partial[i, default: ""] += d["partial_json"]?.string ?? ""
            default: break
            }
        case "message_delta":
            switch o["delta"]?["stop_reason"]?.string {
            case nil: break
            case "tool_use": stop = .tools
            case "pause_turn": stop = .paused
            case "refusal": stop = .failed("Claude won’t answer this one.")
            case "schema_enforcement_failed": stop = .failed("Claude’s answer came out wrong. Try again.")
            case "max_tokens", "model_context_window_exceeded": stop = .cutOff
            default: stop = .done
            }
        case "error": stop = .failed(Self.said(o) ?? "Claude had a problem.")
        default: break
        }
    }

    private mutating func responses(_ o: JSONValue) {
        switch o["type"]?.string {
        case "response.output_text.delta", "response.refusal.delta": text += o["delta"]?.string ?? ""
        case "response.output_item.done": if let item = o["item"] { items.append(item) }
        case "response.completed": stop = items.contains { $0["type"]?.string == "function_call" } ? .tools : .done
        case "response.incomplete": stop = .cutOff
        case "response.failed": stop = .failed(o["response"].flatMap(Self.said) ?? "ChatGPT had a problem.")
        case "error": stop = .failed(o["message"]?.string ?? Self.said(o) ?? "ChatGPT had a problem.")
        default: break
        }
    }

    private mutating func gemini(_ o: JSONValue) {
        if let e = Self.said(o) { stop = .failed(e); return }
        guard let candidate = o["candidates"]?.array?.first else {
            if o["promptFeedback"]?["blockReason"] != nil { stop = .failed("Gemini won’t answer this one.") }
            return
        }
        for part in candidate["content"]?["parts"]?.array ?? [] {
            items.append(part)
            // "thought" parts are the model's own notes.
            if part["thought"]?.bool != true, let t = part["text"]?.string { text += t }
        }
        switch candidate["finishReason"]?.string {
        case nil: break
        case "STOP": stop = items.contains { $0["functionCall"] != nil } ? .tools : .done
        case "MAX_TOKENS": stop = .cutOff
        default: stop = .failed("Gemini won’t answer this one.")
        }
    }

    private mutating func completions(_ o: JSONValue) {
        if let e = Self.said(o) { stop = .failed(e); return }
        guard let choice = o["choices"]?.array?.first else { return }
        let delta = choice["delta"]
        // Text, or a list of pieces where the reasoning ones aren't for the reader.
        if let t = delta?["content"]?.string { text += t }
        for piece in delta?["content"]?.array ?? [] where piece["type"]?.string == "text" { text += piece["text"]?.string ?? "" }
        for (n, call) in (delta?["tool_calls"]?.array ?? []).enumerated() {
            let i = call["index"]?.int ?? n
            var p = pending[i] ?? ("", "", "")
            if let id = call["id"]?.string, !id.isEmpty { p.id = id }
            if let name = call["function"]?["name"]?.string, !name.isEmpty { p.name = name }
            if let a = call["function"]?["arguments"] {
                // Some local servers send the arguments as an object, all at once.
                p.arguments += a.string ?? (try? a.data()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            }
            pending[i] = p
        }
        switch choice["finish_reason"]?.string {
        case nil: break
        case "length": stop = .cutOff
        // Some servers say "stop" with calls in hand.
        default: stop = pending.isEmpty ? .done : .tools
        }
    }

    /// The whole answer, or nil when it broke off before its end.
    public func finish() -> ChatReply? {
        guard let stop else { return nil }
        var calls: [ChatToolCall] = []
        var raw: [JSONValue] = []
        switch dialect {
        case .anthropic:
            for i in blocks.keys.sorted() {
                guard var b = blocks[i] else { continue }
                if b["type"]?.string == "tool_use", let id = b["id"]?.string, let name = b["name"]?.string {
                    let call = Self.call(id: id, name: name, json: partial[i] ?? "")
                    calls.append(call)
                    b["input"] = call.arguments
                } else if let json = partial[i], let v = try? JSONValue(data: Data(json.utf8)) { b["input"] = v }
                // Empty text can't be sent back.
                if b["type"]?.string == "text", b["text"]?.string?.isEmpty != false { continue }
                raw.append(.object(b))
            }
        case .responses:
            raw = items
            for item in items where item["type"]?.string == "function_call" {
                if let id = item["call_id"]?.string, let name = item["name"]?.string {
                    calls.append(Self.call(id: id, name: name, json: item["arguments"]?.string ?? ""))
                }
            }
        case .gemini:
            raw = items
            for (n, item) in items.enumerated() {
                guard let f = item["functionCall"], let name = f["name"]?.string else { continue }
                calls.append(ChatToolCall(id: f["id"]?.string ?? "\(ChatDialect.ownID)\(n)", name: name, arguments: f["args"] ?? [:]))
            }
        case .chatCompletions:
            var message: [String: JSONValue] = ["role": "assistant", "content": .string(text)]
            for i in pending.keys.sorted() {
                guard let p = pending[i], !p.name.isEmpty else { continue }
                calls.append(Self.call(id: p.id.isEmpty ? "\(ChatDialect.ownID)\(i)" : p.id, name: p.name, json: p.arguments))
            }
            if !calls.isEmpty {
                message["tool_calls"] = .array(calls.map { c in
                    ["id": .string(c.id), "type": "function", "function": ["name": .string(c.name),
                        "arguments": .string((try? c.arguments.data()).flatMap { String(data: $0, encoding: .utf8) } ?? "{}")]]
                })
            }
            raw = [.object(message)]
        }
        // A call cut off halfway can look whole. Only a stop that says "run these" counts.
        return ChatReply(text: text, calls: stop == .tools ? calls : [], raw: raw, stop: stop == .tools && calls.isEmpty ? .done : stop)
    }

    private static func call(id: String, name: String, json: String) -> ChatToolCall {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return ChatToolCall(id: id, name: name, arguments: [:]) }
        guard let v = try? JSONValue(data: Data(trimmed.utf8)), v.object != nil else {
            return ChatToolCall(id: id, name: name, arguments: [:], problem: "INVALID_JSON: " + String(trimmed.prefix(2_000)))
        }
        return ChatToolCall(id: id, name: name, arguments: v)
    }
}

// MARK: - Checking arguments

extension ChatToolSpec {
    /// What's wrong with a call's arguments, or nil. Checks what's required and the plain types: enough to
    /// catch an answer that was cut short or mixed up before it does anything.
    public func problem(with arguments: JSONValue) -> String? { Self.check(arguments, schema, at: "") }

    private static func check(_ v: JSONValue, _ schema: JSONValue, at path: String) -> String? {
        let name = path.isEmpty ? "The arguments" : "“\(path)”"
        if let type = schema["type"]?.string {
            let fits = switch type {
            case "object": v.object != nil
            case "array": v.array != nil
            case "string": v.string != nil
            case "number": v.double != nil
            case "integer": v.double.map { $0.rounded() == $0 } ?? false
            case "boolean": v.bool != nil
            default: true
            }
            if !fits { return "\(name) should be of type \(type)." }
        }
        if let options = schema["enum"]?.array, !options.contains(v) { return "\(name) isn’t one of the allowed values." }
        if let o = v.object {
            for key in schema["required"]?.array ?? [] { if let k = key.string, o[k] == nil { return "“\(k)” is missing." } }
            for (k, value) in o {
                if let s = schema["properties"]?[k], let p = check(value, s, at: path.isEmpty ? k : path + "." + k) { return p }
            }
        }
        if let a = v.array, let s = schema["items"] {
            for (i, value) in a.enumerated() { if let p = check(value, s, at: "\(path)[\(i)]") { return p } }
        }
        return nil
    }
}
