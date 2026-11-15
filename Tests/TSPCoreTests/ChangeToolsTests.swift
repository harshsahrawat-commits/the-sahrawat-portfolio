import XCTest
@testable import TSPCore

/// The assistant's change tools (build step 3, first part), on a stand-in Claude and made-up records only.
final class ChangeToolsTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    func call(_ name: String, _ input: JSONValue, round: Int = 1) -> StandInAssistant.Step {
        { _ in StandInAssistant.reply([["type": "tool_use", "id": .string("toolu_\(round)_\(name)"), "name": .string(name), "input": input]],
                                      stop: "tool_use") }
    }

    /// Runs a request that waits for Harsh's yes: held first, then sent again confirmed after a "Yes" from him.
    func runWithYes(_ runner: ToolRunner, _ name: String, _ input: [String: JSONValue], engine: Engine, answer: String = "Yes") async -> ToolResult {
        let first = await runner.run(name, input: .object(input), context: AgentContext(engine: engine, transcript: [.user("Please do it")]))
        guard first.content.contains("\"held\":true") else { return first }
        let transcript: [ChatMessage] = [
            .user("Please do it"),
            ChatMessage(role: "assistant", content: [["type": "tool_use", "id": "toolu_h", "name": .string(name), "input": .object(input)]]),
            ChatMessage(role: "user", content: [["type": "tool_result", "tool_use_id": "toolu_h", "content": .string(first.content)]]),
            .user(answer),
        ]
        var confirmed = input
        confirmed["confirmed"] = true
        return await runner.run(name, input: .object(confirmed), context: AgentContext(engine: engine, transcript: transcript))
    }

    struct Change: Decodable { let batchId: Int; let chatId: Int?; let messageId: Int?; let reason: String?; let source: String; let label: String }

    func changes(_ db: DB) async throws -> [Change] {
        try await db.rows(Change.self, """
        select a.batch_id, a.chat_id, a.message_id, a.reason, b.source, b.label from assistant_changes a join batches b on b.id = a.batch_id order by a.batch_id
        """)
    }

    func result(_ m: ChatMessage, _ i: Int = 0) -> (text: String, error: Bool) {
        (m.content[i]["content"]?.string ?? "", m.content[i]["is_error"] == .bool(true))
    }

    /// A change is the assistant's: one batch in the change history with its reason, linked to the chat and the message
    /// that asked for it. "Not sure" puts a card in Needs you, and the usual Undo takes it all back.
    func testAChangeIsTheAssistantsAndLinkedToItsChat() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let db = engine.db!
        let model = StandInAssistant([
            { _ in StandInAssistant.reply([
                ["type": "tool_use", "id": "toolu_a", "name": "change_watchlist",
                 "input": ["action": "add", "kind": "share", "name": "Example Share", "code": "EXMPL.NS", "buy_at": 1450.5,
                           "reason": "You asked me to watch it", "not_sure": "the code"]],
                ["type": "tool_use", "id": "toolu_b", "name": "change_watchlist",
                 "input": ["action": "add", "kind": "fund", "name": "Example Fund", "reason": "You asked me to watch it"]],
            ], stop: "tool_use") },
            StandInAssistant.say("Both are on your watchlist."),
        ])
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        let outcome = try await assistant.ask(.init("Watch Example Share at 1450.5 and Example Fund"))
        let chat = try XCTUnwrap(outcome.chat)
        let saved = try await assistant.messages(in: chat)
        XCTAssertFalse(result(saved[3], 0).error, result(saved[3], 0).text)
        XCTAssertTrue(result(saved[3], 0).text.contains("\"changed\":true"))

        let items = try await engine.store.watchlist(person: nil)
        XCTAssertEqual(Set(items.map(\.name)), ["Example Share", "Example Fund"])
        XCTAssertEqual(items.first { $0.name == "Example Share" }?.targetPrice, 1450.5)

        let made = try await changes(db)
        XCTAssertEqual(made.map(\.label), ["Add to watchlist: Example Share", "Add to watchlist: Example Fund"], "one batch each, in the order asked")
        XCTAssertTrue(made.allSatisfy { $0.source == "assistant" && $0.chatId == chat && $0.reason == "You asked me to watch it" })
        let askedBy = try await db.scalarInt("select id::int from chat_messages where chat_id = $1 and seq = 3", [.int(chat)])
        XCTAssertTrue(made.allSatisfy { $0.messageId == askedBy }, "linked to the message with the tool requests")

        let needs = await engine.needsYou().filter { $0.kind == .notSure }
        XCTAssertEqual(needs.count, 1)
        XCTAssertTrue(needs.first?.title.contains("The assistant wasn't sure: the code") == true)

        _ = try await engine.store.undo(batch: made[0].batchId)
        let left = try await engine.store.watchlist(person: nil)
        XCTAssertEqual(left.map(\.name), ["Example Fund"])
        let stillOpen = await engine.needsYou().filter { $0.kind == .notSure }
        XCTAssertTrue(stillOpen.isEmpty, "Undo takes the card away with the change")
        await engine.stop()
    }

    /// A delete waits for Harsh's yes: held first; refused if confirmed before a message from him; done after it.
    func testADeleteWaitsForHarshsYes() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let deposit = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let found = await ToolRunner(tools: ReadTools.all).run("find_records", input: ["kind": "deposits"], context: AgentContext(engine: engine))
        XCTAssertTrue(found.content.contains("\"id\":\(deposit)"), "the read tools name each record's id")

        let ask: JSONValue = ["kind": "deposit", "id": .number(Double(deposit)), "reason": "You said it was closed"]
        var confirmed = ask.object ?? [:]
        confirmed["confirmed"] = true
        let model = StandInAssistant([
            call("delete_record", ask, round: 1),
            call("delete_record", .object(confirmed), round: 2),   // confirming itself in the same question
            StandInAssistant.say("Shall I delete the Test Bank deposit?"),
            call("delete_record", .object(confirmed), round: 3),   // after Harsh's yes
            StandInAssistant.say("Deleted."),
        ])
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        let first = try await assistant.ask(.init("Delete the Test Bank deposit"))
        let chat = try XCTUnwrap(first.chat)
        var saved = try await assistant.messages(in: chat)
        XCTAssertTrue(result(saved[3]).text.contains("\"held\":true"))
        XCTAssertTrue(result(saved[3]).text.contains("Ask Harsh whether to delete the fixed deposit \\\"Test Bank\\\""))
        XCTAssertTrue(result(saved[5]).error, "confirmed in the same question is refused")
        var still = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(still.count, 1, "nothing deleted before his yes")

        let second = try await assistant.ask(.init("Yes, delete it"), in: chat)
        XCTAssertEqual(second.answer, "Deleted.")
        saved = try await assistant.messages(in: chat)
        let last = try XCTUnwrap(saved.last { $0.content.first?["type"]?.string == "tool_result" })
        XCTAssertFalse(result(last).error, result(last).text)
        still = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(still.count, 0)
        let made = try await changes(engine.db)
        XCTAssertEqual(made.map(\.label), ["Delete fixed deposit: Test Bank"])

        // A confirmed request that was never held, or a different one, is refused too.
        let other = try await store.add("fixed_deposits", ["bank": "Other Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let transcript = saved + [ChatMessage.user("yes")]
        let r = await ToolRunner(tools: ChangeTools.all).run("delete_record",
                                                             input: ["kind": "deposit", "id": .number(Double(other)), "reason": "x", "confirmed": true],
                                                             context: AgentContext(engine: engine, transcript: transcript))
        XCTAssertTrue(r.isError)
        let kept = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(kept.count, 1)
        await engine.stop()
    }

    /// Only the assistant's own changes can be undone by it; the undo carries the reason; Needs you items settle once.
    func testUndoAndSettle() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let db = engine.db!
        let runner = ToolRunner(tools: ChangeTools.all)
        let ctx = AgentContext(engine: engine)
        _ = try await engine.store.add("watchlist", ["kind": "gold", "name": "Made up coin"], label: "made up")
        let latest = try await engine.store.batches(limit: 1)
        let manual = try XCTUnwrap(latest.first).id
        var r = await runner.run("undo_change", input: ["change_id": .number(Double(manual)), "reason": "x"], context: ctx)
        XCTAssertTrue(r.isError, "Harsh's own changes are his to undo")

        r = await runner.run("change_watchlist", input: ["action": "add", "kind": "fund", "name": "Example Fund", "reason": "asked",
                                                         "not_sure": "which fund"], context: ctx)
        XCTAssertFalse(r.isError, r.content)
        let needs = await engine.needsYou()
        let review = try XCTUnwrap(needs.first { $0.kind == .notSure }?.refId)
        r = await runner.run("settle_needs_you", input: ["review_id": .number(Double(review)), "outcome": "fixed", "reason": "Harsh checked it"],
                             context: ctx)
        XCTAssertFalse(r.isError, r.content)
        let open = await engine.needsYou().filter { $0.kind == .notSure }
        XCTAssertTrue(open.isEmpty)
        r = await runner.run("settle_needs_you", input: ["review_id": .number(Double(review)), "outcome": "ok", "reason": "again"], context: ctx)
        XCTAssertTrue(r.isError, "settled once")

        var made = try await changes(db)
        let added = try XCTUnwrap(made.first { $0.label == "Add to watchlist: Example Fund" }).batchId
        r = await runWithYes(runner, "undo_change", ["change_id": .number(Double(added)), "reason": "Harsh changed his mind"], engine: engine)
        XCTAssertTrue(r.isError, "the settle came later and touched the same card, so Undo names it: \(r.content)")
        made = try await changes(db)
        let settle = try XCTUnwrap(made.first { $0.label.hasPrefix("Settled") }).batchId
        r = await runner.run("undo_change", input: ["change_id": .number(Double(settle)), "reason": "Harsh changed his mind"], context: ctx)
        XCTAssertTrue(r.content.contains("\"held\":true"), "an undo waits for Harsh's yes too")
        r = await runWithYes(runner, "undo_change", ["change_id": .number(Double(settle)), "reason": "Harsh changed his mind"], engine: engine)
        XCTAssertFalse(r.isError, r.content)
        r = await runWithYes(runner, "undo_change", ["change_id": .number(Double(added)), "reason": "Harsh changed his mind"], engine: engine)
        XCTAssertFalse(r.isError, r.content)
        let names = try await engine.store.watchlist(person: nil).map(\.name)
        XCTAssertEqual(names, ["Made up coin"])
        let undoReasons = try await db.rows(Change.self, """
        select a.batch_id, a.chat_id, a.message_id, a.reason, b.source, b.label from assistant_changes a join batches b on b.id = a.batch_id
        where b.source = 'undo'
        """)
        XCTAssertEqual(undoReasons.count, 2)
        XCTAssertTrue(undoReasons.allSatisfy { $0.reason == "Harsh changed his mind" })
        await engine.stop()
    }

    /// Wrong requests are refused plainly and change nothing.
    func testWrongRequestsChangeNothing() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let runner = ToolRunner(tools: ChangeTools.all)
        let ctx = AgentContext(engine: engine)
        let before = try await engine.store.batches(limit: 100).count
        for (name, input) in [
            ("delete_record", ["kind": "person", "id": 1, "reason": "x"]),
            ("delete_record", ["kind": "deposit", "id": 999, "reason": "x"]),
            ("change_watchlist", ["action": "add", "kind": "share", "reason": "x"]),
            ("change_watchlist", ["action": "add", "kind": "crypto", "name": "Made up", "reason": "x"]),
            ("change_watchlist", ["action": "add", "kind": "share", "name": "Made up"]),
            ("change_watchlist", ["action": "add", "kind": "share", "name": "Made up", "buy_at": -5, "reason": "x"]),
            ("change_watchlist", ["action": "edit", "id": 999, "name": "Made up", "reason": "x"]),
            ("settle_needs_you", ["review_id": 999, "outcome": "ok", "reason": "x"]),
        ] as [(String, JSONValue)] {
            let r = await runner.run(name, input: input, context: ctx)
            XCTAssertTrue(r.isError, "\(name) \(input.encodedString())")
        }
        let after = try await engine.store.batches(limit: 100).count
        XCTAssertEqual(after, before, "nothing changed")
        await engine.stop()
    }

    /// Only a yes in Harsh's next message confirms: not a no, not a yes further on, and a reworded reason is still the
    /// same request. An account with holdings in it isn't deleted, and an add says the new record's id.
    func testTheYesIsHarshsNextMessage() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let runner = ToolRunner(tools: ChangeTools.all)
        let fd = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let ask: [String: JSONValue] = ["kind": "deposit", "id": .number(Double(fd)), "reason": "You said it closed"]
        var r = await runWithYes(runner, "delete_record", ask, engine: engine, answer: "No, keep it")
        XCTAssertTrue(r.isError, "a no is not a yes")
        r = await runWithYes(runner, "delete_record", ask, engine: engine, answer: "What did I spend on food?")
        XCTAssertTrue(r.isError, "another question is not a yes")

        // A yes two messages later doesn't confirm an old hold.
        let held = await runner.run("delete_record", input: .object(ask), context: AgentContext(engine: engine, transcript: [.user("Delete it")]))
        let old: [ChatMessage] = [
            .user("Delete it"),
            ChatMessage(role: "assistant", content: [["type": "tool_use", "id": "toolu_h", "name": "delete_record", "input": .object(ask)]]),
            ChatMessage(role: "user", content: [["type": "tool_result", "tool_use_id": "toolu_h", "content": .string(held.content)]]),
            .user("Wait, first tell me the balance"), ChatMessage(role: "assistant", content: [["type": "text", "text": "Made up balance."]]),
            .user("Yes"),
        ]
        var confirmed = ask
        confirmed["confirmed"] = true
        r = await runner.run("delete_record", input: .object(confirmed), context: AgentContext(engine: engine, transcript: old))
        XCTAssertTrue(r.isError, "the yes must answer the hold")
        var deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.count, 1)

        // The same request with a reworded reason, after a yes.
        let transcript: [ChatMessage] = Array(old.prefix(3)) + [.user("Yes, go ahead")]
        confirmed["reason"] = "Harsh confirmed it"
        r = await runner.run("delete_record", input: .object(confirmed), context: AgentContext(engine: engine, transcript: transcript))
        XCTAssertFalse(r.isError, r.content)
        deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.count, 0)

        let account = try await store.add("accounts", ["kind": "demat", "institution": "Test Broker", "currency": "INR"], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share", "account_id": .number(Double(account))], label: "made up")
        r = await runWithYes(runner, "delete_record", ["kind": "account", "id": .number(Double(account)), "reason": "x"], engine: engine)
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.content.contains("still has holdings"), r.content)

        r = await runner.run("change_watchlist", input: ["action": "add", "kind": "gold", "name": "Made up coin", "reason": "asked"],
                             context: AgentContext(engine: engine))
        let added = try await store.watchlist(person: nil)
        XCTAssertTrue(r.content.contains("\"id\":\(try XCTUnwrap(added.first).id)"), "the add names the new item's id: \(r.content)")

        XCTAssertTrue(ChangeTools.saysYes("Yes, delete it"))
        XCTAssertTrue(ChangeTools.saysYes("ok go ahead"))
        XCTAssertFalse(ChangeTools.saysYes("No"))
        XCTAssertFalse(ChangeTools.saysYes("don't, keep it"))
        XCTAssertFalse(ChangeTools.saysYes("yes but wait"))
        // From the review of #53: replies that are not a yes, each read as one before the fix.
        for reply in ["I'm not sure, what's its balance?", "Don’t delete it, ok?", "nahi, ok rehne do", "Are you sure? That's my salary account",
                      "I didn't say yes", "never delete it", "Is that ok?", "ha", "y", "Ok, wait", "Yes? Which one is it?", "mat karo, ok",
                      // Round 2 of the review: anything beyond plain yes words is not a yes.
                      "ok, forget it", "It's ok, leave it", "nah, it's ok", "Okay, skip it", "ok let me think", "ok rehne do",
                      "theek hai, rehne do", "ok chhod do", "ok, baad mein", "ok nhi", "ok नहीं", "ok but I cant decide", "is that ok",
                      "why delete it", "ok？"] {
            XCTAssertFalse(ChangeTools.saysYes(reply), reply)
        }
        for reply in ["Yes", "yes please", "Yeah, go ahead", "ok", "Okay, delete it", "Sure.", "Confirmed", "haan", "do it", "Yes, that’s fine",
                      "theek hai", "haan ji, kar do", "OK, undo it"] {
            XCTAssertTrue(ChangeTools.saysYes(reply), reply)
        }
        await engine.stop()
    }

    /// The list Claude is given: strict, marked as changing, nothing extra allowed, a reason always asked for, and no
    /// way to delete people, papers or files.
    func testDefinitions() {
        XCTAssertEqual(ChangeTools.all.count, 4)
        for t in ChangeTools.all {
            XCTAssertTrue(t.strict, t.name)
            XCTAssertTrue(t.changes, t.name)
            XCTAssertEqual(t.inputSchema["additionalProperties"], false, t.name)
            XCTAssertTrue(t.inputSchema["required"]?.array?.contains("reason") == true, t.name)
        }
        let tables = Set(ChangeTools.deletable.values.map(\.table))
        XCTAssertTrue(tables.isSubset(of: Set(Schema.loggedTables)), "only records the change history covers")
        XCTAssertTrue(tables.isDisjoint(with: ["people", "property_papers", "property_owners", "review_items", "documents"]))
    }
}
