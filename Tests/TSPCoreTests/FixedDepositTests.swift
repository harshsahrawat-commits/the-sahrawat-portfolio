import XCTest
@testable import TSPCore

/// Money moved into or out of the family's own fixed deposit is neither spending nor income: it shows as "Fixed deposit
/// opened" or "Fixed deposit matured" and counts on neither page (Harsh, 14 December 2026, on issue #143: "Can't we just
/// label a transaction like this as an FD, just to be transparent about it? Because it is not a spending, first of all.
/// And when an FD matures, it is not an income."). The checks are the ones sent for Harsh with the plan; made-up people,
/// banks, numbers and amounts only.
final class FixedDepositTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var mother = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspd-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Reads one made-up statement of Meera's account the way a read file is saved, then the transfer check that follows.
    /// Meera is added on the first read, so the family-file check starts from an empty folder.
    func read(_ rows: [(date: String, words: String, amount: Double, direction: String)]) async throws {
        if mother == 0 { mother = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up") }
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": .string(rows.last?.date ?? "2026-12-31"),
            "accounts": [["ref": "000033334444", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": .array(rows.map { r -> JSONValue in
                ["account_ref": "000033334444", "date": .string(r.date), "description": .string(r.words), "amount": .number(r.amount),
                 "direction": .string(r.direction)]
            }),
        ]
        let people = try await store.people()
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        let person = mother
        _ = try await engine.db.batch("Read a made-up statement", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: nil,
                               documentPerson: person, source: "upload").apply(statement)
        }
        try await engine.markTransfers()
    }

    func saved(_ words: String) async throws -> BankTransaction? {
        try await store.transactions(person: nil).first { $0.description == words }
    }

    /// Checks each row's category as the app shows it, and whether it counts on the Spending or Income page.
    func shows(_ want: KeyValuePairs<String, (shown: String, counts: Bool)>, file: StaticString = #filePath, line: UInt = #line) async throws {
        for (words, w) in want {
            let row = try await saved(words)
            XCTAssertEqual(Categorizer.shown(row?.category, direction: row?.direction), w.shown, words, file: file, line: line)
            XCTAssertEqual(row?.isTransfer, !w.counts, words, file: file, line: line)
        }
    }

    /// What the Spending (out) or Income (in) page adds up for one month, for Meera and for everyone, and the month's total
    /// the assistant's spending_by_category gives.
    func adds(_ direction: String, _ month: String, to want: Double, file: StaticString = #filePath, line: UInt = #line) async throws {
        for person in [mother, nil] {
            let got = try await store.categoryTotals(direction: direction, month: month, person: person).map(\.total).reduce(0, +)
            XCTAssertEqual(got, want, "page, \(person == nil ? "everyone" : "Meera")", file: file, line: line)
        }
        let tool = try await ToolRunner(tools: ReadTools.all).run("spending_by_category", input: ["month": .string(month), "direction": .string(direction)],
                                                                  context: AgentContext(engine: engine))
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: Data(tool.content.utf8)), case .number(let total)? = o["month_total"] else {
            return XCTFail("no month_total: \(tool.content)", file: file, line: line)
        }
        XCTAssertEqual(total, want, "the assistant", file: file, line: line)
    }

    /// Checks 1, 4 and 9: "Meera opens an FD from her savings account: the row shows "Fixed deposit opened" and counts in
    /// neither her Spending nor the family's"; a sweep into a deposit stays a family transfer; the assistant's monthly
    /// totals leave FD rows out too. SBI's own words ("FUNDING OF FD", "STDR") are the ones the family's statements print
    /// (counted on the Mac, 14 December 2026); its "DEP TFR" on money in from anyone, and the letters FD inside a payment
    /// code, are not a deposit. The "DEP TFR" row names no kind of income, so only "DEP" could take it out of Income
    /// (review round 1: a row holding "RENT" was decided by "Rent received" first and could not show that).
    func testOpeningAFixedDepositCountsInNeitherMeerasSpendingNorTheFamilys() async throws {
        try await read([("2026-12-02", "FUNDING OF FD 0012", 50_000, "out"),
                        ("2026-12-03", "TO STDR/MADE UP BRANCH", 20_000, "out"),
                        ("2026-12-04", "TRF TO FD 0013", 10_000, "out"),
                        ("2026-12-05", "AUTO SWEEP TO FD", 5_000, "out"),
                        ("2026-12-06", "UPI/DR/MADEUPFD/MADE UP SHOP", 300, "out"),
                        ("2026-12-07", "POS MADE UP GROCERY STORE", 1_500, "out"),
                        ("2026-12-08", "DEP TFR NEFT MADE UP PAYER", 12_000, "in")])
        try await shows(["FUNDING OF FD 0012": ("Fixed deposit opened", false), "TO STDR/MADE UP BRANCH": ("Fixed deposit opened", false),
                         "TRF TO FD 0013": ("Fixed deposit opened", false),
                         "AUTO SWEEP TO FD": ("Transferred money between family members", false),
                         "UPI/DR/MADEUPFD/MADE UP SHOP": ("Other", true), "POS MADE UP GROCERY STORE": ("Groceries", true),
                         "DEP TFR NEFT MADE UP PAYER": ("Other income", true)])
        try await adds("out", "2026-12", to: 1_800)
        try await adds("in", "2026-12", to: 12_000)
    }

    /// Checks 2 and 3: "The FD matures and the money comes back: the row shows "Fixed deposit matured" and isn't income. One
    /// closed early shows the same. The bank's own interest row on that FD stays income, under Interest."
    func testAMaturedFixedDepositIsNotIncomeButItsInterestIs() async throws {
        try await read([("2027-01-02", "FD CLOSURE PROCEEDS 0012", 52_000, "in"),
                        ("2027-01-03", "FD PREMAT CLOSURE 0013", 9_900, "in"),
                        ("2027-01-04", "BY TRANSFER STDR MATURITY PROCEEDS", 20_500, "in"),
                        ("2027-01-05", "INT ON FD 0012", 1_000, "in"),
                        ("2027-01-05", "INT PD ON FD 0013", 600, "in"),
                        ("2027-01-06", "INTEREST ON FIXED DEPOSIT 0013", 400, "in"),
                        ("2027-01-07", "NEFT CR/MADE UP SCHOOL/SALARY", 40_000, "in")])
        try await shows(["FD CLOSURE PROCEEDS 0012": ("Fixed deposit matured", false), "FD PREMAT CLOSURE 0013": ("Fixed deposit matured", false),
                         "BY TRANSFER STDR MATURITY PROCEEDS": ("Fixed deposit matured", false),
                         "INT ON FD 0012": ("Interest", true), "INT PD ON FD 0013": ("Interest", true),
                         "INTEREST ON FIXED DEPOSIT 0013": ("Interest", true),
                         "NEFT CR/MADE UP SCHOOL/SALARY": ("Salary", true)])
        try await adds("in", "2027-01", to: 42_000)
    }

    /// Check 5: "Mutual fund buys, share buys and recurring-deposit instalments stay "Investments" on Spending" (Harsh
    /// named fixed deposits only).
    func testFundsSharesAndRecurringDepositsStayInvestments() async throws {
        try await read([("2026-12-10", "SIP MADE UP MUTUAL FUND", 5_000, "out"), ("2026-12-11", "ZERODHA BROKING", 7_000, "out"),
                        ("2026-12-12", "RD INSTAL 0014", 2_000, "out")])
        try await shows(["SIP MADE UP MUTUAL FUND": ("Investments", true), "ZERODHA BROKING": ("Investments", true),
                         "RD INSTAL 0014": ("Investments", true)])
        try await adds("out", "2026-12", to: 14_000)
    }

    /// Checks 6 and 7: "Harsh can pick "Fixed deposit" for any bank row in its category menu. The row leaves Spending or
    /// Income, History shows the step, and Undo or another category brings it back. Once he files one such row and asks
    /// TSP to remember it, the next row from the same place follows."
    func testHarshFilesAFixedDepositHimselfAndUndoBringsItBack() async throws {
        try await read([("2026-12-15", "NEFT/MADE UP FINANCE CO DEPOSIT", 30_000, "out")])
        try await shows(["NEFT/MADE UP FINANCE CO DEPOSIT": ("Other", true)])
        let deposit = try await saved("NEFT/MADE UP FINANCE CO DEPOSIT")
        _ = try await engine.setCategory(transaction: try XCTUnwrap(deposit), category: Categorizer.fixedDeposit, rememberSimilar: true)
        try await shows(["NEFT/MADE UP FINANCE CO DEPOSIT": ("Fixed deposit opened", false)])
        try await adds("out", "2026-12", to: 0)
        let batches = try await store.batches()
        let filed = try XCTUnwrap(batches.first)
        XCTAssertEqual(filed.label, "Category: Fixed deposit opened")

        _ = try await store.undo(batch: filed.id)
        try await shows(["NEFT/MADE UP FINANCE CO DEPOSIT": ("Other", true)])
        try await adds("out", "2026-12", to: 30_000)

        let again = try await saved("NEFT/MADE UP FINANCE CO DEPOSIT")
        _ = try await engine.setCategory(transaction: try XCTUnwrap(again), category: Categorizer.fixedDeposit, rememberSimilar: true)
        try await read([("2027-01-15", "NEFT/MADE UP FINANCE CO DEPOSIT", 30_000, "out")])
        let next = try await store.transactions(person: nil).first { $0.date == "2027-01-15" }
        XCTAssertEqual(next?.category, Categorizer.fixedDeposit)
        XCTAssertEqual(next?.categoryBy, "you", "it follows Harsh's own choice")
        XCTAssertEqual(next?.isTransfer, true)
        try await adds("out", "2027-01", to: 0)

        _ = try await engine.setCategory(transaction: try XCTUnwrap(next), category: "Investments", rememberSimilar: false)
        try await adds("out", "2027-01", to: 30_000)
    }

    /// "Tax, a charge or interest on a deposit, and a policy's or a recurring deposit's maturity, still count": only the
    /// deposit itself moving is neither spending nor income (Harsh named fixed deposits only; check 3 keeps a deposit's
    /// interest as income). Found in the builder's self-check.
    func testTaxAChargeOrInterestOnADepositAndOtherMaturitiesStillCount() async throws {
        try await read([("2027-02-02", "TDS ON FIXED DEPOSIT INTEREST", 50, "out"),
                        ("2027-02-03", "FD PREMAT CLOSURE PENALTY", 100, "out"),
                        ("2027-02-04", "INTEREST ON TERM DEPOSIT 0013", 300, "in"),
                        ("2027-02-05", "LIC MATURITY PROCEEDS 0016", 10_000, "in"),
                        ("2027-02-06", "RD MATURITY PROCEEDS 0014", 2_100, "in")])
        try await shows(["TDS ON FIXED DEPOSIT INTEREST": ("Taxes", true), "FD PREMAT CLOSURE PENALTY": ("Fees and charges", true),
                         "INTEREST ON TERM DEPOSIT 0013": ("Interest", true), "LIC MATURITY PROCEEDS 0016": ("Other income", true),
                         "RD MATURITY PROCEEDS 0014": ("Other income", true)])
        try await adds("out", "2027-02", to: 150)
        try await adds("in", "2027-02", to: 12_400)
    }

    /// "A row that only mentions a deposit counts as what the money was": the interest a deposit pays stays Income under
    /// Interest however the bank words it, a deposit closing with its interest is the deposit coming back, and a loan, an
    /// overdraft, interest or tax charged against a deposit stays Spending. A tax-saver deposit is still a deposit. Check 3
    /// (a deposit's interest stays income) and Harsh's "it is not a spending ... when an FD matures, it is not an income"
    /// (14 December 2026), which names only the deposit itself moving. Review round 1.
    func testARowThatOnlyMentionsADepositCountsAsWhatTheMoneyWas() async throws {
        try await read([("2027-05-02", "INT PAID ON TERM DEPOSIT 0013", 100, "in"),
                        ("2027-05-02", "BY INT ON STDR 0012", 200, "in"),
                        ("2027-05-02", "INT. ON FIXED DEPOSIT 0013", 300, "in"),
                        ("2027-05-02", "INTT PD ON TERM DEPOSIT", 400, "in"),
                        ("2027-05-02", "STDR INTEREST 0013", 500, "in"),
                        ("2027-05-03", "FD CLOSURE INT 0012", 10_000, "in"),
                        ("2027-05-03", "TERM DEPOSIT MATURED WITH INTEREST 0013", 20_000, "in"),
                        ("2027-05-03", "FD PREMAT INT 0014", 30_000, "in"),
                        ("2027-05-03", "FD PROCEEDS WITH INTEREST 0015", 40_000, "in"),
                        ("2027-05-04", "LOAN AGAINST FIXED DEPOSIT 0012", 1_000, "out"),
                        ("2027-05-04", "TERM DEPOSIT EMI 0013", 2_000, "out"),
                        ("2027-05-04", "LOAN AGAINST FIXED DEPOSIT EMI", 90, "out"),
                        ("2027-05-05", "OD AGAINST FIXED DEPOSIT 0014", 3_000, "out"),
                        ("2027-05-05", "OD AGAINST FIXED DEPOSIT INTEREST", 80, "out"),
                        ("2027-05-05", "OVERDRAFT ON TERM DEPOSIT 0015", 4_000, "out"),
                        ("2027-05-05", "INT DR FIXED DEPOSIT 0016", 50, "out"),
                        ("2027-05-05", "INTT DR TERM DEPOSIT 0019", 40, "out"),
                        ("2027-05-05", "INTEREST ON FIXED DEPOSIT LIEN 0017", 60, "out"),
                        ("2027-05-05", "TAX ON FIXED DEPOSIT 0018", 70, "out"),
                        ("2027-05-06", "TRF TO TAX SAVER FIXED DEPOSIT 0012", 50_000, "out"),
                        ("2027-05-06", "TRF TO FD TAX SAVER 0013", 60_000, "out")])
        try await shows(["INT PAID ON TERM DEPOSIT 0013": ("Interest", true), "BY INT ON STDR 0012": ("Interest", true),
                         "INT. ON FIXED DEPOSIT 0013": ("Interest", true), "INTT PD ON TERM DEPOSIT": ("Interest", true),
                         "STDR INTEREST 0013": ("Interest", true),
                         "FD CLOSURE INT 0012": ("Fixed deposit matured", false),
                         "TERM DEPOSIT MATURED WITH INTEREST 0013": ("Fixed deposit matured", false),
                         "FD PREMAT INT 0014": ("Fixed deposit matured", false),
                         "FD PROCEEDS WITH INTEREST 0015": ("Fixed deposit matured", false),
                         "LOAN AGAINST FIXED DEPOSIT 0012": ("Loan payments", true), "TERM DEPOSIT EMI 0013": ("Loan payments", true),
                         "LOAN AGAINST FIXED DEPOSIT EMI": ("Loan payments", true),
                         "OD AGAINST FIXED DEPOSIT 0014": ("Other", true), "OD AGAINST FIXED DEPOSIT INTEREST": ("Other", true),
                         "OVERDRAFT ON TERM DEPOSIT 0015": ("Other", true), "INT DR FIXED DEPOSIT 0016": ("Other", true),
                         "INTT DR TERM DEPOSIT 0019": ("Other", true), "INTEREST ON FIXED DEPOSIT LIEN 0017": ("Other", true),
                         "TAX ON FIXED DEPOSIT 0018": ("Other", true),
                         "TRF TO TAX SAVER FIXED DEPOSIT 0012": ("Fixed deposit opened", false),
                         "TRF TO FD TAX SAVER 0013": ("Fixed deposit opened", false)])
        try await adds("in", "2027-05", to: 1_500)
        try await adds("out", "2027-05", to: 10_390)
    }

    /// "A remembered "Fixed deposit" never comes from Meera's own name, or from words found inside another row": banks print
    /// the holder's name on rows from anyone, so filing one deposit row that shows only her name must not take her tenant's
    /// rent out of Income (the same rule as a remembered "Transfer", review of pull request 142). Found in the builder's
    /// self-check.
    func testARememberedFixedDepositNeverComesFromMeerasOwnNameOrFromInsideOtherWords() async throws {
        try await read([("2027-03-02", "NEFT CR/MEERA TESTKU/MADE UP FINANCE CO", 30_000, "in")])
        XCTAssertEqual(Categorizer.merchantKey("NEFT CR/MEERA TESTKU/MADE UP FINANCE CO"), "MEERA TESTKU")
        let back = try await saved("NEFT CR/MEERA TESTKU/MADE UP FINANCE CO")
        _ = try await engine.setCategory(transaction: try XCTUnwrap(back), category: Categorizer.fixedDeposit, rememberSimilar: true)
        try await shows(["NEFT CR/MEERA TESTKU/MADE UP FINANCE CO": ("Fixed deposit matured", false)])

        try await read([("2027-04-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-04-03", "NEFT CR/MEERA TESTKUNJ TRADERS", 5_000, "in")])
        try await shows(["NEFT CR/MEERA TESTKU/MADE UP TENANT": ("Other income", true),
                         "NEFT CR/MEERA TESTKUNJ TRADERS": ("Other income", true)])
        try await adds("in", "2027-04", to: 25_000)
    }

    /// Check 8, on a made-up family file: a row the file leaves to the app ("FUNDING OF FD") opens a deposit and counts on
    /// neither page, as in a read statement, and her net worth doesn't change: filing the row moves it between pages only.
    /// The Mac check runs the same on the family's own file.
    func testTheFamilyFileFilesADepositOpeningOnNeitherPage() async throws {
        let file = URL(fileURLWithPath: "/tmp/tspd-\(UUID().uuidString.prefix(6))-family.json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"""
        {"format": "tsp-family-file-1",
         "people": [{"ref": "mother", "name": "Usha Example", "label": "Mother"}],
         "accounts": [{"ref": "savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank",
           "balances": [{"as_of": "2026-11-30", "amount": 60000}], "transactions": [
           {"date": "2026-11-05", "description": "FUNDING OF FD 0015", "amount": 40000, "direction": "out"},
           {"date": "2026-11-06", "description": "MADE-UP SHOP", "amount": 99, "direction": "out", "category": "Home", "category_by": "you"}]}]}
        """#.utf8).write(to: file)
        _ = try await FamilyFile.load(file, into: engine)
        try await shows(["FUNDING OF FD 0015": ("Fixed deposit opened", false), "MADE-UP SHOP": ("Home", true)])
        let spent = try await store.categoryTotals(direction: "out", month: "2026-11", person: nil).map(\.total).reduce(0, +)
        XCTAssertEqual(spent, 99)

        let people = try await store.people()
        let usha = try XCTUnwrap(people.first { $0.name == "Usha Example" }).id
        let worth = try await Portfolio.snapshot(store: store, prices: engine.prices, person: usha).net
        XCTAssertEqual(worth, 60_000)
        let opening = try await saved("FUNDING OF FD 0015")
        _ = try await engine.setCategory(transaction: try XCTUnwrap(opening), category: "Other", rememberSimilar: false)
        let refiled = try await store.categoryTotals(direction: "out", month: "2026-11", person: nil).map(\.total).reduce(0, +)
        XCTAssertEqual(refiled, 40_099, "filed as Other, the same row counts as spending")
        let after = try await Portfolio.snapshot(store: store, prices: engine.prices, person: usha).net
        XCTAssertEqual(after, worth, "net worth is the same either way")
    }
}
