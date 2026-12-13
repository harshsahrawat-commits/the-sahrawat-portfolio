import XCTest
@testable import TSPCore

/// Issue #83: a change held for Harsh's Yes shows on its card everything the Yes saves: every text field and name in
/// full, and the "not sure" note the Yes puts into Needs you. Made-up data only.
final class HeldCardTests: XCTestCase {
    struct Row: Decodable { let id: Int }

    func testAHeldChangesCardShowsEverythingItsYesSaves() async throws {
        let root = URL(fileURLWithPath: "/tmp/tsph-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let runner = ToolRunner(tools: ChangeTools.all + SaveTools.all)
        _ = try await engine.store!.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        // Ten records already changed in this question: the next change waits for a Yes.
        func pastTheLimit() -> AgentContext {
            let tally = ChangeTally()
            tally.add(SaveTools.manyAtOnce)
            return AgentContext(engine: engine, today: "2026-11-17", tally: tally)
        }
        let longName = "Example Share Made-up Industries and Holdings Private Limited of Somewhere Far Away"
        let longWhy = "Harsh wants to watch it until the made-up results come out, then decide with his mother"
        let unsure = "not sure which exchange it trades on"
        let watch = await runner.run("change_watchlist", input: ["action": "add", "kind": "share", "name": .string(longName), "why": .string(longWhy),
                                                                 "reason": "Harsh asked", "not_sure": .string(unsure)], context: pastTheLimit())
        let ask = try XCTUnwrap(JSONValue.parse(watch.content)?["question"]?.string, watch.content)
        XCTAssertTrue(ask.contains("\"\(longName)\""), ask)
        XCTAssertTrue(ask.contains("\"\(longWhy)\""), ask)
        XCTAssertTrue(ask.hasSuffix(" It also puts a check in Needs you: \"\(unsure)\"."), ask)

        let longNote = "Opened for the made-up school fees, to be renewed each year until the course finishes"
        let deposit = await runner.run("save_deposit", input: ["action": "add", "bank": "Made Up Bank", "put_in": 50000, "note": .string(longNote),
                                                              "person": "Me", "reason": "Harsh asked"], context: pastTheLimit())
        let depositAsk = try XCTUnwrap(JSONValue.parse(deposit.content)?["question"]?.string, deposit.content)
        XCTAssertTrue(depositAsk.contains("\"\(longNote)\""), depositAsk)
        XCTAssertFalse(depositAsk.contains("Needs you"), "no not-sure note, no mention of one")

        // An edit names the record in full, so two items whose names start alike never read the same.
        let first = longName + " One", second = longName + " Two"
        for n in [first, second] { _ = try await engine.store!.add("watchlist", ["kind": "share", "name": .string(n), "active": true], label: "made up") }
        let ids = try await engine.db.rows(Row.self, "select id from watchlist where name like 'Example Share Made-up%' order by id")
        var cards: [String] = []
        for row in ids {
            let edit = await runner.run("change_watchlist", input: ["action": "edit", "id": .number(Double(row.id)), "still_watching": false, "reason": "Harsh asked"],
                                        context: pastTheLimit())
            cards.append(JSONValue.parse(edit.content)?["question"]?.string ?? "")
        }
        XCTAssertTrue(cards[0].contains(first), cards[0])
        XCTAssertTrue(cards[1].contains(second), cards[1])
        XCTAssertNotEqual(cards[0], cards[1])

        // A very long name is capped at 300, like every other text field, and the card shows exactly the name saved.
        let huge = String(repeating: "Made-up very long name ", count: 30)
        let capped = await runner.run("change_watchlist", input: ["action": "add", "kind": "share", "name": .string(huge), "reason": "Harsh asked"],
                                      context: AgentContext(engine: engine, today: "2026-11-17"))
        XCTAssertEqual(JSONValue.parse(capped.content)?["changed"], true, capped.content)
        let savedName = try await engine.db.scalarText("select name from watchlist where name like 'Made-up very long name%'")
        XCTAssertEqual(savedName?.count, 300)

        // The card is what was stored for Harsh's Yes.
        let stored = try await engine.db.scalarText("select ask from held_changes order by id limit 1")
        XCTAssertEqual(stored, ask)
        await engine.stop()
    }
}
