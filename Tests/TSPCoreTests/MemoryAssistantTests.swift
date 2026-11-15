import XCTest
@testable import TSPCore

/// Memory step 2d: the memory tools given to the assistant, on made-up notes and chats, with stand-ins for Claude that
/// never leave the Mac.
extension MemoryWriteToolsTests {
    /// A request may hold at most 20 strict tools, 24 optional fields across their schemas and 16 fields with a choice of
    /// types (Anthropic's structured-outputs page, "Explicit limits"); past them every request is refused. Fields inside
    /// nested objects count too.
    func testTheStandardToolsFitTheStrictLimits() {
        let tools = Assistant.standardTools(beforeEachRequest: {})
        XCTAssertEqual(Set(tools.map(\.name)).count, tools.count, "tool names are unique")
        for name in ["look_back", "search_past_chats", "save_note", "change_note", "end_note", "delete_note"] {
            XCTAssertTrue(tools.contains { $0.name == name }, name)
        }
        func count(_ v: JSONValue) -> (optional: Int, unions: Int) {
            switch v {
            case .array(let a): return a.map(count).reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
            case .object(let o):
                var optional = 0, unions = 0
                if case .array? = o["type"] { unions += 1 }
                if o["anyOf"] != nil { unions += 1 }
                if case .object(let properties)? = o["properties"] {
                    var required: Set<String> = []
                    if case .array(let r)? = o["required"] { required = Set(r.compactMap(\.string)) }
                    optional += properties.keys.filter { !required.contains($0) }.count
                }
                for child in o.values { let c = count(child); optional += c.optional; unions += c.unions }
                return (optional, unions)
            default: return (0, 0)
            }
        }
        let strict = tools.filter(\.strict)
        let totals = strict.map { count($0.inputSchema) }.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
        XCTAssertLessThanOrEqual(strict.count, 20)
        XCTAssertLessThanOrEqual(totals.0, 24, "optional fields across strict tools")
        XCTAssertLessThanOrEqual(totals.1, 16, "fields with a choice of types across strict tools")
    }

    /// The app's own checks are the guard on what Claude sends the memory tools: a malformed call gets a plain error, and
    /// nothing is saved, held or paid for.
    func testMalformedCallsGetPlainErrors() async throws {
        let s = try await make()
        let runner = ToolRunner(tools: s.runner.tools + [MemoryTools.deleteNote])
        let cases: [(String, JSONValue, String)] = [
            ("save_note", ["wording": 5, "kind": "fact"], "wording must be text"),
            ("save_note", ["wording": "Riya likes tea"], "kind is needed"),
            ("save_note", ["wording": "Riya likes tea", "kind": "opinion"], "kind must be one of"),
            ("save_note", ["wording": "Riya likes tea", "kind": "fact", "person": 3], "person must be text"),
            ("save_note", ["wording": "Riya likes tea", "kind": "fact", "points_at": "goal 3"], "points_at needs kind"),
            ("save_note", ["wording": "Riya likes tea", "kind": "fact", "true_from": "yesterday"], "true_from must be a date"),
            ("change_note", ["note_id": "three", "wording": "Riya likes coffee"], "note_id must be a number"),
            ("change_note", ["note_id": 2.5, "wording": "Riya likes coffee"], "note_id must be a note's number"),
            ("change_note", ["note_id": 1], "wording is needed"),
            ("end_note", ["note_id": 1, "from": "soon"], "from must be a date"),
            ("end_note", [:], "note_id is needed"),
            ("delete_note", ["note_id": true], "note_id must be a number"),
            ("delete_note", [:], "note_id is needed"),
        ]
        for (tool, input, message) in cases {
            let r = await runner.run(tool, input: input, context: s.ctx)
            XCTAssertTrue(r.isError, "\(tool) \(input)")
            XCTAssertTrue(r.content.contains(message), "\(tool) \(input): \(r.content)")
        }
        let notes = try await s.memory.current(on: "2026-11-15")
        XCTAssertTrue(notes.isEmpty)
        XCTAssertTrue(s.call.bodies.isEmpty)
        let held = try await s.engine.db.scalarInt("select count(*)::int from held_changes", []) ?? -1
        XCTAssertEqual(held, 0)
    }

    func testSearchLeavesOutTheCurrentChat() async throws {
        let s = try await make()
        var chats: [Int] = []
        for title in ["Flat in Pune", "Pune again"] {
            let c = try await s.engine.db.insert("chats", ["title": .string(title)])
            try await s.engine.db.execute("insert into chat_messages (chat_id, seq, role, content) values ($1, 1, 'user', $2::jsonb)",
                                          [.int(c), .text(#""Riya wants a flat in Pune""#)])
            chats.append(c)
        }
        let runner = ToolRunner(tools: MemoryTools.read)
        func found(in chat: Int?) async throws -> [Int] {
            let r = await runner.run("search_past_chats", input: ["words": "Pune"], context: AgentContext(engine: s.engine, today: "2026-11-15", chat: chat))
            guard case .array(let hits)? = try object(r)["chats"] else { return [] }
            return hits.compactMap { $0["chat_id"]?.double.map { Int($0) } }.sorted()
        }
        let everywhere = try await found(in: nil)
        XCTAssertEqual(everywhere, chats.sorted())
        let elsewhere = try await found(in: chats[0])
        XCTAssertEqual(elsewhere, [chats[1]])
    }

    /// delete_note only asks: the app holds it for Harsh's Yes or No, and only his Yes deletes the note for good.
    func testDeleteNoteWaitsForHarshsYes() async throws {
        let s = try await make()
        let assistant = Assistant(engine: s.engine, model: StandInAssistant([]), tools: s.runner.tools + [MemoryTools.deleteNote])
        guard case .saved(let id) = try await s.memory.remember(person: s.riya, kind: .plan, body: "Riya wants a flat in Pune", source: "chat", by: .agent, on: "2026-01-01"),
              case .saved(let other) = try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", source: "chat", by: .agent, on: "2026-01-01")
        else { return XCTFail("not saved") }

        let recorder = ChangeRecorder()
        let ctx = AgentContext(engine: s.engine, today: "2026-11-15", changes: recorder)
        let held = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(id)], context: ctx))
        XCTAssertEqual(held["question"]?.string, "Delete note \(id), Sister's plan from 1 January 2026: \"Riya wants a flat in Pune\"?")
        XCTAssertEqual(held["changed"], .bool(false))
        let heldId = Int(try XCTUnwrap(held["held_id"]?.double))
        XCTAssertEqual(recorder.held, [heldId])
        var versions = try await s.memory.history(id).versions
        XCTAssertEqual(versions.count, 1, "nothing is deleted while it waits")

        // Asking again only asks again: nothing Claude sends can stand in for his Yes.
        let again = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(id)], context: ctx))
        XCTAssertEqual(again["held"], .bool(true))
        versions = try await s.memory.history(id).versions
        XCTAssertEqual(versions.count, 1)

        // Yes: the note is gone for good, and the card says so.
        let done = try await assistant.release(heldId)
        XCTAssertEqual(done.status, "done")
        XCTAssertEqual(done.result, "The note was deleted for good.")
        versions = try await s.memory.history(id).versions
        XCTAssertTrue(versions.isEmpty)

        // No: nothing changes.
        let ask = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(other)], context: ctx))
        try await assistant.decline(Int(try XCTUnwrap(ask["held_id"]?.double)))
        let kept = try await s.memory.history(other).versions
        XCTAssertEqual(kept.map(\.body), ["The car is blue"])

        // Two notes with the same words never read the same on the card.
        guard case .saved(let hers) = try await s.memory.remember(person: s.riya, kind: .decision, body: "Don't renew the car insurance", source: "chat", by: .agent, on: "2026-02-01"),
              case .saved(let ours) = try await s.memory.remember(person: nil, kind: .decision, body: "Don't renew the car insurance", source: "chat", by: .agent, on: "2026-02-01")
        else { return XCTFail("not saved") }
        let a = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(hers)], context: ctx))["question"]?.string
        let b = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(ours)], context: ctx))["question"]?.string
        XCTAssertEqual(b, "Delete note \(ours), the household's decision from 1 February 2026: \"Don't renew the car insurance\"?")
        XCTAssertNotEqual(a, b)

        // A note already gone when Yes is pressed (the app quit after the delete, or its clean-up failed) counts as
        // deleted, not as "couldn't be done".
        let gone = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(hers)], context: ctx))
        try await s.memory.forget(hers)
        let late = try await assistant.release(Int(try XCTUnwrap(gone["held_id"]?.double)))
        XCTAssertEqual(late.status, "done")
        XCTAssertEqual(late.result, "The note was deleted for good.")

        // Yes deletes only the note as the card showed it: if its wording changed since, nothing is deleted.
        let asked = try object(await assistant.tools.run("delete_note", input: ["note_id": .int(ours)], context: ctx))
        try await s.memory.change(ours, to: "Renew the car insurance after all", source: "chat", by: .agent, on: "2026-11-15")
        let stale = try await assistant.release(Int(try XCTUnwrap(asked["held_id"]?.double)))
        XCTAssertEqual(stale.status, "failed")
        let still = try await s.memory.history(ours).versions
        XCTAssertEqual(still.map(\.body), ["Don't renew the car insurance", "Renew the car insurance after all"])
    }

    /// Through the engine: the "Noted:" lines come from the tools' results, the chat id reaches each note and each money
    /// check's cost, and every current note is in the fixed start of each request.
    func testTheEngineShowsNotedLinesAndPassesTheChat() async throws {
        let s = try await make()
        let model = StandInAssistant([
            StandInAssistant.use([("save_note", ["wording": "Riya wants a flat in Pune", "kind": "plan", "person": "Sister"])]),
            StandInAssistant.say("I've noted that."),
            StandInAssistant.use([("save_note", ["wording": "Riya prefers the west of Pune", "kind": "preference", "person": "Sister"])], round: 2),
            StandInAssistant.say("Noted too."),
        ])
        let assistant = Assistant(engine: s.engine, model: model, tools: s.runner.tools + [MemoryTools.deleteNote], today: { "2026-11-15" })
        let first = try await assistant.ask(Assistant.Question("Riya wants a flat in Pune"))
        XCTAssertEqual(first.noted, ["Noted: Riya wants a flat in Pune"])
        let chat = try XCTUnwrap(first.chat)
        let saved = try await assistant.messages(in: chat)
        XCTAssertEqual(Assistant.noted(in: saved), ["Noted: Riya wants a flat in Pune"], "a saved chat shows the line too")

        let second = try await assistant.ask(Assistant.Question("She'd like the west side"), in: chat)
        XCTAssertEqual(second.noted, ["Noted: Riya prefers the west of Pune"])

        // A new chat's first round has no chat yet; the next question's note and check carry it.
        let notes = try await s.memory.current(on: "2026-11-15")
        XCTAssertEqual(notes.map(\.source), ["chat", "chat:\(chat)"])
        struct Row: Decodable { let chatId: Int? }
        let costs = try await s.engine.db.rows(Row.self, "select chat_id from ai_costs where purpose = 'memory_check' order by id", [])
        XCTAssertEqual(costs.map(\.chatId), [nil, chat])

        // Every current note is in the fixed start of each request.
        let requests = model.requests
        XCTAssertEqual(requests.first?.system.last, "Notes you keep for the user: none yet.")
        XCTAssertTrue(requests.last?.system.last?.contains("Riya wants a flat in Pune") ?? false)
    }

    /// Only the memory tools' own results give "Noted:" lines: another tool's answer with a "noted" field doesn't.
    func testNotedLinesComeOnlyFromTheMemoryTools() async throws {
        let s = try await make()
        let other = AgentTool(name: "flag_record", description: "A stand-in tool.", inputSchema: ToolSchema.object([:])) { _, _ in
            ["noted": "Noted: this isn't a memory note"]
        }
        let model = StandInAssistant([
            StandInAssistant.use([("flag_record", [:]), ("save_note", ["wording": "Riya wants a flat in Pune", "kind": "plan"])]),
            StandInAssistant.say("Done."),
        ])
        let assistant = Assistant(engine: s.engine, model: model, tools: s.runner.tools + [other], today: { "2026-11-15" })
        let outcome = try await assistant.ask(Assistant.Question("Riya wants a flat in Pune"))
        XCTAssertEqual(outcome.noted, ["Noted: Riya wants a flat in Pune"])
        let saved = try await assistant.messages(in: try XCTUnwrap(outcome.chat))
        XCTAssertEqual(Assistant.noted(in: saved), ["Noted: Riya wants a flat in Pune"])
    }

    /// The sample family's stand-in assistant saves a note without reaching Claude: its money check is a stand-in, and the
    /// Mac's own checks still refuse a secret.
    func testTheSampleFamilysAssistantSavesANoteOnTheMac() async throws {
        let s = try await make()
        let assistant = Assistant(engine: s.engine, model: DemoAssistant(), tools: DemoAssistant.tools, today: { "2026-11-15" })
        let saved = try await assistant.ask(Assistant.Question("Remember that Riya prefers paper statements"))
        XCTAssertEqual(saved.noted, ["Noted: Riya prefers paper statements"])
        XCTAssertTrue(saved.answer.hasPrefix("I've noted that."), saved.answer)
        let refused = try await assistant.ask(Assistant.Question("Remember that the UPI PIN is tiger"), in: saved.chat)
        XCTAssertEqual(refused.noted, [])
        XCTAssertTrue(refused.answer.hasPrefix("That wasn't saved: "), refused.answer)
        XCTAssertTrue(refused.answer.contains("Notes can't hold passwords, PINs, one-time codes or keys."), refused.answer)
        // Only a question that starts with "Remember" is a note; "remember" elsewhere is an ordinary question.
        let deposits = try await assistant.ask(Assistant.Question("Do you remember which deposits mature soon?"), in: saved.chat)
        XCTAssertEqual(deposits.noted, [])
        XCTAssertFalse(deposits.answer.hasPrefix("I've noted that"), deposits.answer)
        let empty = try await assistant.ask(Assistant.Question("Remember that"), in: saved.chat)
        XCTAssertEqual(empty.noted, [])
        let notes = try await s.memory.current(on: "2026-11-15")
        XCTAssertEqual(notes.map(\.body), ["Riya prefers paper statements"])
    }

    /// The sample family's stand-in asks to delete the note a "Forget that ..." names; only Yes deletes it.
    func testTheSampleFamilysAssistantAsksBeforeForgetting() async throws {
        let s = try await make()
        let assistant = Assistant(engine: s.engine, model: DemoAssistant(), tools: DemoAssistant.tools, today: { "2026-11-15" })
        let saved = try await assistant.ask(Assistant.Question("Remember that Riya prefers paper statements"))
        let chat = try XCTUnwrap(saved.chat)
        // Only the notes' own words are matched, never their labels ("fact", a date, "written by you").
        let labels = try await assistant.ask(Assistant.Question("Forget that fact"), in: chat)
        XCTAssertFalse(labels.answer.hasPrefix("The app is asking you below"), labels.answer)
        let none = try await assistant.heldChanges(in: chat)
        XCTAssertTrue(none.isEmpty)
        let asked = try await assistant.ask(Assistant.Question("Forget that Riya prefers paper statements"), in: chat)
        XCTAssertTrue(asked.answer.hasPrefix("The app is asking you below: Delete note"), asked.answer)
        let waiting = try await assistant.heldChanges(in: chat)
        let held = try XCTUnwrap(waiting.first { $0.status == "waiting" })
        var notes = try await s.memory.current(on: "2026-11-15")
        XCTAssertEqual(notes.count, 1, "nothing is deleted before Yes")
        let done = try await assistant.release(held.id)
        XCTAssertEqual(done.status, "done")
        notes = try await s.memory.current(on: "2026-11-15")
        XCTAssertTrue(notes.isEmpty)
    }

    /// The store itself won't let the agent remove, by ending a note, a wording Harsh wrote or corrected.
    func testTheStoreKeepsHarshsWordingFromTheAgentsEnd() async throws {
        let s = try await make()
        guard case .saved(let id) = try await s.memory.remember(person: nil, kind: .plan, body: "Arjun plans to retire at 55", source: "chat", by: .agent, on: "2026-01-01"),
              case .saved(let car) = try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", source: "chat", by: .agent, on: "2026-01-01")
        else { return XCTFail("not saved") }
        try await s.memory.change(id, to: "Arjun plans to retire at 58", source: "page", by: .you, on: "2026-02-01")
        try await s.memory.change(car, to: "The car is red", source: "chat", by: .agent, on: "2026-03-01")
        try await s.memory.correct(car, to: "The car is dark red", on: "2026-03-01")
        for (note, day) in [(id, "2026-02-01"), (id, "2026-01-15"), (car, "2026-03-01")] {
            do { try await s.memory.end(note, on: day, by: .agent); XCTFail("ended \(note) from \(day)") }
            catch { XCTAssertEqual(error as? MemoryError, .youChangedThis, "\(note) \(day)") }
        }
        let kept = try await s.memory.history(id).versions
        XCTAssertEqual(kept.map(\.body), ["Arjun plans to retire at 55", "Arjun plans to retire at 58"])
        // From a later day the agent can end it, and Harsh can end his own wording.
        try await s.memory.end(car, on: "2026-04-01", by: .agent)
        try await s.memory.end(id, on: "2026-02-01", by: .you)
    }
}
