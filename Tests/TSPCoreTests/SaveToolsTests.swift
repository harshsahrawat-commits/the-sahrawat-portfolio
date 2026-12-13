import XCTest
@testable import TSPCore

/// The assistant's tools that add and edit records (build step 3, second part). Made-up records only.
final class SaveToolsTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tsps-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    let runner = ToolRunner(tools: SaveTools.all)

    func run(_ name: String, _ input: JSONValue, _ engine: Engine, transcript: [ChatMessage] = []) async -> ToolResult {
        await runner.run(name, input: input, context: AgentContext(engine: engine, today: "2026-11-15", transcript: transcript))
    }

    func id(_ r: ToolResult) -> Int? {
        JSONValue.parse(r.content)?["id"]?.double.map(Int.init)
    }

    /// Deposits, holdings and policies are added and edited as the assistant's changes, with their reason and Undo;
    /// a missing field, a wrong kind or a field of the other form is refused.
    func testAddAndEditRecords() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        _ = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")

        var r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 100000, "rate": 7.1, "maturity": "2027-03-01",
                                           "person": "Me", "reason": "You asked", "not_sure": "the rate"], engine)
        XCTAssertFalse(r.isError, r.content)
        let fd = try XCTUnwrap(id(r))
        var deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.first?.principal, 100000)
        XCTAssertEqual(deposits.first?.rate, 7.1)
        let card = await engine.needsYou().filter { $0.kind == .notSure }
        XCTAssertEqual(card.count, 1, "not sure makes a card")
        r = await run("save_deposit", ["action": "edit", "id": .number(Double(fd)), "closed": true, "reason": "It was paid out"], engine)
        XCTAssertFalse(r.isError, r.content)
        deposits = try await store.fixedDeposits(person: nil)
        XCTAssertTrue(deposits.isEmpty, "a closed deposit leaves the list")
        let latest = try await store.batches(limit: 1)
        let last = try XCTUnwrap(latest.first)
        XCTAssertEqual(last.source, "assistant")
        _ = try await store.undo(batch: last.id)
        deposits = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(deposits.count, 1, "Undo puts it back")

        r = await run("save_holding", ["action": "add", "name": "Example Fund", "kind": "mutual_fund", "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "units are needed")
        r = await run("save_holding", ["action": "add", "name": "Example Fund", "kind": "crypto", "units": 10, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a kind the app doesn't have")
        r = await run("save_holding", ["action": "add", "name": "Example Fund", "kind": "mutual_fund", "units": 10.5, "total_paid": 5000,
                                       "plan": "direct", "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let funds = try await store.holdings(kinds: ["mutual_fund"], person: nil)
        XCTAssertEqual(funds.first?.units, 10.5)

        r = await run("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Test Bank", "still_owed": 500000, "cover": 1, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "cover belongs to a policy")
        XCTAssertTrue(r.content.contains("cover isn't a field of a loan"), r.content)
        r = await run("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Test Bank", "still_owed": 500000, "property_id": 999,
                                              "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "no such property")
        r = await run("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Test Bank", "still_owed": 500000, "emi_day": 5,
                                              "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a loan needs its kind")
        r = await run("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Test Bank", "kind": "home", "still_owed": 500000,
                                              "emi_day": 5, "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        r = await run("save_loan_or_policy", ["what": "policy", "action": "add", "insurer": "Test Insurer", "kind": "health", "cover": 500000,
                                              "how_often": "yearly", "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let loans = try await store.loans(person: nil)
        let policies = try await store.insurance(person: nil)
        XCTAssertEqual(loans.first?.outstanding, 500000)
        XCTAssertEqual(policies.first?.sumAssured, 500000)
        r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": -5, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "no negative amounts")
        await engine.stop()
    }

    /// A property added with one owner is theirs in full; balances on the same date replace each other.
    func testPropertiesAccountsAndBalances() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        var r = await run("save_property", ["action": "add", "name": "Made up flat", "kind": "flat", "city": "Noida", "paid": 4000000,
                                            "owner": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let property = try XCTUnwrap(id(r))
        let mine = try await store.properties().filter { $0.share(for: me) > 0 }
        XCTAssertEqual(mine.map(\.id), [property], "owned by Me in full")
        r = await run("save_property", ["action": "edit", "id": .number(Double(property)), "owner": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "owners change on the Properties page")
        r = await run("save_property", ["action": "edit", "id": .number(Double(property)), "worth": 5000000, "worth_on": "2026-11-01", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let worth = try await store.properties().first?.value
        XCTAssertEqual(worth, 5000000)

        r = await run("save_account_or_balance", ["action": "add", "bank": "Test Bank", "kind": "bank", "name": "Savings", "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let account = try XCTUnwrap(id(r))
        for amount in [1000.0, 1500.0] {
            r = await run("save_account_or_balance", ["action": "record_balance", "account_id": .number(Double(account)), "balance": .number(amount),
                                                      "on": "2026-11-10", "reason": "x"], engine)
            XCTAssertFalse(r.isError, r.content)
        }
        let rows = try await engine.db.scalarInt("select count(*)::int from balances where account_id = $1", [.int(account)])
        XCTAssertEqual(rows, 1, "the same date replaces the balance")
        let amount = try await engine.db.scalarDouble("select amount::float8 from balances where account_id = $1", [.int(account)])
        XCTAssertEqual(amount, 1500)
        r = await run("save_account_or_balance", ["action": "record_balance", "account_id": 999, "balance": 1, "on": "2026-11-10", "reason": "x"], engine)
        XCTAssertTrue(r.isError)
        await engine.stop()
    }

    /// A category fix changes one transaction straight away; one that would change more than 10 waits for Harsh's yes,
    /// then changes them all and remembers the place; a category for the other direction is refused.
    func testSetCategory() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let account = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "currency": "INR"], label: "made up")
        var ids: [Int] = []
        for i in 1...12 {
            ids.append(try await store.add("transactions", ["account_id": .number(Double(account)), "date": "2026-11-05",
                                                            "description": .string("UPI/MADE UP GROCER/\(i)"), "amount": 100, "direction": "out",
                                                            "dedup_key": .string("made-up-\(i)")], label: "made up"))
        }
        var r = await run("set_category", ["transaction_ids": [.number(Double(ids[0]))], "category": "Salary", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "Salary is for money in")
        r = await run("set_category", ["transaction_ids": [.number(Double(ids[0]))], "category": "Groceries", "reason": "You said so"], engine)
        XCTAssertFalse(r.isError, r.content)
        var set = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Groceries'")
        XCTAssertEqual(set, 1)

        let many: [String: JSONValue] = ["transaction_ids": [.number(Double(ids[1]))], "category": "Food", "remember_similar": true, "reason": "x"]
        r = await run("set_category", .object(many), engine)
        XCTAssertTrue(r.content.contains("\"held\":true"), "more than 10 at once waits: \(r.content)")
        XCTAssertTrue(r.content.contains("11 transactions"), r.content)
        set = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Food'")
        XCTAssertEqual(set, 0, "nothing changed yet")
        // A typed confirmation can't change them: the tool has no such field, and a resend is held again.
        r = await run("set_category", .object(many), engine)
        XCTAssertTrue(r.content.contains("\"held\":true"), r.content)
        set = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Food'")
        XCTAssertEqual(set, 0)
        // Harsh's Yes on the app's question carries it out, with no more than the 11 it named.
        let held = try XCTUnwrap(JSONValue.parse(r.content)?["held_id"]?.double.map(Int.init))
        let yes = try await Assistant(engine: engine, model: StandInAssistant([]), tools: SaveTools.all).release(held)
        r = ToolResult(content: yes.result ?? "", isError: yes.status != "done")
        XCTAssertFalse(r.isError, r.content)
        set = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Food'")
        XCTAssertEqual(set, 11, "the similar ones, but not the one already fixed at Harsh's word")
        let rules = try await engine.db.scalarInt("select count(*)::int from category_rules")
        XCTAssertEqual(rules, 1, "remembered for the place")

        // If more match by the time of the Yes than the question named, nothing changes and the card says it couldn't.
        for i in 13...15 {
            ids.append(try await store.add("transactions", ["account_id": .number(Double(account)), "date": "2026-11-06",
                                                            "description": .string("UPI/MADE UP CAFE/\(i)"), "amount": 50, "direction": "out",
                                                            "dedup_key": .string("made-up-cafe-\(i)")], label: "made up"))
        }
        for i in 1...9 {
            ids.append(try await store.add("transactions", ["account_id": .number(Double(account)), "date": "2026-11-07",
                                                            "description": .string("UPI/MADE UP CAFE/x\(i)"), "amount": 50, "direction": "out",
                                                            "dedup_key": .string("made-up-cafe-x\(i)")], label: "made up"))
        }
        let cafe: [String: JSONValue] = ["transaction_ids": [.number(Double(ids[12]))], "category": "Food", "remember_similar": true, "reason": "x"]
        let asked = await run("set_category", .object(cafe), engine)
        let cafeHeld = try XCTUnwrap(JSONValue.parse(asked.content)?["held_id"]?.double.map(Int.init))
        _ = try await store.add("transactions", ["account_id": .number(Double(account)), "date": "2026-11-08",
                                                 "description": "UPI/MADE UP CAFE/late", "amount": 50, "direction": "out",
                                                 "dedup_key": "made-up-cafe-late"], label: "made up")
        let late = try await Assistant(engine: engine, model: StandInAssistant([]), tools: SaveTools.all).release(cafeHeld)
        XCTAssertEqual(late.status, "failed", "13 match now, but Harsh was asked about 12")
        let cafeFood = try await engine.db.scalarInt("select count(*)::int from transactions where description like 'UPI/MADE UP CAFE/%' and category = 'Food'")
        XCTAssertEqual(cafeFood, 0)
        let foodBatch = try await engine.db.scalarInt("select batch_id::int from held_changes where id = $1", [.int(held)])
        _ = try await store.undo(batch: try XCTUnwrap(foodBatch))
        set = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Food'")
        XCTAssertEqual(set, 0, "one Undo puts them all back")
        await engine.stop()
    }

    /// From the second self-check: a US share is in dollars unless said otherwise, a misnamed field is refused rather
    /// than dropped, a statement account can't be changed by hand, a value that must stay can't be emptied, a place seen
    /// both ways is remembered both ways, and a big category change split into small steps is still asked about.
    func testDetailsFromTheSecondSelfCheck() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let store = engine.store!
        var r = await run("save_holding", ["action": "add", "name": "Example US Corp", "kind": "stock_us", "symbol": "EXUS", "units": 10,
                                           "avg_price": 150, "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let us = try await store.holdings(kinds: ["stock_us"], person: nil)
        XCTAssertEqual(us.first?.currency, "USD")

        r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 1000, "maturity_amount": 1100, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a misnamed field is refused, not dropped")
        XCTAssertTrue(r.content.contains("maturity_amount isn't a field"), r.content)
        r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 1000, "person": "Me", "reason": "x"], engine)
        let fd = try XCTUnwrap(id(r))
        r = await run("save_deposit", ["action": "edit", "id": .number(Double(fd)), "closed": .null, "reason": "x"], engine)
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.content.contains("can't be emptied"), r.content)

        let card = try await store.add("accounts", ["kind": "card", "institution": "Test Card", "currency": "INR"], label: "made up")
        r = await run("save_account_or_balance", ["action": "edit", "id": .number(Double(card)), "kind": "bank", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a card account isn't turned into a bank account")
        r = await run("save_account_or_balance", ["action": "record_balance", "account_id": .number(Double(card)), "balance": 100, "on": "2026-11-10",
                                                  "reason": "x"], engine)
        XCTAssertTrue(r.isError, "nor given a balance by hand")

        // Both ways: one place paid and paid back.
        let bank = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "currency": "INR"], label: "made up")
        var both: [Int] = []
        for (i, way) in ["in", "out"].enumerated() {
            both.append(try await store.add("transactions", ["account_id": .number(Double(bank)), "date": "2026-11-05", "description": "UPI/MADE UP FRIEND",
                                                             "amount": 100, "direction": .string(way), "dedup_key": .string("made-up-both-\(i)")], label: "made up"))
        }
        r = await run("set_category", ["transaction_ids": .array(both.map { .number(Double($0)) }), "category": "Gifts and family",
                                       "remember_similar": true, "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        let direction = try await engine.db.scalarText("select coalesce(direction, 'both') from category_rules")
        XCTAssertEqual(direction, "both")

        // Twelve spends sent as two steps of six in one question: the second step is asked about.
        var spends: [Int] = []
        for i in 1...12 {
            spends.append(try await store.add("transactions", ["account_id": .number(Double(bank)), "date": "2026-11-06",
                                                               "description": .string("UPI/MADE UP SHOP \(i)/\(i)"), "amount": 10, "direction": "out",
                                                               "dedup_key": .string("made-up-split-\(i)")], label: "made up"))
        }
        let tally = ChangeTally()
        let ctx = AgentContext(engine: engine, today: "2026-11-15", tally: tally)
        let first = await runner.run("set_category", input: ["transaction_ids": .array(spends.prefix(6).map { .number(Double($0)) }), "category": "Shopping",
                                                      "reason": "x"], context: ctx)
        XCTAssertFalse(first.content.contains("\"held\":true"), first.content)
        let second = await runner.run("set_category", input: ["transaction_ids": .array(spends.suffix(6).map { .number(Double($0)) }), "category": "Shopping",
                                                       "reason": "x"], context: ctx)
        XCTAssertTrue(second.content.contains("\"held\":true"), "the second step of a split change is asked about: \(second.content)")
        await engine.stop()
    }

    /// The list Claude is given: marked as changing, a reason always asked for, and inside Anthropic's limits on strict
    /// tools, which count every optional field of every strict tool in a request against 24. Only the tools with almost
    /// no optional fields are strict; the app checks every field of every tool itself.
    func testDefinitions() {
        XCTAssertEqual(SaveTools.all.count, 6)
        for t in SaveTools.all {
            XCTAssertTrue(t.changes, t.name)
            XCTAssertEqual(t.inputSchema["additionalProperties"], false, t.name)
            XCTAssertTrue(t.inputSchema["required"]?.array?.contains("reason") == true, t.name)
        }
        let tools = ReadTools.all + ChangeTools.all + SaveTools.all
        let strict = tools.filter(\.strict)
        let optional = strict.map { ($0.inputSchema["properties"]?.object?.count ?? 0) - ($0.inputSchema["required"]?.array?.count ?? 0) }.reduce(0, +)
        XCTAssertLessThanOrEqual(strict.count, 15, "room for the memory plan's tools under the limit of 20")
        XCTAssertLessThanOrEqual(optional, 8, "most of the 24 optional strict fields left for the memory plan")
        XCTAssertEqual(Set(tools.map(\.name)).count, 19, "no name twice")
    }

    /// From the first review: a Yes on a change held because of earlier changes in the same question changes no more
    /// than the number its question named, even when more match by then.
    func testYesKeepsTheCountItsQuestionNamed() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let account = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "currency": "INR"], label: "made up")
        func spend(_ text: String, _ key: String) async throws -> Int {
            try await store.add("transactions", ["account_id": .number(Double(account)), "date": "2026-11-05", "description": .string(text),
                                                 "amount": 10, "direction": "out", "dedup_key": .string(key)], label: "made up")
        }
        let ctx = AgentContext(engine: engine, today: "2026-11-15", tally: ChangeTally())
        for i in 1...6 {
            let one = try await spend("UPI/MADE UP GROCER \(i)/\(i)", "made-up-grocer-\(i)")
            let r = await runner.run("set_category", input: ["transaction_ids": [.number(Double(one))], "category": "Groceries", "reason": "x"], context: ctx)
            XCTAssertFalse(r.content.contains("\"held\":true"), r.content)
        }
        var cafes: [Int] = []
        for i in 1...6 { cafes.append(try await spend("UPI/MADE UP CAFE/\(i)", "made-up-cafe-\(i)")) }
        let asked = await runner.run("set_category", input: ["transaction_ids": [.number(Double(cafes[0]))], "category": "Food",
                                                             "remember_similar": true, "reason": "x"], context: ctx)
        XCTAssertTrue(asked.content.contains("Set 6 transactions"), "held because six were already changed: \(asked.content)")
        let held = try XCTUnwrap(JSONValue.parse(asked.content)?["held_id"]?.double.map(Int.init))
        for i in 7...9 { _ = try await spend("UPI/MADE UP CAFE/\(i)", "made-up-cafe-\(i)") }
        let yes = try await Assistant(engine: engine, model: StandInAssistant([]), tools: SaveTools.all).release(held)
        XCTAssertEqual(yes.status, "failed", "9 match now, but Harsh was asked about 6")
        let food = try await engine.db.scalarInt("select count(*)::int from transactions where category = 'Food'")
        XCTAssertEqual(food, 0)
        await engine.stop()
    }

    /// From the first review: a huge number where an id or an amount goes is refused, and a huge figure already stored
    /// (as a misread statement could leave) still reads as words in a question, instead of stopping the app.
    func testHugeNumbersAreRefusedNotCrashing() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let store = engine.store!
        var r = await run("save_account_or_balance", ["action": "edit", "id": 1e20, "institution": "X", "reason": "x"], engine)
        XCTAssertTrue(r.isError, r.content)
        r = await run("save_account_or_balance", ["action": "record_balance", "account_id": 1e20, "balance": 100, "on": "2026-11-10", "reason": "x"], engine)
        XCTAssertTrue(r.isError, r.content)
        r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 1e20, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "an amount past any real one is refused: \(r.content)")
        r = await run("save_holding", ["action": "add", "name": "Example Fund", "kind": "mutual_fund", "units": 1e20, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, r.content)
        let bank = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "currency": "INR"], label: "made up")
        r = await run("save_account_or_balance", ["action": "record_balance", "account_id": .number(Double(bank)), "balance": 1e20, "on": "2026-11-10",
                                                  "reason": "x"], engine)
        XCTAssertTrue(r.isError, r.content)
        let fund = try await store.add("holdings", ["kind": "mutual_fund", "name": "Example Fund", "units": 1e20, "currency": "INR"], label: "made up")
        let ask = await ToolRunner(tools: ChangeTools.all).run("delete_record", input: ["kind": "holding", "id": .number(Double(fund)), "reason": "x"],
                                                               context: AgentContext(engine: engine, today: "2026-11-15"))
        XCTAssertTrue(ask.content.contains("\"held\":true"), ask.content)
        await engine.stop()
    }

    /// From the second review: a mistyped year, a rate past 100 or a huge price is refused; and a record with absurd
    /// figures already stored (as a misread statement could leave) still lets the app open: every figure Home works
    /// out from it is shown, never turned into a whole number that stops the app.
    func testAbsurdRecordsCannotStopTheApp() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let store = engine.store!
        var r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 1000, "start": "0202-05-01", "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a mistyped year is refused: \(r.content)")
        r = await run("save_deposit", ["action": "add", "bank": "Test Bank", "put_in": 1000, "rate": 150, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a rate past 100 is refused: \(r.content)")
        r = await run("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Test Bank", "kind": "home", "still_owed": 100,
                                              "as_of": "2999-01-01", "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, r.content)
        let watch = await ToolRunner(tools: ChangeTools.all).run("change_watchlist", input: ["action": "add", "kind": "share", "name": "Example Share",
                                                                                            "buy_at": 1e20, "reason": "x"],
                                                                 context: AgentContext(engine: engine, today: "2026-11-15"))
        XCTAssertTrue(watch.isError, "a huge price is refused: \(watch.content)")

        // Absurd figures stored directly, past anything a whole number holds once worked out.
        _ = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1e12, "rate": 100, "start_date": "0202-05-01"], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share", "units": 1e12, "avg_cost": 1e12, "invested": 1e24,
                                             "last_price": 1e12, "currency": "INR"], label: "made up")
        _ = try await store.add("loans", ["lender": "Test Bank", "kind": "home", "principal": 1, "outstanding": 1e30], label: "made up")
        let snap = try await Portfolio.snapshot(store: store, prices: engine.prices, person: nil)
        for figure in [snap.net, snap.assets, snap.loans] + snap.lines.map(\.value) + snap.lines.compactMap(\.gain) {
            for text in [Money.full(figure), Money.full(figure, paise: true), Money.short(figure)] {
                XCTAssertTrue(text.hasPrefix("₹") || text.hasPrefix("-₹"), text)
            }
            _ = Money.whole(figure / max(snap.assets, 1) * 100)
        }
        XCTAssertEqual(Money.full(1e20), "₹10,00,00,00,00,00,00,00,00,000")
        XCTAssertEqual(Money.whole(1e60), 1_000_000_000_000_000)
        XCTAssertEqual(Money.whole(-.infinity), 0)
        XCTAssertEqual(Money.whole(-12.6), -13)
        XCTAssertEqual(Money.full(1234.5, paise: true), "₹1,234.50", "ordinary figures are shown as before")
        await engine.stop()
    }

    /// From the self-check: no negative units, an edit can empty a field but not a needed one, a policy takes its own
    /// kinds, and recording a balance refuses account fields rather than dropping them.
    func testDetailsFromTheSelfCheck() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        var r = await run("save_holding", ["action": "add", "name": "Example Share", "kind": "stock_in", "units": -10, "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "no negative units")
        r = await run("save_property", ["action": "add", "name": "Made up flat", "kind": "flat", "tenant": "Made up tenant", "owner": "Me", "reason": "x"], engine)
        let flat = try XCTUnwrap(id(r))
        r = await run("save_property", ["action": "edit", "id": .number(Double(flat)), "tenant": .null, "reason": "The tenant left"], engine)
        XCTAssertFalse(r.isError, r.content)
        let tenant = try await engine.db.scalarText("select tenant from properties where id = $1", [.int(flat)])
        XCTAssertNil(tenant)
        r = await run("save_property", ["action": "edit", "id": .number(Double(flat)), "name": "", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a needed field can't be emptied")
        r = await run("save_loan_or_policy", ["what": "policy", "action": "add", "insurer": "Test Insurer", "kind": "term", "person": "Me", "reason": "x"], engine)
        XCTAssertFalse(r.isError, r.content)
        r = await run("save_loan_or_policy", ["what": "policy", "action": "add", "insurer": "Test Insurer", "kind": "car", "person": "Me", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "car is a loan kind")
        r = await run("save_account_or_balance", ["action": "add", "bank": "Test Bank", "kind": "bank", "person": "Me", "reason": "x"], engine)
        let account = try XCTUnwrap(id(r))
        r = await run("save_account_or_balance", ["action": "record_balance", "account_id": .number(Double(account)), "balance": 10, "on": "2026-11-10",
                                                  "name": "Renamed", "reason": "x"], engine)
        XCTAssertTrue(r.isError, "a rename isn't dropped in silence")
        await engine.stop()
    }
}
