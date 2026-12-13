import XCTest
@testable import TSPCore

/// The assistant's nine read tools (build step 2). Every figure must be the app's own: the same sums the screens show,
/// for everyone and for one person. Made-up data only: the Sample family, and a few made-up records.
final class AgentReadToolsTests: XCTestCase {
    func decode(_ r: ToolResult, file: StaticString = #filePath, line: UInt = #line) throws -> [String: JSONValue] {
        XCTAssertFalse(r.isError, r.content, file: file, line: line)
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: Data(r.content.utf8)) else {
            XCTFail("not an object", file: file, line: line); return [:]
        }
        return o
    }

    func num(_ v: JSONValue?) -> Double? { if case .number(let n) = v { return n }; return nil }
    func arr(_ v: JSONValue?) -> [JSONValue] { if case .array(let a) = v { return a }; return [] }
    func near(_ a: Double?, _ b: Double, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("missing figure", file: file, line: line) }
        XCTAssertEqual(a, (b * 100).rounded() / 100, accuracy: 0.011, file: file, line: line)
    }

    /// On the Sample family, each tool gives the screens' own figures, for everyone and for one person.
    func testEveryToolMatchesTheScreensOnTheSampleFamily() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspa-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true))
        let engine = SampleHousehold.engine(paths: paths)
        try await engine.start()
        defer { Task { await engine.stop(); try? SampleHousehold.remove(paths) } }
        _ = try await SampleHousehold.load(into: engine)
        let store = engine.store!
        let ctx = AgentContext(engine: engine)
        let runner = ToolRunner(tools: ReadTools.all)
        let people = try await store.people()
        let me = try XCTUnwrap(people.first { $0.label == "Me" })
        let fx = await engine.prices.latestFX()?.rate

        // Overview: everyone, each person, and one person.
        let snap = try await Portfolio.snapshot(store: store, prices: engine.prices, person: nil)
        var o = try decode(await runner.run("overview", input: [:], context: ctx))
        near(num(o["owns"]), snap.assets)
        near(num(o["owes"]), snap.loans)
        near(num(o["net_worth"]), snap.net)
        XCTAssertEqual(arr(o["by_kind"]).count, snap.lines.count)
        XCTAssertEqual(arr(o["by_person"]).count, people.count)
        let mine = try await Portfolio.snapshot(store: store, prices: engine.prices, person: me.id)
        o = try decode(await runner.run("overview", input: ["person": "me"], context: ctx))
        near(num(o["net_worth"]), mine.net)
        XCTAssertNil(o["by_person"])

        // Holdings: the Stocks page's own sums.
        let stocks = try await store.holdings(kinds: ["stock_in", "gold_bond", "bond"], person: nil)
        o = try decode(await runner.run("find_holdings", input: ["kind": "indian_stocks"], context: ctx))
        near(num(o["worth_in_rupees"]), Portfolio.sums(stocks, fx: fx).worth)
        XCTAssertEqual(num(o["count"]), Double(stocks.count))
        let us = try await store.holdings(kinds: ["stock_us"], person: me.id)
        o = try decode(await runner.run("find_holdings", input: ["kind": "us_stocks", "person": "Me"], context: ctx))
        near(num(o["worth_in_rupees"]), Portfolio.sums(us, fx: fx).worth)

        // Spending: the Spending page's month split and trend.
        let month = String(Dates.today().prefix(7))
        let cats = try await store.categoryTotals(direction: "out", month: month, person: nil)
        o = try decode(await runner.run("spending_by_category", input: ["month": .string(month)], context: ctx))
        near(num(o["month_total"]), cats.map(\.total).reduce(0, +))
        XCTAssertEqual(arr(o["categories"]).count, cats.count)
        let trend = try await store.monthlyTotals(direction: "out", months: 6, person: nil)
        XCTAssertEqual(arr(o["recent_months"]).count, trend.count)

        // Transactions over this month: the same money out as the month's categories (transfers left out).
        let first = month + "-01"
        o = try decode(await runner.run("find_transactions", input: ["from": .string(first), "to": .string(Dates.today()), "direction": "out"], context: ctx))
        near(num(o["money_out"]), cats.map(\.total).reduce(0, +))
        XCTAssertLessThanOrEqual(arr(o["transactions"]).count, 50)

        // Records: the pages' own lists.
        let deposits = try await store.fixedDeposits(person: nil)
        o = try decode(await runner.run("find_records", input: ["kind": "deposits"], context: ctx))
        XCTAssertEqual(num(o["count"]), Double(deposits.count))
        let loans = try await store.loans(person: nil)
        o = try decode(await runner.run("find_records", input: ["kind": "loans"], context: ctx))
        XCTAssertEqual(num(o["count"]), Double(loans.count))
        let coming = ComingUp.items(today: Dates.today(), deposits: deposits, policies: try await store.insurance(person: nil), loans: loans,
                                    unreadLoans: Set(try await store.openReviews().filter { $0.entityTable == "loans" }.compactMap(\.entityId)),
                                    properties: try await store.properties(), person: nil)
        o = try decode(await runner.run("find_records", input: ["kind": "coming_up"], context: ctx))
        XCTAssertEqual(num(o["count"]), Double(coming.count))
        o = try decode(await runner.run("find_records", input: ["kind": "properties", "person": "Me"], context: ctx))
        let myProps = try await store.properties().filter { $0.share(for: me.id) > 0 }
        XCTAssertEqual(num(o["count"]), Double(myProps.count))
        for kind in ReadTools.recordKinds { _ = try decode(await runner.run("find_records", input: ["kind": .string(kind)], context: ctx)) }

        // History, recent changes, news, calculator.
        _ = try decode(await runner.run("history", input: ["what": "net_worth"], context: ctx))
        o = try decode(await runner.run("recent_changes", input: ["limit": 5], context: ctx))
        XCTAssertLessThanOrEqual(arr(o["changes"]).count, 5)
        XCTAssertGreaterThan(arr(o["changes"]).count, 0)
        o = try decode(await runner.run("news", input: [:], context: ctx))
        XCTAssertEqual(arr(o["items"]).count, 0)
        await engine.stop()
    }

    func testTheCalculatorDoesSumsOnly() throws {
        XCTAssertEqual(try Calculator.evaluate("1,50,000 + 2.5 * 4"), 150_010)
        XCTAssertEqual(try Calculator.evaluate("(1 + 2) * 3"), 9)
        XCTAssertEqual(try Calculator.evaluate("2^3^2"), 512)               // power reads right to left
        XCTAssertEqual(try Calculator.evaluate("-2^2"), 4)                   // minus binds to the number
        XCTAssertEqual(try Calculator.evaluate("₹300000 * 0.071"), 21_300, accuracy: 0.0001)
        XCTAssertThrowsError(try Calculator.evaluate("1 / 0"))
        XCTAssertThrowsError(try Calculator.evaluate("2 + "))
        XCTAssertThrowsError(try Calculator.evaluate("(2 + 3"))
        XCTAssertThrowsError(try Calculator.evaluate("system(\"rm\")"))
        // A long chain of signs or powers once recursed deep enough to crash: now it's refused.
        XCTAssertThrowsError(try Calculator.evaluate(String(repeating: "-", count: 400) + "1"))
        XCTAssertThrowsError(try Calculator.evaluate(Array(repeating: "2", count: 200).joined(separator: "^")))
        XCTAssertThrowsError(try Calculator.evaluate(String(repeating: "1+", count: 300) + "1"))
        XCTAssertEqual(try Calculator.evaluate("--5"), 5)
    }

    /// A wrong request becomes a plain error Claude can correct: an unknown tool, a person who isn't in the family,
    /// a word that isn't allowed, a date it can't read.
    func testWrongRequestsAreRefusedPlainly() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        let runner = ToolRunner(tools: ReadTools.all)

        var r = await runner.run("delete_everything", input: [:], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("overview", input: ["person": "Uncle Bob"], context: ctx)
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.content.contains("No one called Uncle Bob"), r.content)
        r = await runner.run("find_records", input: ["kind": "passwords"], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("find_records", input: [:], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("find_transactions", input: ["from": "last tuesday"], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("find_transactions", input: ["from": "2026-11-10", "to": "2026-11-01"], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("find_holdings", input: ["limit": 5000], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("find_holdings", input: ["limit": .number(1e19)], context: ctx)   // once crashed the conversion
        XCTAssertTrue(r.isError)
        r = await runner.run("recent_changes", input: ["limit": .number(-1e300)], context: ctx)
        XCTAssertTrue(r.isError)
        r = await runner.run("spending_by_category", input: ["month": "October"], context: ctx)
        XCTAssertTrue(r.isError)
        await engine.stop()
    }

    /// Made-up records: a person's figures are theirs alone, and the transaction totals leave transfers out.
    func testFiguresForOnePersonAndTransfersLeftOut() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let a = try await store.add("people", ["name": "Test Person A", "label": "Me", "sort": 1], label: "made up")
        let b = try await store.add("people", ["name": "Test Person B", "label": "Mother", "sort": 2], label: "made up")
        _ = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "person_id": .number(Double(a)), "maturity_date": "2027-01-01"], label: "made up")
        _ = try await store.add("fixed_deposits", ["bank": "Other Bank", "principal": 2000, "person_id": .number(Double(b)), "maturity_date": "2027-01-01"], label: "made up")
        let acct = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "person_id": .number(Double(a)), "currency": "INR"], label: "made up")
        for (amount, direction, transfer, text) in [(500.0, "out", false, "Made up grocer"), (300.0, "out", true, "To own account"), (900.0, "in", false, "Made up salary")] {
            _ = try await store.add("transactions", ["account_id": .number(Double(acct)), "date": "2026-11-05", "description": .string(text),
                                                     "amount": .number(amount), "direction": .string(direction), "is_transfer": .bool(transfer),
                                                     "dedup_key": .string("made-up-\(text)")], label: "made up")
        }
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        let runner = ToolRunner(tools: ReadTools.all)

        var o = try decode(await runner.run("find_records", input: ["kind": "deposits", "person": "Mother"], context: ctx))
        XCTAssertEqual(num(o["count"]), 1)
        o = try decode(await runner.run("find_records", input: ["kind": "deposits"], context: ctx))
        XCTAssertEqual(num(o["count"]), 2)

        o = try decode(await runner.run("find_transactions", input: ["from": "2026-11-01", "to": "2026-11-30"], context: ctx))
        XCTAssertEqual(num(o["count"]), 3)
        XCTAssertEqual(num(o["money_out"]), 500, "the transfer to an own account is left out")
        XCTAssertEqual(num(o["money_in"]), 900)
        XCTAssertEqual(num(o["transfers_left_out_of_totals"]), 1)
        o = try decode(await runner.run("find_transactions", input: ["words": "grocer"], context: ctx))
        XCTAssertEqual(num(o["count"]), 1)
        o = try decode(await runner.run("find_transactions", input: ["person": "Mother"], context: ctx))
        XCTAssertEqual(num(o["count"]), 0)
        await engine.stop()
    }

    /// Fixes from the self-check, each on made-up records: a US holding's price history by the key prices are saved
    /// under; rates kept exact; a gold piece with no worth says so; words matched as plain text; no email address in
    /// Needs you; an answer that can't be written is an error, not an empty answer.
    func testDetailsFromTheSelfCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        let runner = ToolRunner(tools: ReadTools.all)

        _ = try await store.add("holdings", ["kind": "stock_us", "name": "Example US Corp", "symbol": "EXUS", "isin": "US0000000001",
                                             "units": 2, "currency": "USD"], label: "made up")
        try await store.db.execute("insert into prices(key, date, price, currency, source) values ('US0000000001', '2026-11-10', 123.4567, 'USD', 'test')")
        var o = try decode(await runner.run("history", input: ["what": "price", "holding": "EXUS"], context: ctx))
        XCTAssertEqual(arr(o["points"]).count, 1, "prices are saved under the ISIN when there is one")

        _ = try await store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "rate": 7.125, "maturity_date": "2027-01-01"], label: "made up")
        o = try decode(await runner.run("find_records", input: ["kind": "deposits"], context: ctx))
        guard case .object(let fd) = arr(o["items"]).first else { return XCTFail("no deposit") }
        XCTAssertEqual(num(fd["rate"]), 7.125)

        _ = try await store.add("metals", ["metal": "gold", "form": "coin", "description": "Made up coin", "cost": 60000], label: "made up")
        o = try decode(await runner.run("find_records", input: ["kind": "gold"], context: ctx))
        guard case .object(let coin) = arr(o["items"]).first else { return XCTFail("no coin") }
        XCTAssertEqual(num(coin["worth"]), 60000, "a piece with no worth entered counts at what was paid, as on the page")
        XCTAssertEqual(num(coin["paid"]), 60000)
        XCTAssertEqual(coin["worth_known"], .bool(false))

        let acct = try await store.add("accounts", ["kind": "bank", "institution": "Test Bank", "currency": "INR"], label: "made up")
        for (i, text) in ["Paid 50% advance", "Paid 500 to shop", "AXB charge"].enumerated() {
            _ = try await store.add("transactions", ["account_id": .number(Double(acct)), "date": "2026-11-05", "description": .string(text),
                                                     "amount": 10, "direction": "out", "dedup_key": .string("made-up-\(i)")], label: "made up")
        }
        o = try decode(await runner.run("find_transactions", input: ["words": "50%"], context: ctx))
        XCTAssertEqual(num(o["count"]), 1, "% is a character, not a wildcard")
        o = try decode(await runner.run("find_transactions", input: ["words": "A_B"], context: ctx))
        XCTAssertEqual(num(o["count"]), 0)

        _ = try await store.add("mailboxes", ["provider": "gmail", "address": "made.up@example.com", "secret_account": "made-up", "status": "choose"], label: "made up")
        let needs = await runner.run("find_records", input: ["kind": "needs_you"], context: ctx)
        XCTAssertFalse(needs.content.contains("made.up@example.com"), "an email address stays on the Mac")
        XCTAssertTrue(needs.content.contains("Pick money senders"))

        // A property with no worth entered counts at what was paid, as on the Properties page and in the overview, so
        // the items add up to the screen's figure (review of #43).
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let other = try await store.add("people", ["name": "Other Person", "label": "Mother", "sort": 2], label: "made up")
        let flat = try await store.add("properties", ["name": "Made up flat", "kind": "flat", "cost": 4000000, "tenant": "Made-up Tenant"], label: "made up")
        for (person, share) in [(me, 50.0), (other, 50.0)] {
            try await store.db.execute("insert into property_owners(property_id, person_id, share) values ($1, $2, $3)",
                                       [.int(flat), .int(person), .double(share)])
        }
        o = try decode(await runner.run("find_records", input: ["kind": "properties", "person": "Me"], context: ctx))
        guard case .object(let home) = arr(o["items"]).first else { return XCTFail("no property") }
        // The tenant isn't given to the assistant, and it is told so, so that it never says there is none.
        XCTAssertNil(home["tenant"])
        XCTAssertTrue(o["note"]?.string?.contains("tenant, address and note are kept in the app but left out here: never say there is none") ?? false, "\(o)")
        XCTAssertEqual(num(home["worth"]), 2000000, "Me's half of what was paid")
        XCTAssertEqual(home["worth_known"], .bool(false))
        let pageWorth = try await store.properties().map { ($0.value ?? $0.cost ?? 0) * $0.share(for: me) }.reduce(0, +)
        XCTAssertEqual(num(home["worth"]), pageWorth)

        // Needs you is the family's list, not split by person: asked for one person, it says it is everyone's.
        o = try decode(await runner.run("find_records", input: ["kind": "needs_you", "person": "Mother"], context: ctx))
        XCTAssertEqual(o["for"], .string("Everyone"), "never say these are one person's items")

        let broken = AgentTool(name: "broken", description: "x", inputSchema: ToolSchema.object([:])) { _, _ in ["value": .number(.nan)] }
        let r = await ToolRunner(tools: [broken]).run("broken", input: [:], context: ctx)
        XCTAssertTrue(r.isError, "an answer that can't be written is an error, never an empty answer")
        await engine.stop()
    }

    /// The watchlist answer is the Watchlist page's own list: a person's items and the family's, still watched first.
    func testTheWatchlistAnswer() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let mother = try await store.add("people", ["name": "Other Person", "label": "Mother", "sort": 2], label: "made up")
        _ = try await store.add("watchlist", ["kind": "share", "name": "Example Share", "code": "EXMPL.NS", "target_price": 1450.5,
                                              "person_id": .number(Double(me))], label: "made up")
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Flat near work", "locality": "Sector 150", "city": "Noida",
                                              "bought_on": "2026-11-01"], label: "made up")
        _ = try await store.add("watchlist", ["kind": "fund", "name": "Mother's fund", "person_id": .number(Double(mother))], label: "made up")
        let runner = ToolRunner(tools: ReadTools.all)
        let ctx = AgentContext(engine: engine, today: "2026-11-15")
        let o = try decode(await runner.run("find_records", input: ["kind": "watchlist", "person": "Me"], context: ctx))
        let items = arr(o["items"])
        XCTAssertEqual(items.map { $0["name"] }, ["Example Share", "Flat near work"], "Me's item and the family's, still watched first")
        XCTAssertEqual(num(items[0]["buy_at"]), 1450.5)
        XCTAssertEqual(items[0]["still_watching"], .bool(true))
        XCTAssertEqual(items[1]["still_watching"], .bool(false))
        XCTAssertEqual(items[1]["for"], "the family")
        XCTAssertEqual(items[1]["kind"], "Property area")
        let everyone = try decode(await runner.run("find_records", input: ["kind": "watchlist"], context: ctx))
        XCTAssertEqual(num(everyone["count"]), 3)
        await engine.stop()
    }

    /// The list Claude is given: unique names, an object schema for each that allows nothing extra.
    func testToolDefinitions() {
        let names = ReadTools.all.map(\.name)
        XCTAssertEqual(names.count, 9)
        XCTAssertEqual(Set(names).count, names.count)
        for t in ReadTools.all {
            guard case .object(let schema) = t.inputSchema else { return XCTFail(t.name) }
            XCTAssertEqual(schema["type"], "object", t.name)
            XCTAssertEqual(schema["additionalProperties"], .bool(false), t.name)
            XCTAssertFalse(t.description.isEmpty, t.name)
            guard case .object(let d) = t.definition else { return XCTFail(t.name) }
            XCTAssertEqual(d["name"], .string(t.name))
            XCTAssertNil(d["strict"], "read tools aren't strict")
        }
    }
}
