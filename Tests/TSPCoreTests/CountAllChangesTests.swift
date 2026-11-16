import XCTest
@testable import TSPCore

/// Harsh, 2026-11-16: every record changed while answering one question counts toward the limit of 10, whichever tool
/// changes it, and the next change after that waits for his Yes. Made-up records only.
final class CountAllChangesTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    let runner = ToolRunner(tools: SaveTools.all + ChangeTools.all)

    func held(_ r: ToolResult) -> Int? { JSONValue.parse(r.content)?["held_id"]?.double.map(Int.init) }

    /// Ten adds in one question go straight through; the eleventh is the app's question, and Harsh's Yes adds it.
    func testTheEleventhChangeWaits() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let question = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        for i in 1...10 {
            let r = await runner.run("save_deposit", input: ["action": "add", "bank": .string("Made Up Bank \(i)"), "put_in": 1000, "reason": "x"], context: question)
            XCTAssertTrue(r.content.contains("\"changed\":true"), "change \(i) goes through: \(r.content)")
        }
        let eleventh = await runner.run("save_deposit", input: ["action": "add", "bank": "Made Up Bank 11", "put_in": 1000, "reason": "x"], context: question)
        let id = try XCTUnwrap(held(eleventh), eleventh.content)
        let ask = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(id)])
        XCTAssertEqual(ask, "Add the fixed deposit \"Made Up Bank 11\"? The assistant has already changed 10 records for this question.")
        var count = try await engine.db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(count, 10, "nothing more until Harsh says yes")

        let yes = try await Assistant(engine: engine, model: StandInAssistant([]), tools: SaveTools.all).release(id)
        XCTAssertEqual(yes.status, "done", yes.result ?? "")
        count = try await engine.db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(count, 11)

        // A new question counts afresh.
        let next = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        let r = await runner.run("save_deposit", input: ["action": "add", "bank": "Made Up Bank 12", "put_in": 1000, "reason": "x"], context: next)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        await engine.stop()
    }

    /// Category fixes, watchlist adds, a balance, an edit and settling a Needs you item all count together, and each
    /// held question reads in the app's own words.
    func testEveryToolCountsTogether() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let bank = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "currency": "INR"], label: "made up")
        var spends: [Int] = []
        for i in 1...6 {
            spends.append(try await store.add("transactions", ["account_id": .number(Double(bank)), "date": "2026-11-05",
                                                               "description": .string("UPI/MADE UP SHOP \(i)/\(i)"), "amount": 10, "direction": "out",
                                                               "dedup_key": .string("made-up-count-\(i)")], label: "made up"))
        }
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 5000, "maturity_date": "2027-03-01"], label: "made up")
        let review = try await store.add("review_items", ["entity_table": "fixed_deposits", "entity_id": .number(Double(fd)),
                                                          "message": "Check this: made-up maturity date"], label: "made up")
        let question = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        var r = await runner.run("set_category", input: ["transaction_ids": .array(spends.map { .number(Double($0)) }), "category": "Shopping",
                                                         "reason": "x"], context: question)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        for i in 1...4 {
            r = await runner.run("change_watchlist", input: ["action": "add", "kind": "share", "name": .string("Made Up Share \(i)"), "reason": "x"], context: question)
            XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        }
        XCTAssertEqual(question.tally.records, 10)

        r = await runner.run("settle_needs_you", input: ["review_id": .number(Double(review)), "outcome": "ok", "reason": "x"], context: question)
        XCTAssertNotNil(held(r), "settling counts too: \(r.content)")
        r = await runner.run("save_account_or_balance", input: ["action": "record_balance", "account_id": .number(Double(bank)), "balance": 2500,
                                                               "on": "2026-11-10", "reason": "x"], context: question)
        let balanceAsk = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(try XCTUnwrap(held(r), r.content))])
        XCTAssertTrue(balanceAsk?.hasPrefix("Record ₹2,500 as the balance of the bank account at \"Made Up Bank\" on ") == true, balanceAsk ?? "")
        r = await runner.run("save_deposit", input: ["action": "edit", "id": .number(Double(fd)), "rate": 7, "reason": "x"], context: question)
        let editAsk = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(try XCTUnwrap(held(r), r.content))])
        XCTAssertTrue(editAsk?.hasPrefix("Change the fixed deposit at \"Made Up Bank\"") == true, editAsk ?? "")
        r = await runner.run("change_watchlist", input: ["action": "add", "kind": "share", "name": "Made Up Share 5", "reason": "x"], context: question)
        XCTAssertNotNil(held(r), r.content)
        let rate = try await engine.db.scalarDouble("select rate::float8 from fixed_deposits where id = $1", [.int(fd)])
        XCTAssertNil(rate, "nothing past 10 changed")
        let open = try await engine.db.scalarText("select status from review_items where id = $1", [.int(review)])
        XCTAssertEqual(open, "open")
        await engine.stop()
    }
}
