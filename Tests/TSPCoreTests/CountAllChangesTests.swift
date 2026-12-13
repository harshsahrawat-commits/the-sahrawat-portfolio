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
        _ = try await engine.store!.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        let question = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        for i in 1...10 {
            let r = await runner.run("save_deposit", input: ["action": "add", "bank": .string("Made Up Bank \(i)"), "put_in": 1000, "person": "Me", "reason": "x"], context: question)
            XCTAssertTrue(r.content.contains("\"changed\":true"), "change \(i) goes through: \(r.content)")
        }
        let eleventh = await runner.run("save_deposit", input: ["action": "add", "bank": "Made Up Bank 11", "put_in": 1000, "person": "Me", "reason": "x"], context: question)
        let id = try XCTUnwrap(held(eleventh), eleventh.content)
        let ask = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(id)])
        // Every deposit has an owner (issue #27, option A), so the question names it.
        XCTAssertEqual(ask, "Add the fixed deposit \"Made Up Bank 11\" (put in ₹1,000, for Me)? The assistant has already changed 10 records for this question.")
        var count = try await engine.db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(count, 10, "nothing more until Harsh says yes")

        let yes = try await Assistant(engine: engine, model: StandInAssistant([]), tools: SaveTools.all).release(id)
        XCTAssertEqual(yes.status, "done", yes.result ?? "")
        count = try await engine.db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(count, 11)

        // A new question counts afresh.
        let next = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        let r = await runner.run("save_deposit", input: ["action": "add", "bank": "Made Up Bank 12", "put_in": 1000, "person": "Me", "reason": "x"], context: next)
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
        XCTAssertTrue(editAsk?.contains(": rate to 7%?") == true, "the question says what changes: \(editAsk ?? "")")
        r = await runner.run("change_watchlist", input: ["action": "add", "kind": "share", "name": "Made Up Share 5", "reason": "x"], context: question)
        XCTAssertNotNil(held(r), r.content)
        let watchAsk = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(try XCTUnwrap(held(r)))])
        XCTAssertEqual(watchAsk, "Add \"Made Up Share 5\" to the watchlist (share)? The assistant has already changed 10 records for this question.")
        let rate = try await engine.db.scalarDouble("select rate::float8 from fixed_deposits where id = $1", [.int(fd)])
        XCTAssertNil(rate, "nothing past 10 changed")
        let open = try await engine.db.scalarText("select status from review_items where id = $1", [.int(review)])
        XCTAssertEqual(open, "open")
        await engine.stop()
    }

    /// From the self-check: a balance missing its reason is refused, not held; an item already settled is reported,
    /// not asked about; remembered places and a property's owner count as records; a held category fix says why.
    func testSelfCheckFixes() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let bank = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "currency": "INR"], label: "made up")
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 5000], label: "made up")
        let review = try await store.add("review_items", ["entity_table": "fixed_deposits", "entity_id": .number(Double(fd)),
                                                          "message": "Check this: made up", "status": "ok"], label: "made up")
        let full = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        full.tally.add(10)
        var r = await runner.run("save_account_or_balance", input: ["action": "record_balance", "account_id": .number(Double(bank)), "balance": 100,
                                                                   "on": "2026-11-10"], context: full)
        XCTAssertTrue(r.isError, "no reason: refused, never held: \(r.content)")
        r = await runner.run("settle_needs_you", input: ["review_id": .number(Double(review)), "outcome": "ok", "reason": "x"], context: full)
        XCTAssertTrue(r.isError && r.content.contains("already settled"), r.content)
        let heldCount = try await engine.db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(heldCount, 0)

        // A property with its owner is two records.
        _ = try await store.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        let question = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        r = await runner.run("save_property", input: ["action": "add", "name": "Made Up Flat", "kind": "flat", "owner": "Me", "reason": "x"], context: question)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        XCTAssertEqual(question.tally.records, 2, "the property and its owner")

        // Remembered places count: 3 spends at 3 shops, remembered, is 6 records.
        var spends: [Int] = []
        for (i, shop) in ["ALPHA", "BETA", "GAMMA"].enumerated() {
            spends.append(try await store.add("transactions", ["account_id": .number(Double(bank)), "date": "2026-11-05",
                                                               "description": .string("UPI/MADE UP \(shop) STORE/\(i)"), "amount": 10, "direction": "out",
                                                               "dedup_key": .string("made-up-rule-\(i)")], label: "made up"))
        }
        let fresh = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        r = await runner.run("set_category", input: ["transaction_ids": .array(spends.map { .number(Double($0)) }), "category": "Shopping",
                                                     "remember_similar": true, "reason": "x"], context: fresh)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        XCTAssertEqual(fresh.tally.records, 6, "3 transactions and 3 remembered places")

        // Held because of earlier changes: the question says so.
        let busy = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        busy.tally.add(9)
        r = await runner.run("set_category", input: ["transaction_ids": .array(spends.map { .number(Double($0)) }), "category": "Groceries",
                                                     "reason": "x"], context: busy)
        let ask = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(try XCTUnwrap(held(r), r.content))])
        XCTAssertEqual(ask, "Set 3 transactions to Groceries? The assistant has already changed 9 records for this question.")
        await engine.stop()
    }

    /// From review round 1: the question is in plain words. Stored keys ("stock_us", "half_yearly") read as words, a
    /// US share's money is in dollars, and the owner is named. Every item has an owner (issue #27, option A, Harsh,
    /// 13 December 2026), so an add says whose it is and an owner can't be emptied.
    func testQuestionsAreInPlainWords() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        _ = try await store.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        let full = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        full.tally.add(10)
        func ask(_ tool: String, _ input: JSONValue) async throws -> String {
            let r = await runner.run(tool, input: input, context: full)
            let id = try XCTUnwrap(held(r), r.content)
            return try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(id)]) ?? ""
        }
        let tail = "? The assistant has already changed 10 records for this question."
        var q = try await ask("save_holding", ["action": "add", "name": "Example US Share", "kind": "stock_us", "units": 10, "avg_price": 150,
                                               "total_paid": 1500, "person": "Me", "reason": "x"])
        XCTAssertEqual(q, "Add the holding \"Example US Share\" (US share, units 10, average price $150.00, total paid $1,500.00, in US dollars, for Me)" + tail)
        q = try await ask("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Made Up Bank", "kind": "home", "still_owed": 100000,
                                                  "emi_day": 5, "person": "Me", "reason": "x"])
        XCTAssertEqual(q, "Add the loan \"Made Up Bank\" (home loan, still owed ₹1,00,000, paid on day 5 of the month, for Me)" + tail)
        q = try await ask("save_loan_or_policy", ["what": "policy", "action": "add", "insurer": "Made Up Insurer", "kind": "term",
                                                  "how_often": "half_yearly", "person": "Me", "reason": "x"])
        XCTAssertEqual(q, "Add the insurance policy \"Made Up Insurer\" (term life policy, premium paid every six months, covering Me)" + tail)
        q = try await ask("save_property", ["action": "add", "name": "Made Up Plot", "kind": "plot", "area": 200, "area_unit": "gaj", "owner": "Me", "reason": "x"])
        XCTAssertEqual(q, "Add the property \"Made Up Plot\" (plot, area 200, measured in gaj, owned in full by Me)" + tail)

        // Edits: a US share's price in dollars from the holding itself, and the owner by name; emptying it is refused.
        let us = try await store.add("holdings", ["kind": "stock_us", "name": "Example US Share", "units": 10, "currency": "USD"], label: "made up")
        q = try await ask("save_holding", ["action": "edit", "id": .number(Double(us)), "avg_price": 160, "reason": "x"])
        XCTAssertTrue(q.hasSuffix(": average price to $160.00" + tail), q)
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 5000], label: "made up")
        q = try await ask("save_deposit", ["action": "edit", "id": .number(Double(fd)), "person": "Me", "interest_paid": "cumulative", "reason": "x"])
        XCTAssertTrue(q.hasSuffix(": interest to be paid at the end, owner to Me" + tail), q)
        let emptied = await runner.run("save_deposit", input: ["action": "edit", "id": .number(Double(fd)), "person": .null, "reason": "x"], context: full)
        XCTAssertTrue(emptied.isError && emptied.content.contains("person can't be emptied"), emptied.content)
        for word in ["stock_us", "half_yearly", "emi day", "_"] { XCTAssertFalse(q.contains(word), q) }
        await engine.stop()
    }
}
