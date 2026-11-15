import XCTest
@testable import TSPCore

/// The assistant's requests to Claude (build step 4): what is sent, and how the streamed answer becomes whole blocks.
/// Made-up events only; nothing is sent anywhere.
final class ClaudeAssistantClientTests: XCTestCase {
    func collect(_ lines: [String]) throws -> (BlockCollector, [String]) {
        var c = BlockCollector()
        var words: [String] = []
        for line in lines { if let w = try c.take(line) { words.append(w) } }
        return (c, words)
    }

    /// Reasoning with its signature, words, and a tool request in pieces come back as whole blocks; the words are passed
    /// on as they arrive; usage and the answering model are counted as for statement reading.
    func testTheStreamBecomesWholeBlocks() throws {
        let (c, words) = try collect([
            #"data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":900,"output_tokens":1,"cache_read_input_tokens":4000,"cache_creation_input_tokens":200}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Look up "}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"deposits."}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"made-up-sig"}}"#,
            #"data: {"type":"content_block_stop","index":0}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Let me "}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"check."}}"#,
            #"data: {"type":"content_block_stop","index":1}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_a","name":"find_records","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"kind\": \"dep"}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"osits\", \"person\": \"Me\"}"}}"#,
            #"data: {"type":"content_block_stop","index":2}"#,
            #"data: {"type":"content_block_start","index":3,"content_block":{"type":"tool_use","id":"toolu_b","name":"calculator","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":3,"delta":{"type":"input_json_delta","partial_json":"{\"expression\": \"1 +"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":321}}"#,
        ])
        XCTAssertEqual(words, ["Let me ", "check."])
        let reply = c.reply(chosen: "claude-opus-5-5")
        XCTAssertEqual(reply.content, [
            ["type": "thinking", "thinking": "Look up deposits.", "signature": "made-up-sig"],
            ["type": "text", "text": "Let me check."],
            ["type": "tool_use", "id": "toolu_a", "name": "find_records", "input": ["kind": "deposits", "person": "Me"]],
            ["type": "tool_use", "id": "toolu_b", "name": "calculator", "input": [:]],
        ])
        XCTAssertEqual(reply.brokenInputs, ["toolu_b"], "an input cut off part way is never run")
        XCTAssertEqual(reply.stopReason, "max_tokens")
        XCTAssertEqual(reply.model, "claude-opus-5-5")
        XCTAssertEqual(reply.attempts.first?.usage, TokenUsage(input: 900, output: 321, cacheRead: 4000, cacheWrite: 200))
    }

    /// After a fallback model takes over part way, the reasoning and tool requests from before the switch are left out
    /// and the marker stays where it appeared, as Anthropic asks; the cost is split by model.
    func testAFallbackPartWayIsSavedInTheFormItIsSentBack() throws {
        let (c, _) = try collect([
            #"data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":900,"output_tokens":1}}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-1"}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Partly "}}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_x","name":"overview","input":{}}}"#,
            #"data: {"type":"content_block_start","index":3,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_start","index":4,"content_block":{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-5"}}}"#,
            #"data: {"type":"content_block_start","index":5,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":5,"delta":{"type":"text_delta","text":"done."}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":50,"iterations":[{"model":"claude-opus-5-5","input_tokens":900,"output_tokens":20},{"model":"claude-opus-5","input_tokens":950,"output_tokens":30}]}}"#,
        ])
        let reply = c.reply(chosen: "claude-opus-5-5")
        XCTAssertEqual(reply.content, [
            ["type": "text", "text": "Partly "],
            ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-5"]],
            ["type": "text", "text": "done."],
        ], "no reasoning or tool request from before the switch, no empty text block")
        XCTAssertEqual(reply.model, "claude-opus-5")
        XCTAssertEqual(reply.attempts.map(\.model), ["claude-opus-5-5", "claude-opus-5"])
        XCTAssertTrue(ChatMessage(role: "assistant", content: reply.content).toolUses.isEmpty, "the stopped model's tool request is not run")
    }

    func testAStreamErrorIsReported() {
        var c = BlockCollector()
        XCTAssertThrowsError(try c.take(#"data: {"type":"error","error":{"type":"overloaded_error","message":"made up"}}"#)) { error in
            guard case ClaudeError.busy(529, _, _) = error else { return XCTFail("\(error)") }
        }
    }

    // MARK: - What is sent

    /// The request Claude gets: the fixed start cached, the notes left out while there are none, the tools streaming their
    /// input, adaptive thinking that drops reasoning it can't check, the fallback, and the chat cached up to its last
    /// question. Notes go as plain system text, and the cache markers are added to the request only, never to the chat.
    func testTheRequestBody() {
        let history: [ChatMessage] = [
            .user("Made up question"), .system("Today's date: 2026-11-15 (Sunday 15 November 2026)."),
            ChatMessage(role: "assistant", content: [["type": "tool_use", "id": "toolu_1", "name": "overview", "input": [:]]]),
            ChatMessage(role: "user", content: [["type": "tool_result", "tool_use_id": "toolu_1", "content": "{}"]]),
        ]
        let tools: [JSONValue] = [["name": "overview", "description": "Made up", "input_schema": ["type": "object", "properties": [:]]],
                                  ["name": "calculator", "description": "Made up", "input_schema": ["type": "object", "properties": [:]], "strict": true]]
        let request = AssistantRequest(model: ModelMix.assistant, system: ["Made up instructions", ""], tools: tools, messages: history,
                                       maxTokens: 16_000)
        let body = ClaudeAssistantClient.body(request)
        XCTAssertEqual(body["model"], "claude-opus-5-5")
        XCTAssertEqual(body["stream"], true)
        XCTAssertEqual(body["max_tokens"], 16_000)
        XCTAssertEqual(body["system"]?.array?.count, 1, "an empty notes slot isn't sent")
        XCTAssertEqual(body["system"]?.array?.last?["cache_control"], ["type": "ephemeral"])
        XCTAssertEqual(body["thinking"], ["type": "adaptive", "block_binding": ["prefix_mismatch_behavior": "drop_block"]])
        XCTAssertEqual(body["output_config"], ["effort": "medium"])
        XCTAssertEqual(body["fallbacks"], "default")
        XCTAssertNil(body["tool_choice"])
        XCTAssertNil(body["temperature"])
        XCTAssertEqual(body["tools"]?.array?.count, 2)
        XCTAssertEqual(body["tools"]?.array?.last?["strict"], true)
        XCTAssertTrue(body["tools"]?.array?.allSatisfy { $0["eager_input_streaming"] == true } == true)
        let messages = body["messages"]?.array ?? []
        XCTAssertEqual(messages[1], ["role": "system", "content": "Today's date: 2026-11-15 (Sunday 15 November 2026)."])
        XCTAssertNil(messages[0]["content"]?.array?.last?["cache_control"], "only the last question or results are marked")
        XCTAssertEqual(messages[3]["content"]?.array?.last?["cache_control"], ["type": "ephemeral"])
        XCTAssertNil(history[3].content.last?["cache_control"], "the saved chat is untouched")

        let withNotes = AssistantRequest(model: ModelMix.thinkHarder, system: ["Instructions", "Made up note"], tools: [], messages: [.user("Hi")],
                                         maxTokens: 32_000)
        let b = ClaudeAssistantClient.body(withNotes)
        XCTAssertEqual(b["system"]?.array?.map { $0["cache_control"] != nil }, [false, true], "the breakpoint goes after the notes")
        XCTAssertNil(b["tools"])
        XCTAssertEqual(b["output_config"], ["effort": "high"])
    }
}
