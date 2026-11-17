import XCTest
@testable import TSPCore

/// Issue #83: a change held for Harsh's Yes shows on its card everything the Yes saves: every text field and name in
/// full, and the "not sure" note the Yes puts into Needs you. Made-up data only.
final class HeldCardTests: XCTestCase {
    func testAHeldChangesCardShowsEverythingItsYesSaves() async throws {
        let root = URL(fileURLWithPath: "/tmp/tsph-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let runner = ToolRunner(tools: ChangeTools.all + SaveTools.all)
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
                                                              "reason": "Harsh asked"], context: pastTheLimit())
        let depositAsk = try XCTUnwrap(JSONValue.parse(deposit.content)?["question"]?.string, deposit.content)
        XCTAssertTrue(depositAsk.contains("\"\(longNote)\""), depositAsk)
        XCTAssertFalse(depositAsk.contains("Needs you"), "no not-sure note, no mention of one")

        // The card is what was stored for Harsh's Yes.
        let stored = try await engine.db.scalarText("select ask from held_changes order by id limit 1")
        XCTAssertEqual(stored, ask)
        await engine.stop()
    }
}
