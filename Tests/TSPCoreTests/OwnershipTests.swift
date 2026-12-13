import XCTest
@testable import TSPCore

/// Every item has an owner (issue #27; Harsh, 13 December 2026, option A: when an item is added TSP asks whose it is, a
/// shared one is split between its owners, and any item without an owner waits in Needs you as "Who owns this?" until
/// Harsh answers). Made-up people, banks and amounts only.
final class OwnershipTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var me = 0, mother = 0, sister = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        me = try await store.add("people", ["name": "Made Up One", "label": "Me", "sort": 0], label: "made up")
        mother = try await store.add("people", ["name": "Made Up Two", "label": "Mother", "sort": 1], label: "made up")
        sister = try await store.add("people", ["name": "Made Up Three", "label": "Sister", "sort": 2], label: "made up")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func count(_ table: String) async throws -> Int {
        try await engine.db.scalarInt("select count(*)::int from \(table)") ?? -1
    }

    func ownerCards() async -> [NeedsYou] { await engine.needsYou().filter { $0.kind == .owner } }

    /// The error a piece of work throws, or nil when it doesn't throw.
    func failure(_ work: () async throws -> Void) async -> Error? {
        do { try await work(); return nil } catch { return error }
    }

    func owner(_ table: String, _ id: Int) async throws -> Int? {
        try await engine.db.scalarInt("select person_id from \(table) where id = $1", [.int(id)])
    }

    /// Check 1: "An item typed in by hand with no owner isn't saved, and says to choose whose it is."
    func testAnItemTypedInWithNoOwnerIsNotSaved() async throws {
        let items: [(String, [String: JSONValue])] = [
            ("accounts", ["kind": "bank", "institution": "Made Up Bank"]),
            ("holdings", ["kind": "mutual_fund", "name": "Example Fund", "units": 10]),
            ("fixed_deposits", ["bank": "Made Up Bank", "principal": 100_000]),
            ("ppf_accounts", ["institution": "Made Up Post Office", "balance": 50_000]),
            ("metals", ["metal": "gold", "form": "coin"]),
            ("insurance_policies", ["insurer": "Made Up Insurer", "kind": "term"]),
            ("loans", ["lender": "Made Up Bank", "kind": "car", "outstanding": 200_000]),
        ]
        for (table, values) in items {
            for missing in [values, values.merging(["person_id": .null]) { a, _ in a }] {
                let error = await failure { _ = try await self.store.addByHand(table, missing, label: "Add") }
                XCTAssertEqual(error as? OwnerError, .missing(Ownership.tables[table]!))
            }
            let before = try await count(table)
            XCTAssertEqual(before, 0, "\(table): nothing is saved without an owner")
            _ = try await store.addByHand(table, values.merging(["person_id": .from(mother)]) { a, _ in a }, label: "Add")
            let after = try await count(table)
            XCTAssertEqual(after, 1, "\(table): saved once it has an owner")
        }
        XCTAssertEqual(OwnerError.missing("fixed deposit").localizedDescription, "Choose whose this fixed deposit is.")
        // A balance or a watchlist item has no owner to ask for.
        let account = try await engine.db.scalarInt("select id from accounts") ?? 0
        _ = try await store.addByHand("balances", ["account_id": .from(account), "as_of": "2026-12-01", "amount": 5000], label: "Add")
        _ = try await store.addByHand("watchlist", ["kind": "share", "name": "Example Share"], label: "Add")
    }

    /// Check 2: "Editing an item can't take its owner away, but an edit that doesn't name the owner still saves."
    func testAnEditCannotTakeTheOwnerAway() async throws {
        let fd = try await store.addByHand("fixed_deposits", ["bank": "Made Up Bank", "principal": 100_000, "person_id": .from(me)], label: "Add")
        let error = await failure { try await self.store.editByHand("fixed_deposits", id: fd, ["principal": 120_000, "person_id": .null], label: "Edit") }
        XCTAssertEqual(error as? OwnerError, .missing("fixed deposit"))
        var whose = try await owner("fixed_deposits", fd)
        XCTAssertEqual(whose, me)
        let principal = try await engine.db.scalarDouble("select principal::float8 from fixed_deposits where id = $1", [.int(fd)])
        XCTAssertEqual(principal, 100_000, "nothing of a refused edit is saved")
        try await store.editByHand("fixed_deposits", id: fd, ["closed": true], label: "Mark fixed deposit closed")
        try await store.editByHand("fixed_deposits", id: fd, ["person_id": .from(sister)], label: "Edit")
        whose = try await owner("fixed_deposits", fd)
        XCTAssertEqual(whose, sister)
    }

    /// Check 3: "A property added by hand needs at least one owner, and goes in with its owners as one change."
    func testAPropertyIsAddedWithItsOwners() async throws {
        let flat: [String: JSONValue] = ["name": "Made Up Flat", "kind": "flat", "value": 8_000_000]
        for none in [[], [PropertyOwner(personId: me, share: 0)]] {
            let error = await failure { _ = try await self.store.addProperty(flat, owners: none, label: "Add property") }
            XCTAssertEqual(error as? OwnerBoxError, .noOwner)
        }
        let zero = try await count("properties")
        XCTAssertEqual(zero, 0, "nothing is saved without an owner")

        let id = try await store.addProperty(flat, owners: [PropertyOwner(personId: me, share: 50), PropertyOwner(personId: mother, share: 50)],
                                             label: "Add property")
        let found = try await store.properties().first { $0.id == id }
        let saved = try XCTUnwrap(found)
        XCTAssertEqual(saved.share(for: me), 0.5)
        XCTAssertEqual(saved.share(for: mother), 0.5)
        XCTAssertEqual(saved.share(for: sister), 0)
        // One change in History: one Undo takes the property and both owners away.
        let added = try await store.batches().first { $0.label == "Add property" }
        let batch = try XCTUnwrap(added)
        XCTAssertEqual(batch.changes, 3)
        _ = try await store.undo(batch: batch.id)
        let left = try await count("properties") + count("property_owners")
        XCTAssertEqual(left, 0)
    }

    /// Check 4: "The Who owns boxes refuse leaving every box empty, so a property never loses all its owners."
    func testEveryOwnerCanNotBeTakenAway() async throws {
        let saved = [PropertyOwner(personId: 1, share: 50), PropertyOwner(personId: 2, share: 50)]
        for boxes in [[1: "", 2: ""], [1: "0", 2: " "], [:]] {
            XCTAssertThrowsError(try PropertyOwner.owners(from: boxes, saved: saved)) { XCTAssertEqual($0 as? OwnerBoxError, .noOwner) }
            XCTAssertThrowsError(try PropertyOwner.owners(from: boxes, saved: [])) { XCTAssertEqual($0 as? OwnerBoxError, .noOwner) }
        }
        XCTAssertEqual(OwnerBoxError.noOwner.localizedDescription, "Give at least one person a share. Every property needs an owner.")

        let house = try await store.addProperty(["name": "Made Up House", "kind": "house"], owners: [PropertyOwner(personId: sister, share: 100)],
                                                label: "Add property")
        let error = await failure { try await self.store.setPropertyOwners(house, owners: []) }
        XCTAssertEqual(error as? OwnerBoxError, .noOwner)
        let owners = try await store.properties().first { $0.id == house }?.owners
        XCTAssertEqual(owners, [PropertyOwner(personId: sister, share: 100)])
    }

    /// Check 5: "Needs you asks "Who owns this?" for each item that has no owner and still counts, and for nothing else."
    func testNeedsYouAsksForEachItemWithNoOwner() async throws {
        // Items from before an owner was needed (or from a paper whose holder matched nobody), put in straight.
        let demat = try await store.add("accounts", ["kind": "demat", "institution": "Made Up Broker", "number": "DEMO5678"], label: "old")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share A", "units": 5, "account_id": .from(demat)], label: "old")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share B", "units": 7, "account_id": .from(demat)], label: "old")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share C", "units": 2, "account_id": .from(demat),
                                             "person_id": .from(sister)], label: "old")
        // A share sold to 0 units in that account counts nowhere, so it isn't one of "the holdings in it".
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Sold Share", "units": 0, "account_id": .from(demat)], label: "old")
        let fund = try await store.add("holdings", ["kind": "mutual_fund", "name": "Example Fund", "units": 12.5], label: "old")
        // A share still held in a closed account with no owner: the account isn't asked about, so the share is, on its own.
        let closedDemat = try await store.add("accounts", ["kind": "demat", "institution": "Closed Broker", "closed": true], label: "old")
        let kept = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share D", "units": 3,
                                                    "account_id": .from(closedDemat)], label: "old")
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 100_000], label: "old")
        let ppf = try await store.add("ppf_accounts", ["institution": "Made Up Post Office", "balance": 40_000], label: "old")
        let coin = try await store.add("metals", ["metal": "gold", "form": "coin", "description": "Gold coin", "value": 200_000], label: "old")
        let bangles = try await store.add("metals", ["metal": "silver", "form": "jewellery", "description": "Anklets", "cost": 9_000], label: "old")
        // With both a price paid and a worth today, the card shows the worth today.
        let chain = try await store.add("metals", ["metal": "gold", "form": "jewellery", "description": "Gold chain", "cost": 50_000,
                                                   "value": 80_000], label: "old")
        let policy = try await store.add("insurance_policies", ["insurer": "Made Up Insurer", "kind": "health", "number": "POL0000123"], label: "old")
        let loan = try await store.add("loans", ["lender": "Made Up Bank", "kind": "car", "outstanding": 150_000], label: "old")
        let plot = try await store.add("properties", ["name": "Made Up Plot", "kind": "plot", "cost": 900_000], label: "old")
        let flat = try await store.add("properties", ["name": "Made Up Flat", "kind": "flat", "cost": 2_000_000, "value": 3_000_000], label: "old")
        // Nothing to ask: closed, emptied or paid off, or already owned.
        _ = try await store.add("accounts", ["kind": "bank", "institution": "Closed Bank", "closed": true], label: "old")
        _ = try await store.add("holdings", ["kind": "mutual_fund", "name": "Example Sold Fund", "units": 0], label: "old")
        _ = try await store.add("fixed_deposits", ["bank": "Closed Bank", "principal": 50_000, "closed": true], label: "old")
        _ = try await store.add("loans", ["lender": "Paid Bank", "kind": "personal", "outstanding": 0], label: "old")
        _ = try await store.add("fixed_deposits", ["bank": "Owned Bank", "principal": 70_000, "person_id": .from(me)], label: "old")
        _ = try await store.addProperty(["name": "Made Up Shop", "kind": "shop"], owners: [PropertyOwner(personId: mother, share: 100)], label: "Add")
        // A property whose only share is 0 has no owner.
        let lane = try await store.add("properties", ["name": "Made Up Lane", "kind": "land"], label: "old")
        _ = try await store.add("property_owners", ["property_id": .from(lane), "person_id": .from(me), "share": 0], label: "old")

        let cards = await ownerCards()
        XCTAssertEqual(cards.map { "\($0.table ?? "?") \($0.refId ?? 0)" }, [
            "accounts \(demat)", "holdings \(fund)", "holdings \(kept)", "fixed_deposits \(fd)", "ppf_accounts \(ppf)", "metals \(coin)",
            "metals \(bangles)", "metals \(chain)", "insurance_policies \(policy)", "loans \(loan)", "properties \(plot)",
            "properties \(flat)", "properties \(lane)",
        ])
        XCTAssertTrue(cards.allSatisfy { $0.title == "Who owns this?" })
        XCTAssertEqual(cards.map { $0.detail ?? "" }, [
            "Demat account at Made Up Broker ••5678, and the 2 holdings in it",
            "Example Fund",
            "Example Share D",
            "Fixed deposit at Made Up Bank, ₹1,00,000",
            "PPF at Made Up Post Office, ₹40,000",
            "Gold coin, worth ₹2,00,000",
            "Anklets, silver, worth ₹9,000",
            "Gold chain, worth ₹80,000",
            "Health insurance policy from Made Up Insurer",
            "Car loan from Made Up Bank, ₹1,50,000 still to pay",
            "Made Up Plot, worth ₹9,00,000",
            "Made Up Flat, worth ₹30,00,000",
            "Made Up Lane",
        ])
        // A policy's number never shows: the words also go to the assistant when it reads Needs you.
        XCTAssertFalse(cards.contains { ($0.detail ?? "").contains("0123") })
    }

    /// Check 6: "Answering "Who owns this?" makes the item that person's in one change, the card goes, and Undo brings
    /// the question back."
    func testAnsweringSetsTheOwnerAndCanBeUndone() async throws {
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 100_000, "maturity_date": "2099-01-01"], label: "old")
        var cards = await ownerCards()
        XCTAssertEqual(cards.map(\.refId), [fd])
        // Before the answer it counts for everyone and for nobody's own view.
        let everyoneBefore = try await Portfolio.snapshot(store: store, prices: engine.prices, person: nil).value("fd")
        let motherBefore = try await Portfolio.snapshot(store: store, prices: engine.prices, person: mother).value("fd")
        XCTAssertEqual(everyoneBefore, 100_000)
        XCTAssertEqual(motherBefore, 0)

        try await store.setOwner("fixed_deposits", id: fd, person: mother, words: cards.first?.detail)
        cards = await ownerCards()
        XCTAssertTrue(cards.isEmpty)
        let motherAfter = try await Portfolio.snapshot(store: store, prices: engine.prices, person: mother).value("fd")
        XCTAssertEqual(motherAfter, 100_000)
        let newest = try await store.batches().first
        let batch = try XCTUnwrap(newest)
        XCTAssertEqual(batch.label, "Owner chosen: Fixed deposit at Made Up Bank, ₹1,00,000")
        XCTAssertEqual(batch.changes, 1)

        _ = try await store.undo(batch: batch.id)
        cards = await ownerCards()
        XCTAssertEqual(cards.map(\.refId), [fd])
    }

    /// Check 7: "An account's answer, on its card or in its edit window, also covers the holdings in it that have no owner,
    /// never one that has an owner."
    func testAnAccountsAnswerCoversItsHoldings() async throws {
        let demat = try await store.add("accounts", ["kind": "demat", "institution": "Made Up Broker"], label: "old")
        let a = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share A", "units": 5, "account_id": .from(demat)], label: "old")
        let b = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share B", "units": 7, "account_id": .from(demat)], label: "old")
        let c = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share C", "units": 2, "account_id": .from(demat),
                                                 "person_id": .from(sister)], label: "old")
        try await store.setOwner("accounts", id: demat, person: me)
        for (id, expected) in [(a, me), (b, me), (c, sister)] {
            let whose = try await owner("holdings", id)
            XCTAssertEqual(whose, expected)
        }
        let accountOwner = try await owner("accounts", demat)
        XCTAssertEqual(accountOwner, me)
        let left = await ownerCards()
        XCTAssertTrue(left.isEmpty)
        // One change: the account and its two holdings, all undone with one Undo.
        let newest = try await store.batches().first
        let batch = try XCTUnwrap(newest)
        XCTAssertEqual(batch.changes, 3)
        _ = try await store.undo(batch: batch.id)
        let back = await ownerCards()
        XCTAssertEqual(back.map(\.refId), [demat])
        let undone = try await owner("holdings", a)
        XCTAssertNil(undone)

        // The same when the owner is chosen in the account's own edit window.
        try await store.editByHand("accounts", id: demat, ["person_id": .from(mother)], label: "Edit account: Made Up Broker")
        for (id, expected) in [(a, mother), (b, mother), (c, sister)] {
            let whose = try await owner("holdings", id)
            XCTAssertEqual(whose, expected)
        }
        let none = await ownerCards()
        XCTAssertTrue(none.isEmpty)
    }

    /// Check 8: "A property's answer gives it to that person in full; an item answered already is left as it is."
    func testAPropertyAnswerAndAnAnswerGivenTwice() async throws {
        let plot = try await store.add("properties", ["name": "Made Up Plot", "kind": "plot", "value": 900_000], label: "old")
        try await store.setOwner("properties", id: plot, person: sister)
        let owners = try await store.properties().first { $0.id == plot }?.owners
        XCTAssertEqual(owners, [PropertyOwner(personId: sister, share: 100)])
        let worth = try await Portfolio.snapshot(store: store, prices: engine.prices, person: sister).value("property")
        XCTAssertEqual(worth, 900_000)

        // A card pressed twice (or answered elsewhere first) changes nothing the second time.
        try await store.setOwner("properties", id: plot, person: me)
        let still = try await store.properties().first { $0.id == plot }?.owners
        XCTAssertEqual(still, [PropertyOwner(personId: sister, share: 100)])
        let fd = try await store.add("fixed_deposits", ["bank": "Made Up Bank", "principal": 10_000], label: "old")
        try await store.setOwner("fixed_deposits", id: fd, person: mother)
        try await store.setOwner("fixed_deposits", id: fd, person: me)
        let whose = try await owner("fixed_deposits", fd)
        XCTAssertEqual(whose, mother)
        // Only items that can have an owner are asked about.
        let error = await failure { try await self.store.setOwner("transactions", id: 1, person: self.me) }
        XCTAssertEqual(error as? OwnerError, .notOwnable("transactions"))
    }

    /// Check 9: "The assistant can't add an item without its owner or give it to everyone, and is told to ask Harsh
    /// whose it is; it can't take an owner away; naming the owner of an old item answers its Who owns this? card."
    func testTheAssistantAsksWhoseItIs() async throws {
        let runner = ToolRunner(tools: SaveTools.all)
        func ask(_ tool: String, _ input: [String: JSONValue]) async -> ToolResult {
            await runner.run(tool, input: .object(input), context: AgentContext(engine: engine, today: "2026-12-13"))
        }
        let adds: [(String, String, [String: JSONValue])] = [
            ("save_deposit", "person", ["action": "add", "bank": "Made Up Bank", "put_in": 100_000, "reason": "x"]),
            ("save_holding", "person", ["action": "add", "name": "Example Fund", "kind": "mutual_fund", "units": 10, "reason": "x"]),
            ("save_account_or_balance", "person", ["action": "add", "bank": "Made Up Bank", "kind": "bank", "reason": "x"]),
            ("save_loan_or_policy", "person", ["what": "loan", "action": "add", "lender": "Made Up Bank", "kind": "car", "still_owed": 150_000,
                                               "reason": "x"]),
            ("save_loan_or_policy", "person", ["what": "policy", "action": "add", "insurer": "Made Up Insurer", "kind": "health", "reason": "x"]),
            ("save_property", "owner", ["action": "add", "name": "Made Up Plot", "kind": "plot", "reason": "x"]),
        ]
        for (tool, key, input) in adds {
            let none = await ask(tool, input)
            XCTAssertTrue(none.isError, "\(tool) added with no owner: \(none.content)")
            XCTAssertTrue(none.content.contains("If Harsh hasn't said whose it is, ask him; don't guess."), none.content)
            var everyone = input
            everyone[key] = "family"
            let family = await ask(tool, everyone)
            XCTAssertTrue(family.isError, "\(tool) given to everyone: \(family.content)")
        }
        for table in ["fixed_deposits", "holdings", "accounts", "loans", "insurance_policies", "properties"] {
            let saved = try await count(table)
            XCTAssertEqual(saved, 0, "\(table): nothing saved without an owner")
        }

        // With its owner it saves, and an edit can't take the owner away; other edits still save.
        let added = await ask("save_deposit", ["action": "add", "bank": "Made Up Bank", "put_in": 100_000, "person": "Mother", "reason": "x"])
        XCTAssertFalse(added.isError, added.content)
        let fd = try XCTUnwrap(JSONValue.parse(added.content)?["id"]?.double.map(Int.init), added.content)
        var whose = try await owner("fixed_deposits", fd)
        XCTAssertEqual(whose, mother)
        for taken: JSONValue in [.null, "", "family", "everyone"] {
            let r = await ask("save_deposit", ["action": "edit", "id": .number(Double(fd)), "person": taken, "reason": "x"])
            XCTAssertTrue(r.isError, "owner taken away with \(taken): \(r.content)")
        }
        let rate = await ask("save_deposit", ["action": "edit", "id": .number(Double(fd)), "rate": 7, "reason": "x"])
        XCTAssertFalse(rate.isError, rate.content)
        whose = try await owner("fixed_deposits", fd)
        XCTAssertEqual(whose, mother)

        // An old deposit with no owner: naming its owner answers its card.
        let old = try await store.add("fixed_deposits", ["bank": "Made Up Bank Two", "principal": 5_000], label: "old")
        var cards = await ownerCards()
        XCTAssertEqual(cards.map(\.refId), [old])
        let named = await ask("save_deposit", ["action": "edit", "id": .number(Double(old)), "person": "Sister", "reason": "x"])
        XCTAssertFalse(named.isError, named.content)
        whose = try await owner("fixed_deposits", old)
        XCTAssertEqual(whose, sister)
        cards = await ownerCards()
        XCTAssertTrue(cards.isEmpty)
    }
}
