import XCTest
@testable import TSPCore

/// The assistant's two memory tools that only read (memory step 2a), on a throwaway database with made-up notes and
/// made-up chats: Arjun and his sister Riya.
final class MemoryToolsTests: XCTestCase {
    func startEngine(breakMemory: Bool = false) async throws -> Engine {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspm-\(UUID().uuidString.prefix(6))", isDirectory: true))
        addTeardownBlock { try? FileManager.default.removeItem(at: paths.root) }
        if breakMemory {  // a data folder whose memory tables can't be made: memory stays off
            let server = PostgresServer(paths: paths)
            try server.start()
            let raw = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
            try await raw.execute("create table memory_notes (id text)")
            await raw.close()
            server.stop()
        }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        return engine
    }

    func object(_ r: ToolResult, file: StaticString = #filePath, line: UInt = #line) throws -> [String: JSONValue] {
        XCTAssertFalse(r.isError, r.content, file: file, line: line)
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: Data(r.content.utf8)) else {
            XCTFail("not an object", file: file, line: line); return [:]
        }
        return o
    }

    func list(_ v: JSONValue?) -> [[String: JSONValue]] {
        guard case .array(let a)? = v else { return [] }
        return a.compactMap { if case .object(let o) = $0 { return o }; return nil }
    }

    func strings(_ items: [[String: JSONValue]], _ key: String) -> [String?] { items.map { $0[key]?.string } }

    func testLookBack() async throws {
        let engine = try await startEngine()
        let store = engine.store!, memory = try XCTUnwrap(engine.memory)
        let arjun = try await store.add("people", ["name": "Arjun", "label": "Me", "sort": 0], label: "Add person")
        let riya = try await store.add("people", ["name": "Riya", "label": "Sister", "sort": 1], label: "Add person")
        guard case .saved(let sip) = try await memory.remember(person: riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                               details: NoteDetails(why: "Her salary comes on the 1st"), source: "chat", by: .agent, on: "2026-01-01"),
              case .saved(let goal) = try await memory.remember(person: arjun, kind: .plan, body: "Arjun plans to retire at 55", source: "chat", by: .agent, on: "2026-01-01"),
              case .saved = try await memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "page", by: .you, on: "2025-12-01")
        else { return XCTFail("the made-up notes weren't saved") }
        try await memory.change(sip, to: "Riya likes her SIP on the 10th", source: "page", by: .you, on: "2026-02-01")
        try await memory.correct(goal, to: "Arjun plans to retire at 58", on: "2026-03-01")

        let runner = ToolRunner(tools: MemoryTools.read)
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        func run(_ input: JSONValue) async -> ToolResult { await runner.run("look_back", input: input, context: ctx) }

        // A note's earlier wordings and who changed them.
        var o = try object(await run(["what": "note_history", "note_id": .int(sip)]))
        let versions = list(o["versions"])
        XCTAssertEqual(strings(versions, "wording"), ["Riya likes her SIP on the 5th", "Riya likes her SIP on the 10th"])
        XCTAssertEqual(strings(versions, "written_by"), ["assistant", "user"])
        XCTAssertEqual(strings(versions, "no_longer_true_from"), ["2026-02-01", nil])
        XCTAssertEqual(strings(versions, "why"), ["Her salary comes on the 1st", "Her salary comes on the 1st"])
        XCTAssertEqual(strings(versions, "about"), ["Sister", "Sister"])
        let edits = list(o["edits"])
        XCTAssertEqual(strings(edits, "action"), ["remember", "change"])
        XCTAssertEqual(edits.last?["changed"], ["wording": ["old": "Riya likes her SIP on the 5th", "new": "Riya likes her SIP on the 10th"]])
        o = try object(await run(["what": "note_history", "note_id": .int(goal)]))
        XCTAssertEqual(strings(list(o["versions"]), "wording"), ["Arjun plans to retire at 58"])
        XCTAssertEqual(strings(list(o["edits"]), "action"), ["remember", "correct"])
        XCTAssertEqual(list(o["edits"]).last?["changed"], ["wording": ["old": "Arjun plans to retire at 55", "new": "Arjun plans to retire at 58"]])
        XCTAssertEqual(list(o["edits"]).last?["by"]?.string, "user")

        // What was true on a day, for everyone or one person (with the whole household's).
        o = try object(await run(["what": "true_on", "date": "2026-01-15"]))
        XCTAssertEqual(Set(strings(list(o["notes"]), "wording").compactMap { $0 }),
                       ["Riya likes her SIP on the 5th", "Arjun plans to retire at 58", "The family moved to Gurugram"])
        o = try object(await run(["what": "true_on", "date": "2026-01-15", "person": "Riya"]))
        XCTAssertEqual(o["for"]?.string, "Sister")
        XCTAssertEqual(Set(strings(list(o["notes"]), "wording").compactMap { $0 }), ["Riya likes her SIP on the 5th", "The family moved to Gurugram"])
        o = try object(await run(["what": "true_on"]))  // today
        XCTAssertEqual(o["date"]?.string, "2026-11-15")
        XCTAssertTrue(strings(list(o["notes"]), "wording").contains("Riya likes her SIP on the 10th"))
        o = try object(await run(["what": "true_on", "limit": 1]))
        XCTAssertEqual(list(o["notes"]).count, 1)
        XCTAssertEqual(o["count"], .int(3))

        // What started and stopped being true between two days.
        o = try object(await run(["what": "changes", "from": "2026-01-01", "to": "2026-02-28"]))
        let changes = list(o["changes"])
        func lines(_ items: [[String: JSONValue]]) -> [String] {
            items.map { "\($0["day"]?.string ?? "") \($0["what"]?.string ?? "") \($0["wording"]?.string ?? "")" }
        }
        // A new wording on the same day is one "reworded" entry with the old wording, not "ended" and "started".
        XCTAssertEqual(lines(changes), ["2026-01-01 started Riya likes her SIP on the 5th", "2026-01-01 started Arjun plans to retire at 58",
                                        "2026-02-01 reworded Riya likes her SIP on the 10th"])
        XCTAssertEqual(changes.last?["changed"], ["wording": ["old": "Riya likes her SIP on the 5th", "new": "Riya likes her SIP on the 10th"]])
        o = try object(await run(["what": "changes", "from": "2026-01-01", "to": "2026-02-28", "person": "Riya"]))
        XCTAssertEqual(o["for"]?.string, "Sister")
        XCTAssertEqual(lines(list(o["changes"])), ["2026-01-01 started Riya likes her SIP on the 5th", "2026-02-01 reworded Riya likes her SIP on the 10th"])
        // A limit that only some kinds of look-back use doesn't stop the others.
        let history = await run(["what": "note_history", "note_id": .int(goal), "limit": 500])
        XCTAssertFalse(history.isError, history.content)

        // Plain errors Claude can correct.
        for (input, says) in [(["what": "note_history"], "needs note_id"), (["what": "note_history", "note_id": 999], "no note 999"),
                              (["what": "changes"], "needs from"), (["what": "changes", "from": "2026-03-01", "to": "2026-01-01"], "on or before"),
                              ([:], "what is needed"), (["what": "everything"], "must be one of"), (["what": "true_on", "person": "Nobody"], "No one called")]
                              as [(JSONValue, String)] {
            let r = await run(input)
            XCTAssertTrue(r.isError, "\(input)")
            XCTAssertTrue(r.content.contains(says), "\(input): \(r.content)")
        }

        // A change of the reason alone is "details changed", with the old and new reason; a change of wording and reason is
        // "reworded", with both. The edit list says the same.
        guard case .saved(let gold) = try await memory.remember(person: arjun, kind: .plan, body: "Arjun buys gold every Diwali",
                                                                details: NoteDetails(why: "His father did"), source: "chat", by: .agent, on: "2026-04-01")
        else { return XCTFail("not saved") }
        try await memory.change(gold, to: "Arjun buys gold every Diwali", kind: .decision, details: NoteDetails(why: "It is a family custom"),
                                source: "page", by: .you, on: "2026-05-01")
        try await memory.change(gold, to: "Arjun buys gold on Dhanteras", details: NoteDetails(why: "The prices are lower then"),
                                source: "page", by: .you, on: "2026-06-01")
        o = try object(await run(["what": "changes", "from": "2026-04-01", "to": "2026-06-30", "person": "Me"]))
        let goldChanges = list(o["changes"]).filter { $0["note_id"] == .int(gold) }
        XCTAssertEqual(strings(goldChanges, "what"), ["started", "details changed", "reworded"])
        XCTAssertEqual(goldChanges[1]["changed"], ["kind": ["old": "plan", "new": "decision"], "why": ["old": "His father did", "new": "It is a family custom"]])
        XCTAssertEqual(goldChanges[2]["changed"], ["wording": ["old": "Arjun buys gold every Diwali", "new": "Arjun buys gold on Dhanteras"],
                                                   "why": ["old": "It is a family custom", "new": "The prices are lower then"]])
        o = try object(await run(["what": "note_history", "note_id": .int(gold)]))
        let goldEdits = list(o["edits"])
        XCTAssertEqual(strings(goldEdits, "action"), ["remember", "change", "change"])
        XCTAssertEqual(goldEdits[0]["wording"]?.string, "Arjun buys gold every Diwali")
        XCTAssertEqual(goldEdits[1]["changed"], ["kind": ["old": "plan", "new": "decision"], "why": ["old": "His father did", "new": "It is a family custom"]])

        // Ending a note on a day before a later version: the edit keeps every wording it ended.
        guard case .saved(let car) = try await memory.remember(person: arjun, kind: .plan, body: "Arjun wants a red car", source: "chat", by: .agent, on: "2026-01-01")
        else { return XCTFail("not saved") }
        try await memory.change(car, to: "Arjun wants a blue car", source: "chat", by: .agent, on: "2026-03-01")
        try await memory.end(car, on: "2026-02-01", by: .you)
        o = try object(await run(["what": "note_history", "note_id": .int(car)]))
        let ended = try XCTUnwrap(list(o["edits"]).last)
        XCTAssertEqual(ended["action"]?.string, "end")
        XCTAssertEqual(ended["old_wording"], .array(["Arjun wants a red car", "Arjun wants a blue car"]))
        XCTAssertEqual(ended["new_wording"], .array(["Arjun wants a red car"]))

        // Tool answers never carry an email address (CLAUDE.md: never the email addresses the app keeps).
        guard case .saved(let mail) = try await memory.remember(person: arjun, kind: .fact, body: "Statements come from alerts.box@example.com",
                                                                details: NoteDetails(why: "Set up by bank.desk@example.co.in"), source: "chat", by: .you, on: "2026-01-01")
        else { return XCTFail("not saved") }
        let answer = await run(["what": "note_history", "note_id": .int(mail)])
        XCTAssertFalse(answer.content.contains("@"), answer.content)
        XCTAssertTrue(answer.content.contains("Statements come from [email address]"), answer.content)
    }

    func testSearchPastChats() async throws {
        let engine = try await startEngine()
        let db = engine.db!
        func chat(_ title: String?, _ messages: [(String, String, String)]) async throws -> Int {
            let id = try await db.insert("chats", ["title": .text(title)])
            for (seq, (role, content, at)) in messages.enumerated() {
                try await db.execute("insert into chat_messages (chat_id, seq, role, content, created_at) values ($1, $2, $3, $4::jsonb, $5::timestamptz)",
                                     [.int(id), .int(seq + 1), .text(role), .text(content), .text(at)])
            }
            return id
        }
        let car = try await chat("Car loan questions", [
            ("user", #""When does the car loan end?""#, "2026-11-14 20:00:00+00"),
            ("assistant", #"[{"type":"thinking","thinking":"zebrathink about the dates"},{"type":"text","text":"Your car loan ends in March 2028."},{"type":"tool_use","id":"t1","name":"find_records","input":{"kind":"loans"}}]"#, "2026-11-14 20:01:00+00"),
            ("user", #"[{"type":"tool_result","tool_use_id":"t1","content":"quokkatool loan record"}]"#, "2026-11-14 20:01:30+00"),
        ])
        let ppf = try await chat("Riya's PPF", [
            ("user", #""How is Riya's PPF doing?""#, "2026-10-01 05:00:00+00"),
            ("assistant", #"[{"type":"text","text":"Riya's PPF matures in 2031 and keeps earning interest."}]"#, "2026-10-01 05:01:00+00"),
        ])
        let mailChat = try await chat("Mail from mum.box@example.com", [("user", #""Why isn't mum.box@example.com being read?""#, "2026-11-01 10:00:00+00")])
        let gold = try await chat(nil, [("user", #""Should we buy more gold this Diwali?""#, "2026-10-20 10:00:00+00"),
                                        ("system", #""Today is 20 October 2026. gold note""#, "2026-10-20 10:00:00+00")])

        let runner = ToolRunner(tools: MemoryTools.read)
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        func search(_ input: JSONValue) async throws -> [[String: JSONValue]] {
            list(try object(await runner.run("search_past_chats", input: input, context: ctx))["chats"])
        }

        var hits = try await search(["words": "car loan"])
        XCTAssertEqual(hits.map { $0["chat_id"] }, [.int(car)])
        XCTAssertEqual(hits.first?["title"]?.string, "Car loan questions")
        XCTAssertEqual(hits.first?["day"]?.string, "2026-11-15", "the day is India time")
        let snippet = try XCTUnwrap(hits.first?["snippet"]?.string)
        XCTAssertTrue(snippet.localizedCaseInsensitiveContains("car loan"), snippet)
        XCTAssertFalse(snippet.contains("<b>"))
        hits = try await search(["words": "riya's ppf"])
        XCTAssertEqual(hits.map { $0["chat_id"] }, [.int(ppf)])
        hits = try await search(["words": "loan or gold"])
        XCTAssertEqual(Set(hits.compactMap { hit -> Double? in if case .number(let n)? = hit["chat_id"] { return n }; return nil }), [Double(car), Double(gold)])
        XCTAssertEqual(hits.first { $0["chat_id"] == .int(gold) }?["title"], .null)
        hits = try await search(["words": "loan or gold", "limit": 1])
        XCTAssertEqual(hits.count, 1)
        // Tool answers, thinking and the app's own system notes aren't searched; odd wording finds nothing without failing.
        for words in ["quokkatool", "zebrathink", "\"gold note\"", "!!! :* &|", "\"\""] {
            let found = try await search(["words": .string(words)])
            XCTAssertEqual(found.count, 0, words)
        }
        // An email address never goes back to Claude in a tool answer; the sidebar, on the Mac, shows the chat as it is.
        let mailAnswer = await runner.run("search_past_chats", input: ["words": "being read"], context: ctx)
        XCTAssertFalse(mailAnswer.content.contains("@"), mailAnswer.content)
        XCTAssertTrue(mailAnswer.content.contains("[email address]"), mailAnswer.content)
        // Hidden before the snippet is cut, so a cut can't leave part of an address behind.
        let longWords = Array(repeating: "abcdefghijklmn", count: 14).joined(separator: " ")
        _ = try await chat("Long answer", [("assistant", "[{\"type\":\"text\",\"text\":\"findme \(longWords) prefix.statements@icicibank.example.com and more words after it\"}]",
                                            "2026-11-02 10:00:00+00")])
        let cut = await runner.run("search_past_chats", input: ["words": "findme"], context: ctx)
        XCTAssertFalse(cut.content.contains("@"), cut.content)
        let mailLocal = try await engine.store.searchChats("being read")
        XCTAssertEqual(mailLocal.map(\.chatId), [mailChat])
        XCTAssertEqual(mailLocal.first?.title, "Mail from mum.box@example.com")
        // The sidebar's search is the same query.
        let viaStore = try await engine.store.searchChats("loan or gold")
        let viaFind = try await ChatSearch.find("loan or gold", in: db)
        XCTAssertEqual(viaStore, viaFind)
        XCTAssertEqual(viaStore.count, 2)

        for (input, says) in [([:], "words is needed"), (["words": "   "], "words is needed"),
                              (["words": .string(String(repeating: "a", count: 201))], "at most 200"), (["words": "loan", "limit": 21], "1 to 20")]
                              as [(JSONValue, String)] {
            let r = await runner.run("search_past_chats", input: input, context: ctx)
            XCTAssertTrue(r.isError, "\(input)")
            XCTAssertTrue(r.content.contains(says), r.content)
        }

        // 2,000 made-up messages: the search stays quick without an index.
        try await db.execute("""
            insert into chat_messages (chat_id, seq, role, content)
            select $1, 100 + g, case g % 2 when 0 then 'user' else 'assistant' end,
                   to_jsonb('Made-up question number ' || g || ' about ' || (array['the flat', 'school fees', 'travel', 'health'])[1 + g % 4])
            from generate_series(1, 2000) g
            """, [.int(ppf)])
        let clock = Date()
        let many = try await ChatSearch.find("school fees", limit: 20, in: db)
        let took = Date().timeIntervalSince(clock)
        print(String(format: "Chat search over 2,000 made-up messages: %.0f ms", took * 1000))
        XCTAssertEqual(many.map(\.chatId), [ppf])
        XCTAssertLessThan(took, 1)
    }

    func testMemoryOffAndTheSchemas() async throws {
        let engine = try await startEngine(breakMemory: true)
        XCTAssertFalse(engine.memoryAvailable)
        let runner = ToolRunner(tools: MemoryTools.read)
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        let off = await runner.run("look_back", input: ["what": "true_on"], context: ctx)
        XCTAssertTrue(off.isError)
        XCTAssertTrue(off.content.contains("Memory is off"), off.content)
        let chats = await runner.run("search_past_chats", input: ["words": "loan"], context: ctx)
        XCTAssertFalse(chats.isError, chats.content)

        // Strict schemas: every object closed, nothing strict mode refuses, and not yet among the assistant's tools.
        func check(_ v: JSONValue, _ path: String) {
            switch v {
            case .object(let o):
                for banned in ["minimum", "maximum", "minLength", "maxLength", "multipleOf"] { XCTAssertNil(o[banned], "\(path).\(banned)") }
                if o["properties"] != nil { XCTAssertEqual(o["additionalProperties"], .bool(false), path) }
                for (k, child) in o { check(child, "\(path).\(k)") }
            case .array(let a): for (i, child) in a.enumerated() { check(child, "\(path)[\(i)]") }
            default: break
            }
        }
        // Not strict, like the other read tools (the request's strict budget is kept for the change tools), but still
        // closed and plain, so they could be made strict later.
        for tool in MemoryTools.read {
            XCTAssertFalse(tool.strict, tool.name)
            XCTAssertNil(tool.definition["strict"])
            check(tool.inputSchema, tool.name)
        }
        XCTAssertEqual(MemoryTools.read.map(\.name), ["look_back", "search_past_chats"])
        XCTAssertTrue(Set(ReadTools.all.map(\.name)).isDisjoint(with: MemoryTools.read.map(\.name)))
    }
}
