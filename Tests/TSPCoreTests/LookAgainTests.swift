import XCTest
@testable import TSPCore

/// "Look again on" dates (memory step 4) with a made-up family: a note still true whose day has come is brought back
/// in "Needs you", oldest day first, until Done; Done changes nothing about the note; a new day brings it back.
final class LookAgainTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL, MemoryStore) {
        let root = URL(fileURLWithPath: "/tmp/tspl-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root, try XCTUnwrap(engine.memory))
    }

    func saved(_ result: RememberResult) throws -> Int {
        guard case .saved(let id) = result else { throw XCTSkip("not saved: \(result)") }
        return id
    }

    func testNotesComeBackOnTheirDay() async throws {
        let (engine, root, memory) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let mother = try await engine.store!.add("people", ["name": "Kavita Testname", "label": "Mother"], label: "made up")
        func note(_ body: String, kind: MemoryKind = .decision, person: Int? = nil, day: String?, on start: String = "2026-10-01") async throws -> Int {
            try saved(try await memory.remember(person: person, kind: kind, body: body, details: NoteDetails(why: "Made up", lookAgainOn: day),
                                                source: "chat", by: .agent, on: start))
        }
        let overdue = try await note("Hold the made-up gold fund until the next review", day: "2026-11-18")
        let today = try await note("Mother keeps the made-up deposit at the same bank", kind: .plan, person: mother, day: "2026-11-20")
        let later = try await note("Look at the made-up index fund later", day: "2026-11-25")
        _ = try await note("A made-up fact with no day", kind: .fact, day: nil)
        let ended = try await note("A made-up decision no longer true", day: "2026-11-15")
        try await memory.end(ended, on: "2026-11-10", by: .you)

        var cards = await LookAgain.cards(memory, db: engine.db, today: "2026-11-20")
        XCTAssertEqual(cards.map(\.refId), [overdue, today], "the oldest day first; not a later day, a note with no day, or one no longer true")
        XCTAssertEqual(cards.first?.title, "Hold the made-up gold fund until the next review")
        XCTAssertEqual(cards.first?.detail, "Decision · Household · look again on 18 Nov")
        XCTAssertEqual(cards.last?.detail, "Plan · Mother · look again on 20 Nov")
        XCTAssertTrue(cards.allSatisfy { $0.kind == .lookAgain })

        // Done on a card: it goes, and nothing about the note changes.
        let edits = try await engine.db.scalarInt("select count(*)::int from memory_edits")
        let versions = try await engine.db.scalarText("select string_agg(note_id || ':' || valid_during::text || ':' || coalesce(look_again_on::text, '-'), ',' order by note_id, valid_during) from memory_notes")
        try await LookAgain.done(engine.db, cardID: cards[0].id)
        cards = await LookAgain.cards(memory, db: engine.db, today: "2026-11-20")
        XCTAssertEqual(cards.map(\.refId), [today])
        let editsAfter = try await engine.db.scalarInt("select count(*)::int from memory_edits")
        let versionsAfter = try await engine.db.scalarText("select string_agg(note_id || ':' || valid_during::text || ':' || coalesce(look_again_on::text, '-'), ',' order by note_id, valid_during) from memory_notes")
        XCTAssertEqual(editsAfter, edits, "Done writes no note")
        XCTAssertEqual(versionsAfter, versions)

        // A new day set on the note brings it back on that day, not before.
        try await memory.change(overdue, to: "Hold the made-up gold fund until the next review", details: NoteDetails(lookAgainOn: "2026-12-01"),
                                source: "page", by: .you, on: "2026-11-20")
        cards = await LookAgain.cards(memory, db: engine.db, today: "2026-11-20")
        XCTAssertEqual(cards.map(\.refId), [today])
        cards = await LookAgain.cards(memory, db: engine.db, today: "2026-12-01")
        XCTAssertEqual(cards.map(\.refId), [today, later, overdue])

        // A card id that isn't a look-again card's changes nothing.
        try await LookAgain.done(engine.db, cardID: "news-brief-2026-11-20")
        try await LookAgain.done(engine.db, cardID: "look-again-1:not a day")
        let list = await LookAgain.doneList(engine.db)
        XCTAssertEqual(list, ["\(overdue):2026-11-18"])
        await engine.stop()
    }

    /// In "Needs you" they come after the day's news and before everything else; at most five at once, and Done on
    /// one lets the next show; the list of finished cards keeps the newest 500.
    func testInNeedsYouAndTheLimits() async throws {
        let (engine, root, memory) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        var ids: [Int] = []
        for n in 1...6 {
            ids.append(try saved(try await memory.remember(person: nil, kind: .decision, body: "Made-up decision number \(n)",
                                                           details: NoteDetails(lookAgainOn: "2026-11-0\(n)"), source: "chat", by: .agent, on: "2026-10-01")))
        }
        let needs = await engine.needsYou()
        let kinds = needs.map(\.kind)
        XCTAssertEqual(kinds.filter { $0 == .lookAgain }.count, 5)
        if let first = kinds.firstIndex(of: .lookAgain), let last = kinds.lastIndex(of: .lookAgain) {
            XCTAssertFalse(kinds[..<first].contains { ![.newsBrief, .newsItem, .newsFailed].contains($0) }, "\(kinds)")
            XCTAssertFalse(kinds[(last + 1)...].contains { [.newsBrief, .newsItem, .newsFailed].contains($0) }, "\(kinds)")
        }
        let shown = needs.filter { $0.kind == .lookAgain }
        try await LookAgain.done(engine.db, cardID: shown[0].id)
        let next = await LookAgain.cards(memory, db: engine.db, today: "2026-11-17")
        XCTAssertEqual(next.map(\.refId), Array(ids[1...5]))

        // Finished cards stay finished however many come after, each kept once; a note removed for good leaves no entry.
        let finishedCard = shown[0].id
        try await LookAgain.done(engine.db, cardID: finishedCard)
        for n in 1...505 { try await LookAgain.done(engine.db, cardID: "look-again-\(10_000 + n):2026-11-01") }
        var list = await LookAgain.doneList(engine.db)
        XCTAssertEqual(list, ["\(ids[0]):2026-11-01"], "only notes still there, once each")
        let stillHidden = await LookAgain.cards(memory, db: engine.db, today: "2026-11-17")
        XCTAssertFalse(stillHidden.contains { $0.id == finishedCard })
        try await LookAgain.done(engine.db, cardID: stillHidden[0].id)
        try await memory.forget(ids[0])
        try await LookAgain.done(engine.db, cardID: stillHidden[1].id)
        list = await LookAgain.doneList(engine.db)
        XCTAssertEqual(Set(list), Set(["\(ids[1]):2026-11-02", "\(ids[2]):2026-11-03"]), "the removed note's entry is gone")

        // Memory away (a restore running): no cards, nothing breaks.
        let none = await LookAgain.cards(nil, db: engine.db)
        XCTAssertTrue(none.isEmpty)

        await engine.stop()
    }

    /// From review round 1: a note may hold an email address, which never goes to Claude. A look-again card's words
    /// reach Claude by the assistant's Needs you list and by "Ask about this": both hide the address, also when the card's
    /// title would cut it in half. The card on Harsh's own screen keeps the note as written.
    func testEmailAddressesInANoteNeverReachClaude() async throws {
        let (engine, root, memory) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let today = Dates.today()
        let short = "Ask made.up.box@example.com about the made-up deposit"
        // No space before the 160th character, so the card's cut lands inside the address.
        let long = String(repeating: "-", count: 150) + "someone.else@example.org about it"
        for body in [short, long] {
            _ = try saved(try await memory.remember(person: nil, kind: .plan, body: body, details: NoteDetails(lookAgainOn: today),
                                                    source: "chat", by: .agent, on: "2026-10-01"))
        }
        let screen = await LookAgain.cards(memory, db: engine.db, today: today)
        XCTAssertTrue(screen.contains { $0.title.contains("made.up.box@example.com") }, "Harsh's own card keeps the note as written")

        let tool = await ToolRunner(tools: [ReadTools.findRecords]).run("find_records", input: ["kind": "needs_you"],
                                                                       context: AgentContext(engine: engine, today: today))
        for part in ["made.up.box", "example.com", "someone", "example.org", "@"] {
            XCTAssertFalse(tool.content.contains(part), "\(part) in \(tool.content)")
        }
        XCTAssertTrue(tool.content.contains("Ask [email address] about the made-up deposit"), tool.content)

        XCTAssertEqual(LookAgain.askDraft(short), "Looking again at my note: \"Ask [email address] about the made-up deposit\". ")
        XCTAssertFalse(LookAgain.askDraft(long).contains("@"))
        await engine.stop()
    }
}
