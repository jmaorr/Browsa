import Foundation
import Testing
import Extensibility
@testable import ChatKit

private func decode(_ d: ChatDialect, _ lines: [String]) -> ChatReply? {
    var x = ChatDecoder(d)
    for l in lines { _ = x.feed(l) }
    return x.finish()
}
private let spec = ChatToolSpec(name: "page_read", description: "Reads", schema: [
    "type": "object", "required": ["tab"], "properties": ["tab": ["type": "string"], "n": ["type": "integer"]]])

@Suite struct Wire {
    static let claude = [
        #"{"type":"message_start","message":{}}"#,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Looking."}}"#,
        #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"page_read","input":{}}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"tab\":"}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"A1\"}"}}"#,
    ]

    @Test func claudeKeepsItsSignedNotesAndCalls() throws {
        let r = try #require(decode(.anthropic, Self.claude + [#"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#]))
        #expect(r.text == "Looking.")
        #expect(r.calls == [ChatToolCall(id: "t1", name: "page_read", arguments: ["tab": "A1"])])
        #expect(r.raw[0] == ["type": "thinking", "thinking": "", "signature": "abc"])
        let body = ChatDialect.anthropic.body(model: "claude-opus-5-6", instructions: "i", entries: [
            .user("q"), .reply(r), .results([ChatToolResult(id: "t1", name: "page_read", text: "page")])], tools: [spec])
        let m = try #require(body["messages"]?.array)
        #expect(m.count == 3)
        #expect(m[1]["content"]?.array?.count == 3)
        #expect(m[2]["content"]?.array?[0]["tool_use_id"] == "t1")
        #expect(body["fallbacks"] == "default")
        #expect(ChatDialect.anthropic.body(model: "claude-haiku-5-5", instructions: "", entries: [], tools: [])["fallbacks"] == nil)
    }

    @Test func callsCutShortNeverRun() throws {
        for reason in ["max_tokens", "refusal", "schema_enforcement_failed"] {
            let r = try #require(decode(.anthropic, Self.claude + [#"{"type":"message_delta","delta":{"stop_reason":"\#(reason)"}}"#]))
            #expect(r.calls.isEmpty, "\(reason)")
        }
        #expect(decode(.anthropic, Self.claude) == nil)
    }

    @Test func badArgumentsAreReported() throws {
        let r = try #require(decode(.chatCompletions, [
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"page_read","arguments":"{\"tab\": \"A"}}]}}]}"#,
            #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#, "[DONE]"]))
        #expect(r.calls.first?.problem?.hasPrefix("INVALID_JSON") == true)
        #expect(spec.problem(with: [:]) == "“tab” is missing.")
        #expect(spec.problem(with: ["tab": 3]) != nil)
        #expect(spec.problem(with: ["tab": "x", "n": .number(1.5)]) != nil)
        #expect(spec.problem(with: ["tab": "x", "n": 2]) == nil)
    }

    @Test func localServersThatSayStopStillRunTools() throws {
        let r = try #require(decode(.chatCompletions, [
            #"{"choices":[{"delta":{"content":"Hi"}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"","function":{"name":"page_read","arguments":{"tab":"A"}}}]},"finish_reason":"stop"}]}"#]))
        #expect(r.stop == .tools)
        #expect(r.calls.first?.arguments == ["tab": "A"])
        #expect(r.raw[0]["tool_calls"]?.array?[0]["id"]?.string == r.calls.first?.id)
    }

    @Test func openAIAndGemini() throws {
        let o = try #require(decode(.responses, [
            #"{"type":"response.output_item.done","item":{"type":"reasoning","encrypted_content":"x"}}"#,
            #"{"type":"response.output_item.done","item":{"type":"function_call","call_id":"c1","name":"page_read","arguments":"{\"tab\":\"A\"}"}}"#,
            #"{"type":"response.completed"}"#]))
        #expect(o.calls.count == 1 && o.raw.count == 2)
        let g = try #require(decode(.gemini, [
            #"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"page_read","args":{"tab":"A"}},"thoughtSignature":"s"}]},"finishReason":"STOP"}]}"#]))
        #expect(g.stop == .tools)
        #expect(g.raw[0]["thoughtSignature"] == "s")
        let back = ChatDialect.gemini.body(model: "", instructions: "", entries: [.results([ChatToolResult(id: g.calls[0].id, name: "page_read", text: "t")])], tools: [])
        #expect(back["contents"]?.array?[0]["parts"]?.array?[0]["functionResponse"]?["id"] == nil)
    }
}

@Suite struct Local {
    @Test func addresses() {
        #expect(LocalServer.address("localhost:1234")?.absoluteString == "http://localhost:1234/v1")
        #expect(LocalServer.address("http://127.0.0.1:8000/v1/")?.absoluteString == "http://127.0.0.1:8000/v1")
        #expect(LocalServer.address("ftp://x") == nil)
        #expect(LocalServer.address("http://a:b@localhost") == nil)
    }
    @Test func onlyThisMacIsThisMac() throws {
        for s in ["http://localhost:1/", "http://127.0.0.1/", "http://127.9.0.1/", "http://[::1]:80/"] { #expect(LocalServer.isThisMac(try #require(URL(string: s))), "\(s)") }
        for s in ["http://127.0.0.1.evil.com/", "http://192.168.1.2/", "http://localhost.evil.com/"] { #expect(!LocalServer.isThisMac(try #require(URL(string: s))), "\(s)") }
    }
    @Test func models() {
        #expect(LocalServer.models(Data(#"{"data":[{"id":"qwen"},{"id":"nomic-embed"},{"id":"x","type":"embeddings"}]}"#.utf8)) == ["qwen"])
    }
}

@Suite struct Skills {
    @Test func readsAndWrites() throws {
        let s = try #require(ChatSkill(markdown: "---\nname: Weekly Report\ndescription: >\n  Writes\n  the report\n---\n\nDo it.\n"))
        #expect(s == ChatSkill(name: "weekly-report", about: "Writes the report", instructions: "Do it."))
        #expect(ChatSkill(markdown: s.markdown) == s)
        #expect(ChatSkill(markdown: "---\nname: x\n---\n") == nil)
        #expect(ChatSkill.called(in: "/weekly-report for May", from: [s])?.rest == "for May")
        #expect(ChatSkill.called(in: "/weekly", from: [s]) == nil)
    }
}

@Suite struct Schedules {
    @Test func nextAndMissed() throws {
        var c = Calendar(identifier: .gregorian); c.timeZone = try #require(TimeZone(identifier: "Europe/Amsterdam"))
        func at(_ d: Int, _ h: Int) throws -> Date { try #require(c.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h))) }
        let daily = ChatSchedule.daily(hour: 9, minute: 0)
        #expect(try daily.next(after: at(22, 10), calendar: c) == at(23, 9))
        #expect(try daily.isDue(at: at(25, 12), last: at(22, 10), calendar: c))
        #expect(try !daily.isDue(at: at(25, 12), last: at(25, 11), calendar: c))
        // 22 December 2026 is a Tuesday (3).
        #expect(try ChatSchedule.weekly(days: [2, 5], hour: 9, minute: 0).next(after: at(22, 10), calendar: c) == at(24, 9))
        #expect(try ChatSchedule.once(at(22, 9)).next(after: at(22, 10), calendar: c) == nil)
        #expect(try ChatSchedule.once(at(22, 9)).isDue(at: at(22, 10), last: at(22, 8), calendar: c))
    }
}
