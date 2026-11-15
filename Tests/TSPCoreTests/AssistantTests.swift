import XCTest
@testable import TSPCore

/// A stand-in for Claude in the assistant's conversations: it answers from a script, records every request, and never
/// leaves the Mac.
final class StandInAssistant: AssistantModel, @unchecked Sendable {
    typealias Step = @Sendable (AssistantRequest) throws -> AssistantReply
    private let lock = NSLock()
    private var steps: [Step]
    private var _requests: [AssistantRequest] = []
    /// Used once the script runs out.
    let repeating: Step?

    init(_ steps: [Step], repeating: Step? = nil) {
        self.steps = steps
        self.repeating = repeating
    }

    var requests: [AssistantRequest] { lock.withLock { _requests } }

    func reply(_ request: AssistantRequest, onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply {
        let step: Step? = lock.withLock {
            _requests.append(request)
            return steps.isEmpty ? repeating : steps.removeFirst()
        }
        guard let step else { throw ClaudeError.http(500, "the stand-in's script ran out") }
        let reply = try step(request)
        let words = ChatMessage(role: "assistant", content: reply.content).text
        if !words.isEmpty { onText(words) }
        return reply
    }

    static let usage = TokenUsage(input: 1000, output: 200, cacheRead: 5000, cacheWrite: 300)

    static func reply(_ blocks: [JSONValue], stop: String, broken: Set<String> = [], model: String = "claude-opus-5-5") -> AssistantReply {
        AssistantReply(content: blocks, stopReason: stop, model: model, attempts: [.init(model: model, usage: usage)], brokenInputs: broken)
    }

    /// Answers in words, as the model the request was for.
    static func say(_ text: String) -> Step { { r in reply([["type": "text", "text": .string(text)]], stop: "end_turn", model: r.model.id) } }

    /// Some reasoning, then tool requests with ids toolu_<n>_<i>.
    static func use(_ calls: [(String, JSONValue)], round: Int = 1, broken: Set<String> = []) -> Step {
        { _ in
            var blocks: [JSONValue] = [["type": "thinking", "thinking": "", "signature": .string("made-up-signature-\(round)")]]
            for (i, call) in calls.enumerated() {
                blocks.append(["type": "tool_use", "id": .string("toolu_\(round)_\(i)"), "name": .string(call.0), "input": call.1])
            }
            return reply(blocks, stop: "tool_use", broken: broken)
        }
    }
}

/// The assistant's conversation engine (build step 4), on a stand-in Claude and made-up records only.
final class AssistantTests: XCTestCase {
    final class Day: @unchecked Sendable { var value = "2026-11-15" }

    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspa-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    /// The order Claude accepts: a chat starts with a question; a note follows a question and comes before an answer;
    /// every tool request is followed at once by its results.
    func checkValid(_ messages: [ChatMessage], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(messages.first?.role, "user", file: file, line: line)
        for (i, m) in messages.enumerated() {
            if m.role == "system" {
                XCTAssertTrue(i > 0 && messages[i - 1].role == "user", "a note follows a question or results (\(i))", file: file, line: line)
                if i + 1 < messages.count { XCTAssertEqual(messages[i + 1].role, "assistant", "a note comes before an answer (\(i))", file: file, line: line) }
            }
            let ids = m.toolUses.compactMap { $0["id"]?.string }
            if m.role == "assistant", !ids.isEmpty {
                guard i + 1 < messages.count else { return XCTFail("a tool request with no results", file: file, line: line) }
                let next = messages[i + 1]
                XCTAssertEqual(next.role, "user", file: file, line: line)
                XCTAssertEqual(next.content.filter { $0["type"]?.string == "tool_result" }.compactMap { $0["tool_use_id"]?.string }, ids,
                               "every request answered, in order", file: file, line: line)
            }
        }
    }

    struct CostRow: Decodable { let purpose: String; let model: String; let dollars: Double; let chatId: Int?; let inputTokens: Int; let cacheReadTokens: Int }

    func costs(_ db: DB) async throws -> [CostRow] {
        try await db.rows(CostRow.self, "select purpose, model, dollars::float8 as dollars, chat_id, input_tokens, cache_read_tokens from ai_costs order by id")
    }

    /// A question that needs two tools at once: both run, their results go back together in the order asked, and every
    /// message is saved exactly as sent or received, the reasoning's signature included.
    func testAQuestionWithToolsIsAnsweredAndSavedAsSent() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "principal": 100000, "maturity_date": "2026-12-01"], label: "made up")
        let model = StandInAssistant([
            StandInAssistant.use([("find_records", ["kind": "deposits"]), ("calculator", ["expression": "100000 * 7 / 100"])]),
            StandInAssistant.say("One deposit matures soon: Test Bank, on 1 December."),
        ])
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        let shown = Words()
        let outcome = try await assistant.ask(.init("Which deposits mature soon?", pageNote: "Asked on the Deposits page, showing everyone's figures.",
                                                    page: "deposits"), onText: { shown.add($0) })
        XCTAssertEqual(outcome.ending, .answered)
        XCTAssertEqual(outcome.rounds, 1)
        XCTAssertEqual(outcome.answer, "One deposit matures soon: Test Bank, on 1 December.")
        XCTAssertEqual(shown.text, outcome.answer, "the words are shown as they arrive")
        let chat = try XCTUnwrap(outcome.chat)

        let saved = try await assistant.messages(in: chat)
        XCTAssertEqual(saved.map(\.role), ["user", "system", "assistant", "user", "assistant"])
        checkValid(saved)
        XCTAssertEqual(saved[0].text, "Which deposits mature soon?")
        XCTAssertTrue(saved[1].text.contains("Today's date: 2026-11-15 (Sunday 15 November 2026)."))
        XCTAssertTrue(saved[1].text.contains("Asked on the Deposits page"))
        XCTAssertEqual(saved[2].content, try StandInAssistant.use([("find_records", ["kind": "deposits"]),
                                                                    ("calculator", ["expression": "100000 * 7 / 100"])])(model.requests[0]).content,
                       "the answer is saved exactly as received")
        XCTAssertEqual(saved[2].model, "claude-opus-5-5")
        let results = saved[3].content
        XCTAssertEqual(results.compactMap { $0["tool_use_id"]?.string }, ["toolu_1_0", "toolu_1_1"])
        XCTAssertTrue(results[0]["content"]?.string?.contains("Test Bank") == true)
        XCTAssertEqual(results[1]["content"]?.string, "{\"expression\":\"100000 * 7 / 100\",\"result\":7000}")
        XCTAssertNil(results[0]["is_error"])

        // The second request carried the chat exactly as it was saved, and both used the fixed start and the tool list.
        let requests = model.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].messages, Array(saved.prefix(4)))
        XCTAssertEqual(requests[0].system, requests[1].system)
        XCTAssertEqual(requests[0].system.first, AssistantInstructions.text)
        XCTAssertEqual(requests[0].tools.count, ReadTools.all.count)
        XCTAssertEqual(requests[0].model.id, "claude-opus-5-5")
        XCTAssertEqual(requests[0].model.effort, "medium")

        // Each request's cost is kept, at Opus 5.5's prices, linked to the chat.
        let rows = try await costs(engine.db)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.purpose == "question" && $0.model == "claude-opus-5-5" && $0.chatId == chat && $0.cacheReadTokens == 5000 })
        XCTAssertEqual(rows[0].dollars, ModelMix.opus.cost(StandInAssistant.usage), accuracy: 0.000001)
        XCTAssertEqual(outcome.dollars, 2 * ModelMix.opus.cost(StandInAssistant.usage), accuracy: 0.000001)

        struct Chat: Decodable { let startedOnPage: String?; let dataVersion: Int? }
        let row = try await engine.db.row(Chat.self, "select started_on_page, data_version from chats where id = $1", [.int(chat)])
        XCTAssertEqual(row?.startedOnPage, "deposits")
        let version = try await engine.db.scalarInt("select max(id)::int from change_log")
        XCTAssertEqual(row?.dataVersion, version)
        await engine.stop()
    }

    final class Words: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [String] = []
        func add(_ s: String) { lock.withLock { parts.append(s) } }
        var text: String { lock.withLock { parts.joined() } }
    }

    /// Later questions add to the chat without touching what is there, and the app's notes say only what is new: the
    /// date when it changes, and that figures changed when records did.
    func testLaterQuestionsAddNotesOnlyWhenSomethingChanged() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let day = Day()
        let model = StandInAssistant([], repeating: StandInAssistant.say("Made up answer."))
        let assistant = Assistant(engine: engine, model: model, today: { day.value })
        let first = try await assistant.ask(.init("First question"))
        let chat = try XCTUnwrap(first.chat)
        let before = try await assistant.messages(in: chat)
        XCTAssertEqual(before.map(\.role), ["user", "system", "assistant"])

        // Same day, a record changed: one note, about the figures only.
        _ = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        _ = try await assistant.ask(.init("Second question"), in: chat)
        var all = try await assistant.messages(in: chat)
        XCTAssertEqual(Array(all.prefix(before.count)), before, "what was saved is never changed")
        XCTAssertEqual(all.suffix(3).map(\.role), ["user", "system", "assistant"])
        XCTAssertEqual(all[all.count - 2].text, AssistantInstructions.figuresChanged)

        // Same day, nothing changed: no note at all.
        _ = try await assistant.ask(.init("Third question"), in: chat)
        all = try await assistant.messages(in: chat)
        XCTAssertEqual(all.suffix(2).map(\.role), ["user", "assistant"])

        // The next day, nothing changed: the new date only. "Think harder" goes to Fable 5.2 at high effort.
        day.value = "2026-11-16"
        _ = try await assistant.ask(.init("Fourth question", thinkHarder: true), in: chat)
        all = try await assistant.messages(in: chat)
        XCTAssertEqual(all[all.count - 2].text, "Today's date: 2026-11-16 (Monday 16 November 2026).")
        checkValid(all)
        let last = try XCTUnwrap(model.requests.last)
        XCTAssertEqual(last.model.id, "claude-fable-5-2")
        XCTAssertEqual(last.model.effort, "high")
        XCTAssertEqual(last.maxTokens, 32_000)
        let rows = try await costs(engine.db)
        XCTAssertEqual(rows.last?.purpose, "think_harder")
        XCTAssertEqual(rows.last?.dollars ?? 0, ModelMix.fable.cost(StandInAssistant.usage), accuracy: 0.000001)

        do {
            _ = try await assistant.ask(.init("   "), in: chat)
            XCTFail("an empty question isn't sent")
        } catch { XCTAssertEqual(error as? AssistantError, .emptyQuestion) }
        try await engine.db.execute("delete from chats where id = $1", [.int(chat)])
        do {
            _ = try await assistant.ask(.init("Hello"), in: chat)
            XCTFail("a deleted chat can't be continued")
        } catch { XCTAssertEqual(error as? AssistantError, .chatGone) }
        await engine.stop()
    }

    /// A failure or a refusal part way never leaves a chat Claude would refuse: nothing of the failed step is saved, what
    /// was spent is still counted, and the chat carries on.
    func testFailuresNeverLeaveAChatThatCantContinue() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let db = engine.db!

        // The first request of a new chat fails: no chat, no messages, nothing spent.
        let failing = StandInAssistant([{ _ in throw URLError(.notConnectedToInternet) }])
        do {
            _ = try await Assistant(engine: engine, model: failing, today: { "2026-11-15" }).ask(.init("Made up question"))
            XCTFail("the failure is reported")
        } catch {}
        let none = try await db.scalarInt("select count(*)::int from chats")
        XCTAssertEqual(none, 0)

        // A tool round is saved with its results; then the next request fails.
        let model = StandInAssistant([
            StandInAssistant.use([("find_records", ["kind": "deposits"])]),
            { _ in throw ClaudeError.busy(529, "made up", nil) },
        ])
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        do {
            _ = try await assistant.ask(.init("Made up question"))
            XCTFail("the failure is reported")
        } catch {}
        let lastChat = try await db.scalarInt("select max(id)::int from chats")
        let chat = try XCTUnwrap(lastChat)
        var saved = try await assistant.messages(in: chat)
        XCTAssertEqual(saved.map(\.role), ["user", "system", "assistant", "user"], "the request and its results, nothing half done")
        checkValid(saved)
        var rows = try await costs(db)
        XCTAssertEqual(rows.count, 1, "the round that ran is counted")
        XCTAssertEqual(rows.first?.chatId, chat)

        // Claude declines the next question: nothing of it is saved, its cost is, and the chat still carries on.
        let declining = StandInAssistant([
            { _ in StandInAssistant.reply([["type": "text", "text": "Partial words"]], stop: "refusal") },
            StandInAssistant.say("Made up answer."),
        ])
        let again = Assistant(engine: engine, model: declining, today: { "2026-11-15" })
        let declined = try await again.ask(.init("Another made up question", pageNote: "Asked on the Home page."), in: chat)
        XCTAssertEqual(declined.ending, .declined)
        let afterDecline = try await assistant.messages(in: chat)
        XCTAssertEqual(afterDecline, saved, "nothing of a declined step is saved")
        rows = try await costs(db)
        XCTAssertEqual(rows.count, 2)
        let answered = try await again.ask(.init("Another made up question"), in: chat)
        XCTAssertEqual(answered.ending, .answered)
        saved = try await assistant.messages(in: chat)
        XCTAssertEqual(saved.map(\.role), ["user", "system", "assistant", "user", "user", "assistant"],
                       "a question after the results joins them as the next user turn")
        checkValid(saved)
        checkValid(declining.requests[0].messages)

        // An answer with nothing in it is not saved either: an empty message would be refused.
        let silent = StandInAssistant([{ _ in StandInAssistant.reply([], stop: "end_turn") }])
        let quiet = try await Assistant(engine: engine, model: silent, today: { "2026-11-15" }).ask(.init("Made up question"), in: chat)
        XCTAssertEqual(quiet.ending, .noAnswer)
        let afterSilence = try await assistant.messages(in: chat)
        XCTAssertEqual(afterSilence, saved)
        rows = try await costs(db)
        XCTAssertEqual(rows.count, 4)

        // A cost from a chat deleted meanwhile still counts, with no chat link.
        try await db.execute("delete from chats where id = $1", [.int(chat)])
        try await again.record([.init(purpose: "question", model: "claude-opus-5-5", usage: StandInAssistant.usage, dollars: 0.01)], chat: chat)
        rows = try await costs(db)
        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(rows.allSatisfy { $0.chatId == nil })
        await engine.stop()
    }

    /// One question may use at most its rounds of tools. After the last one Claude is told to answer; if it still asks,
    /// the requests are answered with an error and the question ends, with the chat left as Claude accepts it.
    func testTheRoundLimit() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        var limits = Assistant.Limits()
        limits.rounds = 3
        let calls = Counter()
        let model = StandInAssistant([], repeating: { _ in
            let n = calls.next()
            return StandInAssistant.reply([["type": "tool_use", "id": .string("toolu_\(n)"), "name": "calculator", "input": ["expression": "1 + 1"]]],
                                          stop: "tool_use")
        })
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" }, limits: limits)
        let outcome = try await assistant.ask(.init("Keep adding"))
        XCTAssertEqual(outcome.ending, .roundLimit)
        XCTAssertEqual(model.requests.count, 4, "three rounds, then one last request")
        let saved = try await assistant.messages(in: try XCTUnwrap(outcome.chat))
        checkValid(saved)
        let results = saved.filter { $0.role == "user" && $0.content.first?["type"]?.string == "tool_result" }
        XCTAssertEqual(results.count, 4)
        XCTAssertEqual(results.prefix(3).map { $0.content[0]["is_error"] }, [nil, nil, nil], "three rounds ran")
        XCTAssertEqual(results[3].content[0]["is_error"], .bool(true), "the fourth did not")
        let note = try XCTUnwrap(saved.last { $0.role == "system" })
        XCTAssertEqual(note.text, AssistantInstructions.lastRound(3))
        XCTAssertEqual(model.requests[3].messages.last?.text, AssistantInstructions.lastRound(3), "the last request carried the note")
        await engine.stop()
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func next() -> Int { lock.withLock { n += 1; return n } }
    }

    /// A tool request whose input didn't arrive whole is answered with an error and never run.
    func testABrokenToolRequestIsNotRun() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let model = StandInAssistant([
            StandInAssistant.use([("find_records", [:])], broken: ["toolu_1_0"]),
            StandInAssistant.say("Made up answer."),
        ])
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        let outcome = try await assistant.ask(.init("Made up question"))
        let saved = try await assistant.messages(in: try XCTUnwrap(outcome.chat))
        XCTAssertEqual(saved[3].content[0]["is_error"], .bool(true))
        XCTAssertEqual(saved[3].content[0]["content"]?.string, "The request's input didn't arrive whole. Send it again.")
        await engine.stop()
    }

    // MARK: - The streamed answer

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
        let request = AssistantRequest(model: ModelMix.assistant, system: [AssistantInstructions.text, ""],
                                       tools: ReadTools.all.map(\.definition), messages: history, maxTokens: 16_000)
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
        XCTAssertEqual(body["tools"]?.array?.count, ReadTools.all.count)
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

    /// The instructions hold no details of the family and never ask for a password; the date note is found again.
    func testTheInstructionsAndNotes() {
        let text = AssistantInstructions.text
        XCTAssertTrue(text.contains("The Sahrawat Portfolio"))
        for word in ["password", "PIN", "one-time code"] { XCTAssertTrue(text.contains(word), word) }
        XCTAssertNil(text.range(of: #"\d{4,}"#, options: .regularExpression), "no account or other numbers")
        let history: [ChatMessage] = [.user("Q"), .system("\(AssistantInstructions.dateNote("2026-11-14"))\nAsked on the Home page."),
                                      ChatMessage(role: "assistant", content: [["type": "text", "text": "A"]]), .user("Q2"),
                                      .system("Asked on the Gold page.")]
        XCTAssertEqual(Assistant.lastDate(in: history), "2026-11-14")
        XCTAssertNil(Assistant.lastDate(in: []))
    }
}
