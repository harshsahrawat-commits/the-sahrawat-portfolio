import XCTest
@testable import TSPCore

/// Every question the app asks once 10 records have been changed for one question, read in full: adds, edits and
/// emptied fields, for every save tool, the watchlist, balances and Needs you. Plain words only, every field named.
/// Made-up records only.
final class HeldWordingTests: XCTestCase {
    func testEveryHeldQuestionReadsPlainly() async throws {
        let root = URL(fileURLWithPath: "/tmp/tsph-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Made Up One", "label": "Me"], label: "made up")
        let flat = try await store.add("properties", ["name": "Made Up Flat", "kind": "flat", "city": "Made Up City"], label: "made up")
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 5000, "maturity_date": "2027-03-01",
                                                        "person_id": .number(Double(me))], label: "made up")
        let us = try await store.add("holdings", ["kind": "stock_us", "name": "Example US Share", "units": 10, "currency": "USD"], label: "made up")
        let fund = try await store.add("holdings", ["kind": "mutual_fund", "name": "Example Fund", "units": 100, "currency": "INR"], label: "made up")
        let bank = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "currency": "INR"], label: "made up")
        let loan = try await store.add("loans", ["lender": "Made Up Bank", "kind": "car", "outstanding": 200000, "property_id": .number(Double(flat))], label: "made up")
        let policy = try await store.add("insurance_policies", ["insurer": "Made Up Insurer", "kind": "health", "sum_assured": 500000], label: "made up")
        let watch = try await store.add("watchlist", ["kind": "share", "name": "Example Share", "target_price": 100, "person_id": .number(Double(me))], label: "made up")
        let review = try await store.add("review_items", ["entity_table": "fixed_deposits", "entity_id": .number(Double(fd)), "message": "Check this: made up date"], label: "made up")

        let runner = ToolRunner(tools: SaveTools.all + ChangeTools.all)
        let full = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        full.tally.add(10)
        var questions: [String] = []
        func ask(_ tool: String, _ input: [String: JSONValue]) async throws {
            var given = input
            given["reason"] = "Made up reason"
            let r = await runner.run(tool, input: .object(given), context: full)
            let id = try XCTUnwrap(JSONValue.parse(r.content)?["held_id"]?.double.map(Int.init), "\(tool) \(input): \(r.content)")
            questions.append(try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(id)]) ?? "")
        }
        func n(_ v: Int) -> JSONValue { .number(Double(v)) }

        // Every item has an owner (issue #27, option A): an add names one, and an owner is never emptied, so those
        // edits leave the owner as it is.
        // Deposits.
        try await ask("save_deposit", ["action": "add", "bank": "Made Up Bank", "put_in": 100000, "rate": 7.25, "start": "2026-01-01",
                                       "maturity": "2027-01-01", "at_maturity": 107250, "interest_paid": "cumulative", "number": "FD-0001",
                                       "person": "Me", "note": "Made up note"])
        try await ask("save_deposit", ["action": "edit", "id": n(fd), "bank": "Made Up Bank Two", "put_in": 6000, "rate": 7, "start": "2026-02-01",
                                       "maturity": "2027-02-01", "at_maturity": 6500, "interest_paid": "quarterly", "closed": true,
                                       "number": "FD-0002", "person": "Me", "note": "Made up note"])
        try await ask("save_deposit", ["action": "edit", "id": n(fd), "rate": .null, "start": .null, "maturity": .null, "at_maturity": .null,
                                       "interest_paid": .null, "number": .null, "note": .null])
        // Holdings.
        try await ask("save_holding", ["action": "add", "name": "Example US Share", "kind": "stock_us", "symbol": "EXUS", "units": 10,
                                       "avg_price": 150, "total_paid": 1500, "units_as_of": "2026-11-01", "person": "Me"])
        try await ask("save_holding", ["action": "add", "name": "Example Gold Fund", "kind": "mutual_fund", "isin": "INF000000001", "units": 50.5,
                                       "plan": "direct", "metal": "gold", "person": "Me"])
        try await ask("save_holding", ["action": "edit", "id": n(us), "name": "Example US Share Two", "symbol": "EXU2", "units": 12, "avg_price": 160,
                                       "total_paid": 1920, "units_as_of": "2026-11-10"])
        try await ask("save_holding", ["action": "edit", "id": n(fund), "kind": "etf", "currency": "INR", "plan": "regular", "metal": "silver",
                                       "isin": .null, "symbol": .null, "units_as_of": .null])
        // Accounts and balances.
        try await ask("save_account_or_balance", ["action": "add", "bank": "Made Up Bank", "kind": "wallet", "name": "Spending", "number": "0000",
                                                  "person": "Me", "note": "Made up note"])
        try await ask("save_account_or_balance", ["action": "edit", "id": n(bank), "bank": "Made Up Bank Two", "kind": "cash", "name": "Home cash",
                                                  "number": .null, "note": .null])
        try await ask("save_account_or_balance", ["action": "record_balance", "account_id": n(bank), "balance": 2500.5, "on": "2026-11-10"])
        // Loans.
        try await ask("save_loan_or_policy", ["what": "loan", "action": "add", "lender": "Made Up Bank", "kind": "home", "still_owed": 100000,
                                              "as_of": "2026-11-01", "borrowed": 500000, "rate": 8.4, "emi": 4500, "emi_day": 5,
                                              "start": "2020-01-01", "ends": "2035-01-01", "property_id": n(flat), "person": "Me"])
        try await ask("save_loan_or_policy", ["what": "loan", "action": "edit", "id": n(loan), "kind": "home", "emi_day": 5, "start": "2026-01-01",
                                              "property_id": n(flat), "still_owed": 190000, "emi": 5000])
        try await ask("save_loan_or_policy", ["what": "loan", "action": "edit", "id": n(loan), "emi_day": .null, "property_id": .null,
                                              "ends": .null, "rate": .null])
        // Policies.
        try await ask("save_loan_or_policy", ["what": "policy", "action": "add", "insurer": "Made Up Insurer", "kind": "term", "plan": "Made Up Plan",
                                              "cover": 10000000, "premium": 12000, "how_often": "half_yearly", "next_due": "2027-01-15",
                                              "ends": "2050-01-01", "person": "Me"])
        try await ask("save_loan_or_policy", ["what": "policy", "action": "edit", "id": n(policy), "kind": "life", "how_often": "single",
                                              "cash_value": 25000, "person": "Me"])
        try await ask("save_loan_or_policy", ["what": "policy", "action": "edit", "id": n(policy), "next_due": .null, "cash_value": .null,
                                              "plan": .null])
        // Properties.
        try await ask("save_property", ["action": "add", "name": "Made Up Plot", "kind": "plot", "city": "Made Up City", "area": 200,
                                        "area_unit": "gaj", "bought_on": "2015-06-01", "paid": 2000000, "worth": 3500000, "worth_on": "2026-11-01", "owner": "Me"])
        try await ask("save_property", ["action": "add", "name": "Made Up Shop", "kind": "shop", "rent_a_month": 15000, "tenant": "Made Up Tenant",
                                        "property_tax_a_year": 4200, "tax_due": "2026-12-27", "owner": "Me"])
        try await ask("save_property", ["action": "edit", "id": n(flat), "kind": "house", "area_unit": "sqft", "rent_a_month": 18000,
                                        "tenant": "Made Up Tenant Two", "worth": 4000000])
        try await ask("save_property", ["action": "edit", "id": n(flat), "tenant": .null, "rent_a_month": .null, "address": .null, "tax_due": .null])
        // Watchlist.
        try await ask("change_watchlist", ["action": "add", "kind": "property_area", "name": "Made Up Area", "locality": "Made Up Locality",
                                           "city": "Made Up City", "why": "Made up reason to watch", "person": "Me", "buy_at": 5000000])
        try await ask("change_watchlist", ["action": "edit", "id": n(watch), "name": "Example Share Two", "kind": "fund", "code": "INF000000002",
                                           "buy_at": 120, "bought_on": "2026-11-12", "still_watching": false, "person": .null])
        try await ask("change_watchlist", ["action": "edit", "id": n(watch), "code": .null, "why": .null, "buy_at": .null, "still_watching": true])
        // Needs you.
        try await ask("settle_needs_you", ["review_id": n(review), "outcome": "dismissed"])

        print("HELD QUESTIONS:\n" + questions.map { "- " + $0 }.joined(separator: "\n"))
        let broken = [" to to ", " on to ", " for to ", " at to ", " in to ", "cleared", "_", "  ", "\"\"", " empty", "and more", "?\"",
                      "stock", "half", "cumulative", "sqft", "INR", "USD", " instead instead"]
        for q in questions {
            for b in broken { XCTAssertFalse(q.contains(b), "\"\(b)\" in: \(q)") }
            XCTAssertTrue(q.hasSuffix("? The assistant has already changed 10 records for this question."), q)
        }
        XCTAssertEqual(questions.count, 24)
        XCTAssertTrue(questions.contains { $0.contains("(shop, rent ₹15,000 a month, tenant \"Made Up Tenant\", property tax ₹4,200 a year, tax due Sunday 27 December 2026, owned in full by Me)") },
                      "a property added with its owner says who owns it")
        await engine.stop()
    }
}
