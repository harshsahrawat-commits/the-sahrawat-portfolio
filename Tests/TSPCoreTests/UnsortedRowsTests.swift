import XCTest
@testable import TSPCore

/// A bank row TSP can't tell from the bank's words asks in Needs you until Harsh picks what it was, instead of TSP adding
/// a word rule for every rare wording (Harsh, 14 December 2026: "We already have a "need you" section, which basically
/// puts things in there that are transactions but have not been labeled yet. We can just keep using that list so that TSP
/// can send any other doubts or confusions it may have."). Until he picks, the row counts under Other or Other income, as
/// it did before. The checks are the ones sent for Harsh with the plan; made-up people, banks, numbers and amounts only.
final class UnsortedRowsTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var meera = 0, rohan = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        rohan = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        meera = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Reads one made-up statement of Meera's account (or Rohan's) the way a read file is saved, then the transfer check
    /// that follows, as an upload does.
    func read(_ rows: [(date: String, words: String, amount: Double, direction: String)], rohans: Bool = false) async throws {
        let account = rohans ? "000011112222" : "000033334444"
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": .string(rows.last?.date ?? "2027-03-31"),
            "accounts": [["ref": .string(account), "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": .array(rows.map { r -> JSONValue in
                ["account_ref": .string(account), "date": .string(r.date), "description": .string(r.words), "amount": .number(r.amount),
                 "direction": .string(r.direction)]
            }),
        ]
        let people = try await store.people()
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        let person = rohans ? rohan : meera
        _ = try await engine.db.batch("Read a made-up statement", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: nil,
                               documentPerson: person, source: "upload").apply(statement)
        }
        try await engine.markTransfers()
    }

    func saved(_ words: String) async throws -> BankTransaction? {
        try await store.transactions(person: nil).first { $0.description == words }
    }

    /// The one "What was this bank row?" card in Needs you, if there is one.
    func card() async -> NeedsYou? {
        let cards = await engine.needsYou().filter { $0.kind == .unsorted }
        XCTAssertLessThanOrEqual(cards.count, 1, "one card for all of them")
        return cards.first
    }

    /// The words of the rows the card opens, newest first.
    func asking() async throws -> [String] {
        try await engine.unsortedRows().map(\.description)
    }

    /// Picks a category for one row from its own menu, as the app does: rows from the same place follow. Returns how
    /// many rows changed.
    @discardableResult
    func pick(_ words: String, _ category: String) async throws -> Int {
        let found = try await saved(words)
        let row = try XCTUnwrap(found, words)
        return try await engine.setCategory(transaction: row, category: category, rememberSimilar: true)
    }

    /// Check 1: "Meera's statement has a payment to a made-up stall that no word rule knows: Needs you asks 'What was this
    /// bank row?', and until Harsh picks, it counts under Other on her Spending page and the family's." The assistant's
    /// Needs-you list carries the same card, with none of the bank's words in it.
    func testARowNoRuleKnowsAsksInNeedsYouAndCountsUnderOtherUntilPicked() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out")])
        let first = await card()
        let shown = try XCTUnwrap(first)
        XCTAssertEqual(shown.title, "What was this bank row?")
        XCTAssertEqual(shown.detail, "Until you pick, it counts under Other.")
        let asked = try await asking()
        XCTAssertEqual(asked, ["UPI/DR/MADE UP STALL/okaxis"])
        let row = try await saved("UPI/DR/MADE UP STALL/okaxis")
        XCTAssertEqual(row?.category, "Other")
        XCTAssertEqual(row?.categoryBy, "guess")
        for person in [meera, nil] {
            let other = try await store.categoryTotals(direction: "out", month: "2027-03", person: person).first { $0.category == "Other" }
            XCTAssertEqual(other?.total, 400, person == nil ? "everyone" : "Meera")
        }

        let tool = try await ToolRunner(tools: ReadTools.all).run("find_records", input: ["kind": "needs_you"], context: AgentContext(engine: engine))
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: Data(tool.content.utf8)), let items = o["items"]?.array else {
            return XCTFail("no items: \(tool.content)")
        }
        let forClaude = items.compactMap(\.object).filter { $0["kind"]?.string == "unsorted" }
        XCTAssertEqual(forClaude.map { $0["title"]?.string }, ["What was this bank row?"])
        XCTAssertFalse(tool.content.contains("MADE UP STALL"), tool.content)
    }

    /// Check 2: "A row the bank's words already sort (groceries, a pension), money Meera sends Rohan, money into her fixed
    /// deposit, and a later payment to the stall Harsh has already picked for, never ask."
    func testRowsAlreadySortedFamilyMoneyAndDepositsNeverAsk() async throws {
        try await read([("2027-03-02", "PENSION CREDIT", 25_000, "in"),
                        ("2027-03-04", "POS GROCERY STORE", 1_500, "out"),
                        ("2027-03-06", "NEFT TO ROHAN TESTKUMAR", 10_000, "out"),
                        ("2027-03-08", "FUNDING OF FD 0012", 50_000, "out")])
        let quiet = await card()
        XCTAssertNil(quiet, "nothing to ask")
        let none = try await asking()
        XCTAssertEqual(none, [])

        // The stall: asked once, picked once; its next payment comes in already sorted.
        try await read([("2027-03-10", "UPI/DR/MADE UP STALL/okaxis", 400, "out")])
        try await pick("UPI/DR/MADE UP STALL/okaxis", "Groceries")
        try await read([("2027-04-10", "UPI/DR/MADE UP STALL/ybl", 450, "out")])
        let later = try await saved("UPI/DR/MADE UP STALL/ybl")
        XCTAssertEqual(later?.category, "Groceries")
        let afterPick = await card()
        XCTAssertNil(afterPick, "the stall's next payment doesn't ask")
    }

    /// Check 3: "Harsh picks Groceries for the stall and Rent received for money in from a made-up tenant: each row leaves
    /// the list as he picks, and the card goes away when none are left." The card says which page the rows wait on.
    func testPickingACategoryTakesTheRowOffAndTheCardGoesWhenNoneAreLeft() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out"),
                        ("2027-03-07", "UPI/CR/MADE UP TUTOR/okaxis", 3_000, "in")])
        var shown = await card()
        XCTAssertEqual(shown?.title, "What were these 2 bank rows?")
        XCTAssertEqual(shown?.detail, "Until you pick, they count under Other and Other income.")

        try await pick("UPI/DR/MADE UP STALL/okaxis", "Groceries")
        shown = await card()
        XCTAssertEqual(shown?.title, "What was this bank row?")
        XCTAssertEqual(shown?.detail, "Until you pick, it counts under Other income.")
        var left = try await asking()
        XCTAssertEqual(left, ["UPI/CR/MADE UP TUTOR/okaxis"])

        try await pick("UPI/CR/MADE UP TUTOR/okaxis", "Rent received")
        shown = await card()
        XCTAssertNil(shown, "none left")
        left = try await asking()
        XCTAssertEqual(left, [])
        let rent = try await store.categoryTotals(direction: "in", month: "2027-03", person: nil).first { $0.category == "Rent received" }
        XCTAssertEqual(rent?.total, 3_000, "the picked row counts where Harsh put it")
    }

    /// Check 4: "Meera paid the same stall twice through two payment apps: picking one row takes both off, and a payment
    /// to another place still asks."
    func testRowsFromTheSamePlaceLeaveWithTheOnePicked() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out"),
                        ("2027-03-12", "UPI/DR/MADE UP STALL/ybl", 450, "out"),
                        ("2027-03-13", "UPI/DR/MADE UP GROCER/okaxis", 600, "out")])
        let before = await card()
        XCTAssertEqual(before?.title, "What were these 3 bank rows?")
        XCTAssertEqual(before?.detail, "Until you pick, they count under Other.")
        try await pick("UPI/DR/MADE UP STALL/okaxis", "Groceries")
        let left = try await asking()
        XCTAssertEqual(left, ["UPI/DR/MADE UP GROCER/okaxis"])
        let other = try await saved("UPI/DR/MADE UP STALL/ybl")
        XCTAssertEqual(other?.category, "Groceries")
    }

    /// Check 8 (the screen check on the family file, 14 December 2026, found the menu saying "Similar ones changed too."
    /// when only the picked row had changed): "After a pick, TSP says how many rows changed: 'Saved.' for a row alone,
    /// and 'Saved. 2 more rows from the same place changed too.' when two more payments to that stall follow it."
    func testThePickSaysHowManyRowsItChanged() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out"),
                        ("2027-03-12", "UPI/DR/MADE UP STALL/ybl", 450, "out"),
                        ("2027-03-13", "UPI/DR/MADE UP STALL/paytm", 300, "out"),
                        ("2027-03-14", "UPI/DR/MADE UP GROCER/okaxis", 600, "out"),
                        ("2027-03-15", "UPI/DR/MADE UP TAILOR/okaxis", 900, "out"),
                        ("2027-03-16", "UPI/DR/MADE UP TAILOR/ybl", 700, "out")])
        let alone = try await pick("UPI/DR/MADE UP GROCER/okaxis", "Groceries")
        XCTAssertEqual(alone, 1)
        XCTAssertEqual(Engine.categorySaved(changed: alone), "Saved.")
        let three = try await pick("UPI/DR/MADE UP STALL/okaxis", "Groceries")
        XCTAssertEqual(three, 3)
        XCTAssertEqual(Engine.categorySaved(changed: three), "Saved. 2 more rows from the same place changed too.")
        let two = try await pick("UPI/DR/MADE UP TAILOR/ybl", "Shopping")
        XCTAssertEqual(two, 2)
        XCTAssertEqual(Engine.categorySaved(changed: two), "Saved. 1 more row from the same place changed too.")
    }

    /// Check 5: "Harsh undoes the pick in History: the rows from that place ask again, counted under Other as before."
    func testUndoInHistoryBringsThemBack() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out"),
                        ("2027-03-12", "UPI/DR/MADE UP STALL/ybl", 450, "out")])
        try await pick("UPI/DR/MADE UP STALL/okaxis", "Groceries")
        let gone = await card()
        XCTAssertNil(gone)
        let step = try await store.batches().first { $0.label == "Category: Groceries" }
        _ = try await store.undo(batch: try XCTUnwrap(step?.id, "the pick is a step in History"))
        let back = await card()
        XCTAssertEqual(back?.title, "What were these 2 bank rows?")
        let asked = try await asking()
        XCTAssertEqual(asked, ["UPI/DR/MADE UP STALL/ybl", "UPI/DR/MADE UP STALL/okaxis"])
        let other = try await store.categoryTotals(direction: "out", month: "2027-03", person: nil).first { $0.category == "Other" }
        XCTAssertEqual(other?.total, 850)
    }

    /// Check 7: "Money into Meera's account on a deposit row whose words point two ways, an interest or loan reversal beside
    /// the deposit closing, or a tax refund beside a tax-saver deposit, asks in Needs you instead of TSP guessing. A TDS
    /// refund on a deposit is still a refund, and a reversed deposit booking or closing is still the deposit's own money."
    /// The fifth review of the fixed-deposit pull request found these wordings; Harsh's rule sends them here.
    func testADepositRowWhoseWordsPointTwoWaysAsks() async throws {
        let unclear = ["FD PREMAT CLOSURE INT REVERSAL", "TRF FROM FD 0012 PRIN+INT REVERSAL", "LOAN AGAINST FD CLOSURE REVERSAL",
                       "TAX REFUND ON TAX SAVER FIXED DEPOSIT", "TAX REFUND ON FIXED DEPOSIT CR TO SAVINGS AC"]
        try await read([("2027-03-10", unclear[0], 101, "in"), ("2027-03-11", unclear[1], 102, "in"), ("2027-03-12", unclear[2], 103, "in"),
                        ("2027-03-13", unclear[3], 104, "in"), ("2027-03-14", unclear[4], 105, "in"),
                        ("2027-03-20", "TDS REFUND ON TAX SAVER FIXED DEPOSIT", 70, "in"),
                        ("2027-03-21", "REVERSAL TRF TO TAX SAVER FIXED DEPOSIT 0012", 30_000, "in"),
                        ("2027-03-22", "FD CLOSURE REVERSAL 0033", 20_000, "in")])
        let asked = try await asking()
        XCTAssertEqual(asked, Array(unclear.reversed()))
        for words in unclear {
            let row = try await saved(words)
            XCTAssertEqual(row?.category, "Other income", words)
            XCTAssertEqual(row?.categoryBy, "guess", words)
        }
        let tds = try await saved("TDS REFUND ON TAX SAVER FIXED DEPOSIT")
        XCTAssertEqual(tds?.category, "Refunds")
        for words in ["REVERSAL TRF TO TAX SAVER FIXED DEPOSIT 0012", "FD CLOSURE REVERSAL 0033"] {
            let row = try await saved(words)
            XCTAssertEqual(Categorizer.shown(row?.category, direction: row?.direction), "Fixed deposit matured", words)
        }
        let shown = await card()
        XCTAssertEqual(shown?.title, "What were these 5 bank rows?")
        XCTAssertEqual(shown?.detail, "Until you pick, they count under Other income.")
    }

    /// Check 6: "Rows from Meera's account and Rohan's ask on the same card, for the whole family, and the list says whose
    /// account each row is from."
    func testTheCardCountsTheWholeFamilyAndEachRowSaysWhose() async throws {
        try await read([("2027-03-05", "UPI/DR/MADE UP STALL/okaxis", 400, "out")])
        try await read([("2027-03-07", "UPI/CR/MADE UP TUTOR/okaxis", 3_000, "in")], rohans: true)
        let shown = await card()
        XCTAssertEqual(shown?.title, "What were these 2 bank rows?")
        let rows = try await engine.unsortedRows()
        XCTAssertEqual(rows.first { $0.description == "UPI/DR/MADE UP STALL/okaxis" }?.personId, meera)
        XCTAssertEqual(rows.first { $0.description == "UPI/CR/MADE UP TUTOR/okaxis" }?.personId, rohan)
    }
}
