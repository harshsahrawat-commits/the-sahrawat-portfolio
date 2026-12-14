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
    /// (14 December 2026), which names only the deposit itself moving. Review round 1. Round 2: the deposit's own money
    /// coming back with its interest ("TRF FROM FD 0012 PRIN+INT") is the deposit matured, not Interest (check 2); a tax
    /// refund on a deposit stays Refunds; "FEES" alone is the app's school-fees word, so that row is Education. Round 3: a
    /// refund counts as Refunds only beside a tax or a charge, or as a cashback, and before the closing words, so "TDS
    /// REFUND ON FD CLOSURE" is a refund while "FD BOOKING REVERSAL" is the deposit's own money coming back.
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
                        ("2027-05-06", "TRF TO FD TAX SAVER 0013", 60_000, "out"),
                        // Review round 2: the deposit's own money coming back with its interest, refunds, and one row for
                        // each word the rules above rely on, so that taking any one of them out fails a row.
                        ("2027-05-07", "TRF FROM FD 0012 PRIN+INT", 50_000, "in"),
                        ("2027-05-07", "TRANSFER FROM FD 0012 PRINCIPAL AND INTEREST", 60_000, "in"),
                        ("2027-05-07", "TRF FROM FD 0013 WITH INT", 70_000, "in"),
                        ("2027-05-07", "TRANSFER FROM FD 0014 INTEREST", 80_000, "in"),
                        ("2027-05-07", "TERM DEPOSIT 0015 PRIN AND INT", 90_000, "in"),
                        ("2027-05-07", "FIXED DEPOSIT 0016 PRINCIPAL WITH INTEREST", 11_000, "in"),
                        ("2027-05-07", "FD LIQUIDATION WITH INTEREST 0016", 12_000, "in"),
                        ("2027-05-07", "FD REDEMPTION INCL INT 0017", 13_000, "in"),
                        ("2027-05-07", "TERM DEPOSIT REDEEMED WITH INT 0018", 14_000, "in"),
                        ("2027-05-07", "FD INT AND PRIN 0019", 15_000, "in"),
                        ("2027-05-07", "INT ON FD 0020 WITH PRINCIPAL", 16_000, "in"),
                        ("2027-05-07", "INTEREST ON FD 0021 AND PRIN", 17_000, "in"),
                        ("2027-05-07", "TDS REFUND ON FIXED DEPOSIT 0012", 25, "in"),
                        ("2027-05-07", "TDS REVERSAL FIXED DEPOSIT 0012", 35, "in"),
                        ("2027-05-07", "CASHBACK ON TERM DEPOSIT 0013", 45, "in"),
                        ("2027-05-08", "TDS ON TERM DEPOSIT 0012", 20, "out"),
                        ("2027-05-08", "CHARGE ON FIXED DEPOSIT 0020", 11, "out"),
                        ("2027-05-08", "CHARGES ON TERM DEPOSIT 0021", 12, "out"),
                        ("2027-05-08", "CHRG FIXED DEPOSIT 0022", 13, "out"),
                        ("2027-05-08", "PENAL AMT FIXED DEPOSIT 0023", 14, "out"),
                        ("2027-05-08", "PENALTY ON TERM DEPOSIT 0024", 15, "out"),
                        ("2027-05-08", "FEE ON FIXED DEPOSIT 0025", 16, "out"),
                        ("2027-05-08", "FEES TERM DEPOSIT 0026", 17, "out"),
                        ("2027-05-08", "GST ON FIXED DEPOSIT 0027", 18, "out"),
                        ("2027-05-08", "TRF TO TAX SAVINGS FIXED DEPOSIT 0013", 70_000, "out"),
                        ("2027-05-08", "TRF TO TAX SAVING FIXED DEPOSIT 0014", 80_000, "out"),
                        ("2027-05-08", "FD FUNDING 0030", 21_000, "out"),
                        ("2027-05-08", "TRANSFER TO FD 0031", 22_000, "out"),
                        ("2027-05-08", "FD BOOKING 0032", 23_000, "out"),
                        ("2027-05-07", "FD CLOSED 0033", 24_000, "in"),
                        ("2027-05-07", "FD MATURED 0034", 26_000, "in"),
                        ("2027-05-08", "UPI/DR/FD/MADE UP SHOP", 30, "out"),
                        // Review round 3: a refund of a tax or a charge on a deposit is a refund, even on a deposit that
                        // is closing; any other reversal is the deposit's own money coming back.
                        ("2027-05-09", "TDS REFUND ON FD CLOSURE 0012", 55, "in"),
                        ("2027-05-09", "REVERSAL OF FD PREMAT CLOSURE PENALTY", 65, "in"),
                        ("2027-05-09", "TAX REFUND ON TERM DEPOSIT 0041", 41, "in"),
                        ("2027-05-09", "CHARGE REVERSAL FIXED DEPOSIT 0042", 42, "in"),
                        ("2027-05-09", "CHARGES REFUND TERM DEPOSIT 0043", 43, "in"),
                        ("2027-05-09", "CHRG REVERSAL FIXED DEPOSIT 0044", 44, "in"),
                        ("2027-05-09", "PENAL REFUND TERM DEPOSIT 0045", 46, "in"),
                        ("2027-05-09", "FEE REFUND FIXED DEPOSIT 0047", 47, "in"),
                        ("2027-05-09", "FEES REVERSAL TERM DEPOSIT 0048", 48, "in"),
                        ("2027-05-09", "GST REVERSAL FIXED DEPOSIT 0049", 49, "in"),
                        ("2027-05-09", "FD BOOKING REVERSAL 0032", 23_000, "in"),
                        ("2027-05-09", "REVERSAL TRF TO FD 0013", 10_000, "in"),
                        ("2027-05-09", "FD FUNDING REVERSAL 0030", 21_000, "in"),
                        ("2027-05-09", "REFUND OF FD BOOKING 0036", 9_000, "in"),
                        // Review round 4: the refund check uses the same words as money spent on a deposit, so a tax-saver
                        // booking sent back is the deposit's own money, and a loan, EMI, overdraft or interest payment
                        // given back is a refund.
                        ("2027-05-10", "REVERSAL TRF TO TAX SAVER FIXED DEPOSIT 0012", 30_000, "in"),
                        ("2027-05-10", "REVERSAL TRF TO TAX SAVING FIXED DEPOSIT 0014", 12_000, "in"),
                        ("2027-05-10", "LOAN AGAINST FIXED DEPOSIT 0051 REVERSAL", 51, "in"),
                        ("2027-05-10", "TERM DEPOSIT EMI 0052 REVERSAL", 52, "in"),
                        ("2027-05-10", "OD AGAINST FIXED DEPOSIT 0053 REVERSAL", 53, "in"),
                        ("2027-05-10", "OVERDRAFT ON TERM DEPOSIT 0054 REFUND", 54, "in"),
                        ("2027-05-10", "INTEREST REVERSAL ON FIXED DEPOSIT 0056", 56, "in")])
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
        try await shows(["TRF FROM FD 0012 PRIN+INT": ("Fixed deposit matured", false),
                         "TRANSFER FROM FD 0012 PRINCIPAL AND INTEREST": ("Fixed deposit matured", false),
                         "TRF FROM FD 0013 WITH INT": ("Fixed deposit matured", false),
                         "TRANSFER FROM FD 0014 INTEREST": ("Fixed deposit matured", false),
                         "TERM DEPOSIT 0015 PRIN AND INT": ("Fixed deposit matured", false),
                         "FIXED DEPOSIT 0016 PRINCIPAL WITH INTEREST": ("Fixed deposit matured", false),
                         "FD LIQUIDATION WITH INTEREST 0016": ("Fixed deposit matured", false),
                         "FD REDEMPTION INCL INT 0017": ("Fixed deposit matured", false),
                         "TERM DEPOSIT REDEEMED WITH INT 0018": ("Fixed deposit matured", false),
                         "FD INT AND PRIN 0019": ("Fixed deposit matured", false),
                         "INT ON FD 0020 WITH PRINCIPAL": ("Fixed deposit matured", false),
                         "INTEREST ON FD 0021 AND PRIN": ("Fixed deposit matured", false),
                         "TDS REFUND ON FIXED DEPOSIT 0012": ("Refunds", true),
                         "TDS REVERSAL FIXED DEPOSIT 0012": ("Refunds", true),
                         "CASHBACK ON TERM DEPOSIT 0013": ("Refunds", true),
                         "TDS ON TERM DEPOSIT 0012": ("Taxes", true),
                         "CHARGE ON FIXED DEPOSIT 0020": ("Other", true),
                         "CHARGES ON TERM DEPOSIT 0021": ("Fees and charges", true),
                         "CHRG FIXED DEPOSIT 0022": ("Fees and charges", true),
                         "PENAL AMT FIXED DEPOSIT 0023": ("Other", true),
                         "PENALTY ON TERM DEPOSIT 0024": ("Fees and charges", true),
                         "FEE ON FIXED DEPOSIT 0025": ("Fees and charges", true),
                         "FEES TERM DEPOSIT 0026": ("Education", true),
                         "GST ON FIXED DEPOSIT 0027": ("Fees and charges", true),
                         "TRF TO TAX SAVINGS FIXED DEPOSIT 0013": ("Fixed deposit opened", false),
                         "TRF TO TAX SAVING FIXED DEPOSIT 0014": ("Fixed deposit opened", false),
                         "FD FUNDING 0030": ("Fixed deposit opened", false),
                         "TRANSFER TO FD 0031": ("Fixed deposit opened", false),
                         "FD BOOKING 0032": ("Fixed deposit opened", false),
                         "FD CLOSED 0033": ("Fixed deposit matured", false),
                         "FD MATURED 0034": ("Fixed deposit matured", false),
                         "UPI/DR/FD/MADE UP SHOP": ("Other", true)])
        try await shows(["TDS REFUND ON FD CLOSURE 0012": ("Refunds", true),
                         "REVERSAL OF FD PREMAT CLOSURE PENALTY": ("Refunds", true),
                         "TAX REFUND ON TERM DEPOSIT 0041": ("Refunds", true),
                         "CHARGE REVERSAL FIXED DEPOSIT 0042": ("Refunds", true),
                         "CHARGES REFUND TERM DEPOSIT 0043": ("Refunds", true),
                         "CHRG REVERSAL FIXED DEPOSIT 0044": ("Refunds", true),
                         "PENAL REFUND TERM DEPOSIT 0045": ("Refunds", true),
                         "FEE REFUND FIXED DEPOSIT 0047": ("Refunds", true),
                         "FEES REVERSAL TERM DEPOSIT 0048": ("Refunds", true),
                         "GST REVERSAL FIXED DEPOSIT 0049": ("Refunds", true),
                         "FD BOOKING REVERSAL 0032": ("Fixed deposit matured", false),
                         "REVERSAL TRF TO FD 0013": ("Fixed deposit matured", false),
                         "FD FUNDING REVERSAL 0030": ("Fixed deposit matured", false),
                         "REFUND OF FD BOOKING 0036": ("Fixed deposit matured", false),
                         "REVERSAL TRF TO TAX SAVER FIXED DEPOSIT 0012": ("Fixed deposit matured", false),
                         "REVERSAL TRF TO TAX SAVING FIXED DEPOSIT 0014": ("Fixed deposit matured", false),
                         "LOAN AGAINST FIXED DEPOSIT 0051 REVERSAL": ("Refunds", true),
                         "TERM DEPOSIT EMI 0052 REVERSAL": ("Refunds", true),
                         "OD AGAINST FIXED DEPOSIT 0053 REVERSAL": ("Refunds", true),
                         "OVERDRAFT ON TERM DEPOSIT 0054 REFUND": ("Refunds", true),
                         "INTEREST REVERSAL ON FIXED DEPOSIT 0056": ("Refunds", true)])
        try await adds("in", "2027-05", to: 2_351)
        try await adds("out", "2027-05", to: 10_556)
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
