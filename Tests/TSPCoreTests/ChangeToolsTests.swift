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

    /// Runs a request that is held for Harsh's Yes or No, then presses Yes on it, as the card would.
    func runWithYes(_ runner: ToolRunner, _ name: String, _ input: [String: JSONValue], engine: Engine) async -> ToolResult {
        let first = await runner.run(name, input: .object(input), context: AgentContext(engine: engine))
        guard let held = JSONValue.parse(first.content)?["held_id"]?.double.map(Int.init) else { return first }
        do {
            let done = try await Assistant(engine: engine, model: StandInAssistant([]), tools: runner.tools).release(held)
            return ToolResult(content: done.result ?? "", isError: done.status != "done")
        } catch {
            return ToolResult(content: error.localizedDescription, isError: true)
        }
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

    /// A delete is held: the app asks Harsh with Yes and No, nothing typed releases it, Yes carries it out with its card,
    /// No changes nothing, a question is answered once, and the assistant is told how Harsh answered.
    func testADeleteWaitsForTheAppsYes() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let db = engine.db!
        let deposit = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let found = await ToolRunner(tools: ReadTools.all).run("find_records", input: ["kind": "deposits"], context: AgentContext(engine: engine))
        XCTAssertTrue(found.content.contains("\"id\":\(deposit)"), "the read tools name each record's id")

        let ask: JSONValue = ["kind": "deposit", "id": .number(Double(deposit)), "reason": "You said it was closed"]
        let model = StandInAssistant([
            call("delete_record", ask, round: 1),
            StandInAssistant.say("The app is asking you about deleting the Test Bank deposit."),
            call("delete_record", ask, round: 2),   // after a typed "yes": held again, never deleted
            StandInAssistant.say("Please use the buttons."),
        ], repeating: StandInAssistant.say("Made up answer."))
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        let first = try await assistant.ask(.init("Delete the Test Bank deposit"))
        let chat = try XCTUnwrap(first.chat)
        var saved = try await assistant.messages(in: chat)
        XCTAssertTrue(result(saved[3]).text.contains("\"held\":true"))
        XCTAssertTrue(result(saved[3]).text.contains("Delete the fixed deposit at \\\"Test Bank\\\""), result(saved[3]).text)
        var held = try await assistant.heldChanges(in: chat)
        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held.first?.status, "waiting")
        XCTAssertEqual(held.first?.ask, "Delete the fixed deposit at \"Test Bank\", ₹1,000, maturing Friday 1 January 2027?")
        let askedBy = try await db.scalarInt("select id::int from chat_messages where chat_id = $1 and seq = 3", [.int(chat)])
        XCTAssertEqual(held.first?.messageId, askedBy, "the card goes under the message that asked")

        _ = try await assistant.ask(.init("Yes, delete it"), in: chat)
        var deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.count, 1, "nothing typed releases a held change")
        held = try await assistant.heldChanges(in: chat)
        XCTAssertEqual(held.map(\.status), ["waiting", "waiting"])

        let yes = try await assistant.release(held[0].id)
        XCTAssertEqual(yes.status, "done")
        deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.count, 0, "Yes carries it out")
        let made = try await changes(db)
        XCTAssertEqual(made.map(\.label), ["Delete the fixed deposit at \"Test Bank\", ₹1,000, maturing Friday 1 January 2027"])
        XCTAssertEqual(made.first?.chatId, chat)
        XCTAssertEqual(made.first?.messageId, askedBy, "its Undo card goes under the message that held it")
        do {
            _ = try await assistant.release(held[0].id)
            XCTFail("answered once")
        } catch { XCTAssertEqual(error as? AssistantError, .alreadyAnswered) }
        try await assistant.decline(held[1].id)
        do {
            try await assistant.decline(held[1].id)
            XCTFail("answered once")
        } catch { XCTAssertEqual(error as? AssistantError, .alreadyAnswered) }

        // The next question tells the assistant how Harsh answered, once.
        _ = try await assistant.ask(.init("Thanks"), in: chat)
        saved = try await assistant.messages(in: chat)
        let note = saved[saved.count - 2].text
        XCTAssertTrue(note.contains("Harsh pressed Yes on the app's question \"Delete the fixed deposit at \"Test Bank\", ₹1,000, maturing Friday 1 January 2027?\", and it was done."), note)
        XCTAssertTrue(note.contains("Harsh pressed No"), note)
        _ = try await assistant.ask(.init("And now?"), in: chat)
        saved = try await assistant.messages(in: chat)
        XCTAssertFalse(saved[saved.count - 2].role == "system" && saved[saved.count - 2].text.contains("pressed"), "told once")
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

    /// Every held kind is released by the app's Yes: a watchlist removal and an undo. A held change whose record has
    /// gone since is reported as not done. An account with holdings is refused before anything is held, and an add says
    /// the new record's id. Claude has no field to confirm anything.
    func testHeldChangeDetails() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let runner = ToolRunner(tools: ChangeTools.all)
        var r = await runner.run("change_watchlist", input: ["action": "add", "kind": "gold", "name": "Made up coin", "reason": "asked"],
                                 context: AgentContext(engine: engine))
        let added = try await store.watchlist(person: nil)
        let coin = try XCTUnwrap(added.first).id
        XCTAssertTrue(r.content.contains("\"id\":\(coin)"), "the add names the new item's id: \(r.content)")
        r = await runWithYes(runner, "change_watchlist", ["action": "remove", "id": .number(Double(coin)), "reason": "asked"], engine: engine)
        XCTAssertFalse(r.isError, r.content)
        let left = try await store.watchlist(person: nil)
        XCTAssertTrue(left.isEmpty)

        // Held, then the record goes before Harsh presses Yes: reported, not done.
        let fd = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let heldAnswer = await runner.run("delete_record", input: ["kind": "deposit", "id": .number(Double(fd)), "reason": "x"], context: AgentContext(engine: engine))
        let heldId = try XCTUnwrap(JSONValue.parse(heldAnswer.content)?["held_id"]?.double.map(Int.init))
        try await store.remove("fixed_deposits", id: fd, label: "made up")
        let late = try await Assistant(engine: engine, model: StandInAssistant([]), tools: ChangeTools.all).release(heldId)
        XCTAssertEqual(late.status, "failed")

        let account = try await store.add("accounts", ["kind": "demat", "institution": "Test Broker", "currency": "INR"], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share", "account_id": .number(Double(account))], label: "made up")
        r = await runner.run("delete_record", input: ["kind": "account", "id": .number(Double(account)), "reason": "x"], context: AgentContext(engine: engine))
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.content.contains("still has holdings"), r.content)

        XCTAssertEqual(late.result, "It couldn't be done. What it was about may have changed or gone since the question was asked.",
                       "plain words on the card, not the message meant for Claude")

        // A Yes cut off part way (the app quit) can be pressed again after a few minutes, and the change and its "done"
        // go in together.
        let fd2 = try await store.add("fixed_deposits", ["bank": "Second Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let second = await runner.run("delete_record", input: ["kind": "deposit", "id": .number(Double(fd2)), "reason": "x"], context: AgentContext(engine: engine))
        let secondId = try XCTUnwrap(JSONValue.parse(second.content)?["held_id"]?.double.map(Int.init))
        try await engine.db.execute("update held_changes set status = 'releasing', decided_at = now() - interval '6 minutes' where id = $1", [.int(secondId)])
        let retried = try await Assistant(engine: engine, model: StandInAssistant([]), tools: ChangeTools.all).release(secondId)
        XCTAssertEqual(retried.status, "done")
        let doneBatch = try await engine.db.scalarInt("select batch_id::int from held_changes where id = $1", [.int(secondId)])
        let deleted = try await engine.db.scalarText("select label from batches where id = $1", [.int(doneBatch ?? 0)])
        XCTAssertEqual(deleted, "Delete the fixed deposit at \"Second Bank\", ₹1,000, maturing Friday 1 January 2027",
                       "marked done in the change's own batch")

        for t in ChangeTools.all { XCTAssertNil(t.inputSchema["properties"]?["confirmed"], "\(t.name) has no way to confirm") }
        await engine.stop()
    }

    /// Each held question names its one record in the app's own words: two alike deposits at the same bank, one Mother's
    /// and one Sister's, never read the same, and an undo says when its change was made (review of #53).
    func testHeldQuestionsNameTheirRecord() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let mother = try await store.add("people", ["name": "Test Mother", "label": "Mother", "sort": 2], label: "made up")
        let sister = try await store.add("people", ["name": "Test Sister", "label": "Sister", "sort": 3], label: "made up")
        var questions: [String] = []
        for person in [mother, sister] {
            let fd = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 300000, "maturity_date": "2026-12-10",
                                                            "person_id": .number(Double(person))], label: "made up")
            let r = await ToolRunner(tools: ChangeTools.all).run("delete_record", input: ["kind": "deposit", "id": .number(Double(fd)), "reason": "x"],
                                                                 context: AgentContext(engine: engine))
            questions.append(try XCTUnwrap(JSONValue.parse(r.content)?["question"]?.string))
        }
        XCTAssertEqual(questions, ["Delete the fixed deposit at \"Test Bank\", Mother's, ₹3,00,000, maturing Thursday 10 December 2026?",
                                   "Delete the fixed deposit at \"Test Bank\", Sister's, ₹3,00,000, maturing Thursday 10 December 2026?"])
        // After Yes on both, History and the undo questions tell them apart too.
        let ctx = AgentContext(engine: engine)
        let assistantForYes = Assistant(engine: engine, model: StandInAssistant([]), tools: ChangeTools.all)
        struct HeldId: Decodable { let id: Int }
        let heldIds = try await engine.db.rows(HeldId.self, "select id from held_changes order by id")
        for h in heldIds { try await assistantForYes.release(h.id) }
        let labels = try await store.batches(limit: 2).map(\.label)
        XCTAssertEqual(Set(labels).count, 2, "two alike deletes have two different labels: \(labels)")
        XCTAssertTrue(labels.allSatisfy { $0.contains("Mother's") || $0.contains("Sister's") })

        // Every kind is described in plain words with the figures the app shows, and only an account shows its masked
        // number. A loan whose amount isn't read yet isn't called paid off.
        let loan = try await store.add("loans", ["lender": "Test Lender", "kind": "card", "outstanding": 0], label: "made up")
        try await engine.db.execute("insert into review_items(entity_table, entity_id, message) values ('loans', $1, 'Made up: amount not read')", [.int(loan)])
        let policy = try await store.add("insurance_policies", ["insurer": "Test Insurer", "kind": "term", "number": "POL123456789",
                                                                "sum_assured": 5000000], label: "made up")
        let account = try await store.add("accounts", ["kind": "broker_us", "institution": "Test Broker", "number": "AB12345678",
                                                       "currency": "USD"], label: "made up")
        let short = try await store.add("accounts", ["kind": "bank", "institution": "Tiny Bank", "number": "12", "currency": "INR"], label: "made up")
        let fdNumbered = try await store.add("fixed_deposits", ["bank": "Number Bank", "principal": 1000, "number": "FD99887766"], label: "made up")
        let words = [
            try await ChangeTools.describe("loan", id: loan, ctx: ctx),
            try await ChangeTools.describe("insurance", id: policy, ctx: ctx),
            try await ChangeTools.describe("account", id: account, ctx: ctx),
            try await ChangeTools.describe("account", id: short, ctx: ctx),
            try await ChangeTools.describe("deposit", id: fdNumbered, ctx: ctx),
        ].compactMap { $0 }
        XCTAssertEqual(words, [
            "the credit card dues from \"Test Lender\", the amount still owed not read yet",
            "the term life policy from \"Test Insurer\", cover ₹50,00,000",
            "the US share account at \"Test Broker\" ••5678",
            "the bank account at \"Tiny Bank\"",
            "the fixed deposit at \"Number Bank\", ₹1,000",
        ])
        for w in words { XCTAssertFalse(w.contains("_") || w.contains("₹0 still") || w.contains("9887766") || w.contains("456789"), w) }

        // Every kind that can be deleted has its own words.
        for kind in ChangeTools.deletable.keys {
            let none = try await ChangeTools.describe(kind, id: 999_999, ctx: ctx)
            XCTAssertNil(none, "no such record: \(kind)")
        }
        let r = await ToolRunner(tools: ChangeTools.all).run("change_watchlist", input: ["action": "add", "kind": "share", "name": "Example Share",
                                                                                      "code": "EXMPL.NS", "reason": "x"], context: ctx)
        let batch = try XCTUnwrap(JSONValue.parse(r.content)?["change_id"]?.double.map(Int.init))
        let undo = await ToolRunner(tools: ChangeTools.all).run("undo_change", input: ["change_id": .number(Double(batch)), "reason": "x"], context: ctx)
        let undoQuestion = try XCTUnwrap(JSONValue.parse(undo.content)?["question"]?.string)
        XCTAssertTrue(undoQuestion.hasPrefix("Undo \"Add to watchlist: Example Share\", the change made on "), undoQuestion)
        await engine.stop()
    }

    /// A question held in a round whose chat was deleted meanwhile is dropped, not left waiting where no card can show it.
    func testAHeldQuestionWithNoChatIsDropped() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let db = engine.db!
        let fd = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"], label: "made up")
        let first = try await Assistant(engine: engine, model: StandInAssistant([StandInAssistant.say("Made up answer.")]), today: { "2026-11-15" })
            .ask(.init("Made up question"))
        let chat = try XCTUnwrap(first.chat)
        let model = StandInAssistant([{ r in
            try await db.execute("delete from chats where id = $1", [.int(chat)])
            return try await self.call("delete_record", ["kind": "deposit", "id": .number(Double(fd)), "reason": "x"], round: 2)(r)
        }])
        do {
            _ = try await Assistant(engine: engine, model: model, today: { "2026-11-15" }).ask(.init("Delete it"), in: chat)
            XCTFail("the deleted chat is reported")
        } catch { XCTAssertEqual(error as? AssistantError, .chatGone) }
        let held = try await db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(held, 0)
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
