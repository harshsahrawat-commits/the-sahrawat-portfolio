import XCTest
@testable import TSPCore

/// Money moved between the family's own accounts is "Transferred money between family members", neither spending nor
/// income, told by each row's own words and never by pairing amounts and dates (Harsh, 13 December 2026). The checks are
/// the ones sent for Harsh with the plan; made-up people, banks, numbers and amounts only.
final class FamilyTransfersTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var me = 0, mother = 0, sister = 0
    var mine = 0, hers = 0, sisters = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        me = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        mother = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up")
        sister = try await store.add("people", ["name": "Tara Testkumar", "label": "Sister", "sort": 2], label: "made up")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A bank account for one person, with a made-up number from scripts/made-up-values.txt.
    @discardableResult
    func account(_ person: Int, _ number: String) async throws -> Int {
        try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "number": .string(number),
                                         "person_id": .from(person)], label: "made up")
    }

    func addAccounts() async throws {
        mine = try await account(me, "000011112222")
        hers = try await account(mother, "000033334444")
        sisters = try await account(sister, "000000001111")
    }

    var n = 0
    /// One row in an account, as a statement already read left it: sorted by the built-in words, not yet checked for
    /// transfers.
    @discardableResult
    func row(_ account: Int, _ date: String, _ words: String, _ amount: Double, _ direction: String) async throws -> Int {
        n += 1
        let sorted = Categorizer(rules: []).categorize(description: words, direction: direction)
        return try await store.add("transactions", ["account_id": .from(account), "date": .string(date), "description": .string(words),
                                                    "amount": .number(amount), "direction": .string(direction),
                                                    "category": .string(sorted.category), "category_by": .string(sorted.by),
                                                    "dedup_key": .string("t\(n)")], label: "made up")
    }

    func saved(_ words: String) async throws -> BankTransaction? {
        try await store.transactions(person: nil).first { $0.description == words }
    }

    /// What the Spending (out) or Income (in) page adds up for one month.
    func total(_ direction: String, _ month: String, _ person: Int?) async throws -> Double {
        try await store.categoryTotals(direction: direction, month: month, person: person).map(\.total).reduce(0, +)
    }

    /// Checks what the Spending ("out") or Income ("in") page adds up for one month, for one person or everyone (nil).
    func adds(_ direction: String, _ month: String, _ person: Int?, to want: Double, _ why: String = "",
              file: StaticString = #filePath, line: UInt = #line) async throws {
        let got = try await total(direction, month, person)
        XCTAssertEqual(got, want, why, file: file, line: line)
    }

    /// Checks each saved row's transfer mark: true for money moved within the family, false for money that still counts
    /// as spending or income.
    func marks(_ want: KeyValuePairs<String, Bool>, file: StaticString = #filePath, line: UInt = #line) async throws {
        let rows = try await store.transactions(person: nil)
        for (words, marked) in want {
            XCTAssertEqual(rows.first { $0.description == words }?.isTransfer, marked, words, file: file, line: line)
        }
    }

    /// Reads one made-up bank statement for a person the way a read file is saved, with Harsh's remembered categories,
    /// then runs the transfer check that follows every read.
    func read(_ person: Int, ref: String, _ rows: [(date: String, words: String, amount: Double, direction: String)]) async throws {
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": .string(rows.last?.date ?? "2026-12-31"),
            "accounts": [["ref": .string(ref), "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": .array(rows.map { r -> JSONValue in
                ["account_ref": .string(ref), "date": .string(r.date), "description": .string(r.words), "amount": .number(r.amount),
                 "direction": .string(r.direction)]
            }),
        ]
        let people = try await store.people()
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        _ = try await engine.db.batch("Read a made-up statement", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: nil,
                               documentPerson: person, source: "upload").apply(statement)
        }
        try await engine.markTransfers()
    }

    /// Check 1: "Mom's row "NEFT TO HARSH" (in full) on 5 Dec 2026 is labelled "Transferred money between family members"
    /// and counts in neither her spending nor Harsh's income, even before Harsh's own statement is in TSP."
    func testMomsTransferToHarshIsLabelledAndCountsNowhereBeforeHisStatementArrives() async throws {
        let hers = try await account(mother, "000033334444")
        try await row(hers, "2026-12-05", "NEFT TO ROHAN TESTKUMAR", 10_000, "out")
        try await row(hers, "2026-12-07", "POS MADE UP GROCERY STORE", 1_500, "out")
        try await engine.markTransfers()

        let moved = try await saved("NEFT TO ROHAN TESTKUMAR")
        XCTAssertEqual(moved?.isTransfer, true)
        XCTAssertEqual(moved?.category, "Transfer")
        XCTAssertEqual(FamilyTransfers.shown(moved?.category), "Transferred money between family members")
        try await adds("out", "2026-12", mother, to: 1_500, "only the groceries are Mom's spending")
        try await adds("in", "2026-12", me, to: 0)
        try await adds("out", "2026-12", nil, to: 1_500)
        // Undo puts the row back as it was.
        let v4 = try await store.batches().first { $0.label == "Marked transfers between family members" }
        let mark = try XCTUnwrap(v4)
        _ = try await store.undo(batch: mark.id)
        try await marks(["NEFT TO ROHAN TESTKUMAR": false])
    }

    /// Check 2: "Harsh's row with Mom's name, its surname cut short by the bank, is labelled the same." Only a
    /// family member's full name counts (Harsh, 13 December 2026: "only look out for the following names", naming the
    /// three of them in full), so her first name alone, with or without a helper's UPI id beside it, does not.
    func testMomsNameCutShortByTheBankIsStillAFamilyTransfer() async throws {
        try await addAccounts()
        try await row(mine, "2026-12-05", "NEFT CR/MADE UP BANK/MEERA TESTKU/household", 10_000, "in")
        try await row(mine, "2026-12-06", "UPI/CR/MEERA/maid@okaxis", 2_000, "in")
        try await row(mine, "2026-12-07", "NEFT FROM MEERA", 1_000, "in")
        try await engine.markTransfers()
        try await marks(["NEFT CR/MADE UP BANK/MEERA TESTKU/household": true,
                         "UPI/CR/MEERA/maid@okaxis": false,  // a first name beside someone else's UPI id
                         "NEFT FROM MEERA": false])  // her first name alone
        try await adds("in", "2026-12", me, to: 3_000, "the two rows that don't name her in full")
    }

    /// Check 3: "A row naming the last four digits of the sister's account is a family transfer." Four digits on their
    /// own, in a reference number, are not.
    func testARowShowingTheSistersAccountNumberIsAFamilyTransfer() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "IMPS/P2A/TO A/C XXXXXXXX1111/gift", 5_000, "out")
        try await row(hers, "2026-12-06", "TRANSFER TO 000000001111", 3_000, "out")
        try await row(hers, "2026-12-07", "UPI/REF 1111/MADE UP SHOP", 700, "out")
        try await engine.markTransfers()
        try await marks(["IMPS/P2A/TO A/C XXXXXXXX1111/gift": true, "TRANSFER TO 000000001111": true, "UPI/REF 1111/MADE UP SHOP": false])
        try await adds("out", "2026-12", mother, to: 700)
    }

    /// Check 4: "Mom and the sister each sending Harsh the same amount the same day are judged by their own words, never
    /// paired by amount." So a payment to Harsh from someone outside the family that day stays his income.
    func testSameAmountsOnTheSameDayAreJudgedByTheirOwnWords() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "NEFT TO ROHAN TESTKUMAR", 5_000, "out")
        try await row(sisters, "2026-12-05", "IMPS/P2A/ROHAN TESTKUMAR/rent", 5_000, "out")
        try await row(mine, "2026-12-05", "UPI/CR/RAMU KUMAR/ramu@okaxis", 5_000, "in")
        try await engine.markTransfers()
        try await marks(["NEFT TO ROHAN TESTKUMAR": true,
                         "IMPS/P2A/ROHAN TESTKUMAR/rent": true,  // rent paid to family is a transfer
                         "UPI/CR/RAMU KUMAR/ramu@okaxis": false])
        try await adds("in", "2026-12", me, to: 5_000, "Ramu's payment is Harsh's income")
        try await adds("out", "2026-12", nil, to: 0)
    }

    /// Check 6: "Once Harsh files one row as a family transfer, the next similar row stays out of spending and income
    /// too" (issue #124). A row he filed as "Transfer" before this fix gets the mark as well.
    func testARowHarshFiledAsATransferTeachesTheNextOne() async throws {
        try await read(mother, ref: "000033334444", [("2026-12-05", "NEFT/M TESTKUMAR/SBIN/household", 3_000, "out")])
        let v22 = try await saved("NEFT/M TESTKUMAR/SBIN/household")
        let first = try XCTUnwrap(v22)
        XCTAssertFalse(first.isTransfer, "an initial alone doesn't name anyone in the family")
        _ = try await engine.setCategory(transaction: first, category: "Transfer", rememberSimilar: true)
        try await adds("out", "2026-12", mother, to: 0)
        // History says it in Harsh's words too (the Mac check of 13 December 2026 found "Category: Transfer" there).
        let filed = try await store.batches().first?.label
        XCTAssertEqual(filed, "Category: Transferred money between family members")

        try await read(mother, ref: "000033334444", [("2027-01-05", "NEFT/M TESTKUMAR/SBIN/household", 3_000, "out")])
        let next = try await store.transactions(person: nil).first { $0.date == "2027-01-05" }
        XCTAssertEqual(next?.category, "Transfer")
        XCTAssertEqual(next?.categoryBy, "you", "it follows Harsh's own choice")
        XCTAssertEqual(next?.isTransfer, true)
        try await adds("out", "2027-01", mother, to: 0)

        // A row filed as "Transfer" that missed the mark (as rows read before this fix did) gets it from the next check,
        // when it comes from the same place as the row Harsh filed. Changed in review round 1 of pull request 142 (13
        // December 2026, finding 2 there): a row an older version filed only because his remembered words turned up inside
        // its own ("SAM TESTKUMAR TRADERS" holds "M TESTKUMAR") keeps counting, as it did then. A row whose category is
        // "Transfer" from the app's own words gets the mark too, as everywhere in the app.
        let account = try XCTUnwrap(next?.accountId)
        for (words, amount, by) in [("NEFT/M TESTKUMAR/HDFC/rent", 1_200.0, "you"), ("NEFT/SAM TESTKUMAR TRADERS", 800, "you"),
                                    ("NEFT/AUNT/SBIN", 500, "rule")] {
            try await store.add("transactions", ["account_id": .from(account), "date": "2027-01-09", "description": .string(words),
                                                 "amount": .number(amount), "direction": "out", "category": "Transfer",
                                                 "category_by": .string(by), "dedup_key": .string("old \(words)")], label: "made up")
        }
        try await engine.markTransfers()
        try await marks(["NEFT/M TESTKUMAR/HDFC/rent": true, "NEFT/SAM TESTKUMAR TRADERS": false, "NEFT/AUNT/SBIN": true])
        let fixed = try await saved("NEFT/M TESTKUMAR/HDFC/rent")
        XCTAssertEqual(fixed?.categoryBy, "you")
        try await adds("out", "2027-01", mother, to: 800)
    }

    /// Check 7: "Mom's salary stays her income." Her own name on her own account's rows doesn't make them transfers.
    func testMomsSalaryStaysHerIncome() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-01", "SALARY CREDIT MEERA TESTKUMAR", 60_000, "in")
        try await row(hers, "2026-12-02", "NEFT CR/PENSION/MEERA TESTKUMAR", 25_000, "in")
        try await row(hers, "2026-12-05", "NEFT TO TARA TESTKUMAR", 8_000, "out")
        try await engine.markTransfers()
        let v26 = try await saved("SALARY CREDIT MEERA TESTKUMAR")?.category
        XCTAssertEqual(v26, "Salary")
        try await marks(["SALARY CREDIT MEERA TESTKUMAR": false, "NEFT CR/PENSION/MEERA TESTKUMAR": false,
                         "NEFT TO TARA TESTKUMAR": true])  // what she sends on to her daughter
        try await adds("in", "2026-12", mother, to: 85_000)
        try await adds("in", "2026-12", nil, to: 85_000)
        try await adds("out", "2026-12", nil, to: 0)
    }

    // The builder's self-check of 13 December 2026 found five ways the first version of these rules went wrong. Each
    // test below fails on that version.

    /// "A payment to an insurer or a school that names someone in the family stays spending": the name says whose policy
    /// or fees it was, not that the money went to them.
    func testAPaymentToAnInsurerOrSchoolThatNamesFamilyStaysSpending() async throws {
        try await addAccounts()
        try await row(mine, "2026-12-05", "LIC PREMIUM/MEERA TESTKUMAR/POLICY 123", 20_000, "out")
        try await row(mine, "2026-12-06", "SCHOOL FEES TARA TESTKUMAR", 15_000, "out")
        try await row(mine, "2026-12-07", "NEFT TO TARA TESTKUMAR", 5_000, "out")
        try await engine.markTransfers()
        let premium = try await saved("LIC PREMIUM/MEERA TESTKUMAR/POLICY 123")
        XCTAssertEqual(premium?.isTransfer, false)
        XCTAssertEqual(premium?.category, "Insurance")
        let fees = try await saved("SCHOOL FEES TARA TESTKUMAR")
        XCTAssertEqual(fees?.isTransfer, false)
        XCTAssertEqual(fees?.category, "Education")
        try await marks(["NEFT TO TARA TESTKUMAR": true])  // money sent to his sister herself
        try await adds("out", "2026-12", me, to: 35_000)
    }

    /// "Money Harsh moves between his own two banks, which print only his name, is a transfer on both sides", while a
    /// salary paid to him by name stays his income.
    func testMoneyBetweenHarshsOwnTwoBanksIsATransfer() async throws {
        try await addAccounts()
        let second = try await store.add("accounts", ["kind": "bank", "institution": "Other Made Up Bank", "number": "001234561234",
                                                      "person_id": .from(me)], label: "made up")
        try await row(mine, "2026-12-05", "NEFT DR/KKBK0000/ROHAN TESTKUMAR", 50_000, "out")
        try await row(second, "2026-12-05", "NEFT CR/HDFC0000/ROHAN TESTKUMAR", 50_000, "in")
        try await row(second, "2026-12-01", "NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR", 80_000, "in")
        try await engine.markTransfers()
        try await marks(["NEFT DR/KKBK0000/ROHAN TESTKUMAR": true, "NEFT CR/HDFC0000/ROHAN TESTKUMAR": true,
                         "NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR": false])  // his employer is named too
        try await adds("out", "2026-12", me, to: 0)
        try await adds("in", "2026-12", nil, to: 80_000, "only the salary came in from outside")
    }

    /// "Paying a family card's bill counts the spending once": the card's purchases are the spending, and the bill paid
    /// from the bank, with the card's own "payment received" line, is money moved between the family's accounts. A
    /// refund on the card stays a refund.
    func testPayingAFamilyCardsBillCountsTheSpendingOnce() async throws {
        try await addAccounts()
        let card = try await store.add("accounts", ["kind": "card", "institution": "Made Up Card Bank", "number": "0012345678",
                                                    "person_id": .from(me)], label: "made up")
        try await row(mine, "2026-12-10", "CC PAYMENT XXXXXX5678", 30_000, "out")
        try await row(card, "2026-11-20", "MADE UP STORE PURCHASE", 30_000, "out")
        try await row(card, "2026-12-10", "PAYMENT RECEIVED THANK YOU", 30_000, "in")
        try await row(card, "2026-12-12", "REFUND MADE UP STORE", 500, "in")
        try await engine.markTransfers()
        try await marks(["CC PAYMENT XXXXXX5678": true, "PAYMENT RECEIVED THANK YOU": true, "REFUND MADE UP STORE": false])
        try await adds("out", "2026-12", nil, to: 0, "the bill is not spent twice")
        try await adds("out", "2026-11", nil, to: 30_000, "the purchase is the spending")
        try await adds("in", "2026-12", nil, to: 500, "only the refund is money in")
    }

    // The check in the running app on 13 December 2026 found two more ways a family move was missed. Each test below
    // fails on the version it checked.

    /// "A name the bank splits with a stray space still counts": Mom's bank printing her own name twice, the second time
    /// as "TEST KUMAR", is a move between her own banks, and "TES TKUMAR" in a row to her daughter is still Tara's full
    /// name. A split that doesn't make a family name back ("KUM AR TRADERS") changes nothing.
    func testANameSplitByAStraySpaceStillCounts() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "NEFT CR/MEERA TESTKUMAR/MEERA TEST KUMAR", 40_000, "in")
        try await row(hers, "2026-12-06", "IMPS/TARA TES TKUMAR", 6_000, "out")
        try await row(hers, "2026-12-07", "NEFT CR/MEERA TESTKUMAR/KUM AR TRADERS", 9_000, "in")
        try await engine.markTransfers()
        try await marks(["NEFT CR/MEERA TESTKUMAR/MEERA TEST KUMAR": true,  // her own name twice, nothing else
                         "IMPS/TARA TES TKUMAR": true,
                         "NEFT CR/MEERA TESTKUMAR/KUM AR TRADERS": false])  // a payer outside the family is named too
        try await adds("in", "2026-12", mother, to: 9_000)
        try await adds("out", "2026-12", mother, to: 0)
    }

    /// "A cheque between Mom's own two banks, with only her name on it, is a transfer on both sides": cheque and clearing
    /// words say how the money moved, not who else is involved. A cheque from a payer outside the family stays income.
    func testAChequeBetweenMomsOwnBanksIsATransfer() async throws {
        try await addAccounts()
        let second = try await store.add("accounts", ["kind": "bank", "institution": "Other Made Up Bank", "number": "001234561234",
                                                      "person_id": .from(mother)], label: "made up")
        try await row(hers, "2026-12-05", "CHQ PAID/CLG/MEERA TESTKUMAR", 70_000, "out")
        try await row(second, "2026-12-07", "CHQ DEP/CTS INWARD/MEERA TESTKUMAR", 70_000, "in")
        try await row(second, "2026-12-08", "CHEQUE DEPOSIT/MADE UP TRADERS/MEERA TESTKUMAR", 12_000, "in")
        try await engine.markTransfers()
        try await marks(["CHQ PAID/CLG/MEERA TESTKUMAR": true, "CHQ DEP/CTS INWARD/MEERA TESTKUMAR": true,
                         "CHEQUE DEPOSIT/MADE UP TRADERS/MEERA TESTKUMAR": false])  // a cheque from a payer outside the family
        try await adds("in", "2026-12", mother, to: 12_000)
        try await adds("out", "2026-12", mother, to: 0)
    }

    /// Check 5: ""UPI/RAMU SWEEPER" and "PAID TO SELF HELP GROUP" stay spending; "AUTO SWEEP" and "SELF TRANSFER" are
    /// transfers" (issue #130), when the statement is read and after the check that follows.
    func testTransferWordsCountOnlyAsWholeWords() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "UPI/RAMU SWEEPER/CLEANING", 2_000, "out"),
            ("2026-12-04", "UPI/PAID TO SELF HELP GROUP", 700, "out"),
            ("2026-12-05", "AUTO SWEEP TO FD", 50_000, "out"),
            ("2026-12-06", "SELF TRANSFER TO OWN ACCOUNT", 9_000, "out"),
        ])
        try await marks(["UPI/RAMU SWEEPER/CLEANING": false, "UPI/PAID TO SELF HELP GROUP": false,
                         "AUTO SWEEP TO FD": true, "SELF TRANSFER TO OWN ACCOUNT": true])
        for words in ["AUTO SWEEP TO FD", "SELF TRANSFER TO OWN ACCOUNT"] {
            let v20 = try await saved(words)?.category
            XCTAssertEqual(v20, "Transfer", words)
        }
        try await adds("out", "2026-12", mother, to: 2_700)
        XCTAssertFalse(Importer.looksLikeTransfer("UPI/RAMU SWEEPER/CLEANING"))
        XCTAssertFalse(Importer.looksLikeTransfer("UPI/PAID TO SELF HELP GROUP"))
        XCTAssertTrue(Importer.looksLikeTransfer("AUTO SWEEP"))
        XCTAssertTrue(Importer.looksLikeTransfer("IMPS-SELF TRANSFER-123"))
        XCTAssertTrue(Importer.looksLikeTransfer("TRF TO OWN A/C"))
    }

    /// "Self and sweep words run together still count": "AUTOSWEEP", "SWEEPOUT" and "IMPS/SELFTRANSFER" are transfers;
    /// "SWEEPERS" is not.
    func testTransferWordsRunTogetherStillCount() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "AUTOSWEEP TO TD 1234", 50_000, "out"),
            ("2026-12-04", "SWEEPOUT TO FD", 20_000, "out"),
            ("2026-12-05", "IMPS/SELFTRANSFER/123", 9_000, "out"),
            ("2026-12-06", "UPI/MADE UP SWEEPERS/CLEANING", 1_000, "out"),
        ])
        try await marks(["AUTOSWEEP TO TD 1234": true, "SWEEPOUT TO FD": true, "IMPS/SELFTRANSFER/123": true,
                         "UPI/MADE UP SWEEPERS/CLEANING": false])
        try await adds("out", "2026-12", mother, to: 1_000)
    }

    /// "The words in their usual forms still count": "OWN ACCOUNTS", "SELF TRANSFERRED", a number stuck to a word
    /// ("SELF TRANSFER123", "AUTOSWEEP001234"), and the shorter forms banks print ("OWN A/C", "SELFTRF") are transfers, as
    /// they were before the words had to be whole (self-check of the pull request for issue #130).
    func testTransferWordsInTheirUsualFormsStillCount() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "NEFT/TRANSFER BETWEEN OWN ACCOUNTS", 50_000, "out"),
            ("2026-12-04", "IMPS/SELF TRANSFERRED", 9_000, "out"),
            ("2026-12-05", "SELF TRANSFER123", 8_000, "out"),
            ("2026-12-06", "AUTOSWEEP001234", 20_000, "out"),
            ("2026-12-07", "IMPS/OWN A/C 1234", 7_000, "out"),
            ("2026-12-08", "UPI/SELFTRF/99", 6_000, "out"),
            ("2026-12-09", "POS MADE UP GROCERY STORE", 1_500, "out"),
        ])
        try await marks(["NEFT/TRANSFER BETWEEN OWN ACCOUNTS": true, "IMPS/SELF TRANSFERRED": true, "SELF TRANSFER123": true,
                         "AUTOSWEEP001234": true, "IMPS/OWN A/C 1234": true, "UPI/SELFTRF/99": true,
                         "POS MADE UP GROCERY STORE": false])
        try await adds("out", "2026-12", mother, to: 1_500)
    }

    /// "A payee whose name starts with SELF or holds SWEEP stays spending": "PAID TO SELF DRIVE CARS", "PAID TO SELF
    /// STORAGE HUB", "PAID TO SELF-HELP GROUP", "CLEANSWEEP SERVICES", "CLEAN SWEEP FACILITY" and "SWEEP SMART" (after a
    /// reference number, "DR" or "TO") are payments to businesses; "NEFT TO SELF", "TO SELF A/C", "TO SELF" before a bank's
    /// word or a number, and a sweep before a bank's word stay transfers (the same mistake as issue #130, found in the
    /// self-check and in review round 1).
    func testAPayeeWhoseNameStartsWithSelfOrHoldsSweepStaysSpending() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "UPI/PAID TO SELF DRIVE CARS", 3_000, "out"),
            ("2026-12-04", "UPI/PAID TO SELF STORAGE HUB", 1_500, "out"),
            ("2026-12-05", "UPI/CLEANSWEEP SERVICES/HOME", 2_500, "out"),
            ("2026-12-06", "UPI/CLEAN SWEEP FACILITY", 500, "out"),
            ("2026-12-07", "NEFT TO SELF", 10_000, "out"),
            ("2026-12-08", "TRF TO SELF A/C 1234", 4_000, "out"),
            ("2026-12-09", "IMPS TO SELF SBIN 4455", 3_500, "out"),
            ("2026-12-10", "SWEEP IN FROM FD", 25_000, "in"),
            ("2026-12-11", "TO TRANSFER-UPI/DR/412345678901/SWEEP SMART/YESB/Cleaning", 1_200, "out"),
            ("2026-12-12", "UPI/PAID TO SWEEP SMART", 800, "out"),
            ("2026-12-13", "UPI/PAID TO SELF-HELP GROUP", 300, "out"),
        ])
        try await marks(["UPI/PAID TO SELF DRIVE CARS": false, "UPI/PAID TO SELF STORAGE HUB": false,
                         "UPI/CLEANSWEEP SERVICES/HOME": false, "UPI/CLEAN SWEEP FACILITY": false,
                         "TO TRANSFER-UPI/DR/412345678901/SWEEP SMART/YESB/Cleaning": false, "UPI/PAID TO SWEEP SMART": false,
                         "UPI/PAID TO SELF-HELP GROUP": false,
                         "NEFT TO SELF": true, "TRF TO SELF A/C 1234": true, "IMPS TO SELF SBIN 4455": true, "SWEEP IN FROM FD": true])
        try await adds("out", "2026-12", mother, to: 9_800)
        try await adds("in", "2026-12", mother, to: 0)
    }

    /// "A move to the holder's own account counts whatever the bank prints after TO SELF": a masked number, an account or
    /// deposit word, a bank's branch code, or nothing more in that part of the row (a UPI id or the holder's own name comes
    /// after the "/"); and a sweep with TRANSFER after it or REVERSE before it. Each was a transfer before the words had to
    /// be whole (review of the pull request for issue #130, round 1).
    func testAMoveToTheHoldersOwnAccountCountsWhateverFollowsToSelf() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "IMPS TO SELF XXXXXX1234", 5_000, "out"),
            ("2026-12-04", "NEFT TO SELF ACCT 1234", 6_000, "out"),
            ("2026-12-05", "TRF TO SELF FD 1234", 50_000, "out"),
            ("2026-12-06", "IMPS TO SELF ICIC0001234", 7_000, "out"),
            ("2026-12-07", "UPI/412345678901/TO SELF/meera@okicici/ICICI", 8_000, "out"),
            ("2026-12-08", "IMPS/TO SELF/MEERA TESTKUMAR", 9_000, "out"),
            ("2026-12-09", "SWEEP TRANSFER TO FD 0012", 25_000, "out"),
            ("2026-12-10", "REVERSE SWEEP", 25_000, "in"),
            ("2026-12-11", "POS MADE UP GROCERY STORE", 1_500, "out"),
        ])
        try await marks(["IMPS TO SELF XXXXXX1234": true, "NEFT TO SELF ACCT 1234": true, "TRF TO SELF FD 1234": true,
                         "IMPS TO SELF ICIC0001234": true, "UPI/412345678901/TO SELF/meera@okicici/ICICI": true,
                         "IMPS/TO SELF/MEERA TESTKUMAR": true, "SWEEP TRANSFER TO FD 0012": true, "REVERSE SWEEP": true,
                         "POS MADE UP GROCERY STORE": false])
        try await adds("out", "2026-12", mother, to: 1_500)
        try await adds("in", "2026-12", mother, to: 0)
    }

    /// "Each way of writing the words that the pull request names has a row of its own": "TO SELF" before a number or an
    /// account word ("SAVINGS" too), a number after "SWEEP", "OWNAC", "TOSELF", "OWNACCOUNT", "SWEEPIN" and "SWEEPTRF" run
    /// together, "A/C" with a space, a number or a mask after it, each of the marks a bank divides a row with ("/", "*",
    /// "|", ":", a backslash), and the words joined by a dash ("TO-SELF", "SELF-TRANSFER"), which Harsh counts as the same
    /// words (13 December 2026: "Yes that's okay"). Each row is the only one that a slip in its own rule would turn back
    /// into spending (review rounds 1 and 2).
    func testEachWayOfWritingTheTransferWordsHasItsOwnRow() async throws {
        try await read(mother, ref: "000033334444", [
            ("2026-12-03", "NEFT TO SELF 1234", 1_000, "out"),
            ("2026-12-04", "NEFT TO SELF ACCOUNT", 2_000, "out"),
            ("2026-12-05", "SWEEP 0012", 3_000, "out"),
            ("2026-12-06", "IMPS/OWNAC/1", 4_000, "out"),
            ("2026-12-07", "SWEEPIN FROM FD", 5_000, "in"),
            ("2026-12-08", "IMPS/SELF A/C 1234", 6_000, "out"),
            ("2026-12-09", "NEFT/TO-SELF", 7_000, "out"),
            ("2026-12-10", "IMPS/SELF-TRANSFER/123", 8_000, "out"),
            ("2026-12-11", "POS MADE UP GROCERY STORE", 1_500, "out"),
            ("2026-12-12", "IMPS/SELF A/C1234", 9_000, "out"),
            ("2026-12-13", "IMPS/OWN A/C1234", 10_000, "out"),
            ("2026-12-14", "IMPS/SELF A/CXXXX1234", 11_000, "out"),
            ("2026-12-15", "IMPS*TO SELF*MEERA TESTKUMAR", 12_000, "out"),
            ("2026-12-16", "IMPS|TO SELF|MEERA TESTKUMAR", 13_000, "out"),
            ("2026-12-17", "IMPS:TO SELF:MEERA TESTKUMAR", 14_000, "out"),
            ("2026-12-18", "IMPS\\TO SELF\\MEERA TESTKUMAR", 15_000, "out"),
            ("2026-12-19", "IMPS/TOSELF/1", 16_000, "out"),
            ("2026-12-20", "IMPS/OWNACCOUNT/1", 17_000, "out"),
            ("2026-12-21", "NEFT TO SELF SAVINGS", 18_000, "out"),
            ("2026-12-22", "SWEEPTRF 0012", 19_000, "out"),
        ])
        try await marks(["NEFT TO SELF 1234": true, "NEFT TO SELF ACCOUNT": true, "SWEEP 0012": true, "IMPS/OWNAC/1": true,
                         "SWEEPIN FROM FD": true, "IMPS/SELF A/C 1234": true, "NEFT/TO-SELF": true, "IMPS/SELF-TRANSFER/123": true,
                         "IMPS/SELF A/C1234": true, "IMPS/OWN A/C1234": true, "IMPS/SELF A/CXXXX1234": true,
                         "IMPS*TO SELF*MEERA TESTKUMAR": true, "IMPS|TO SELF|MEERA TESTKUMAR": true,
                         "IMPS:TO SELF:MEERA TESTKUMAR": true, "IMPS\\TO SELF\\MEERA TESTKUMAR": true, "IMPS/TOSELF/1": true,
                         "IMPS/OWNACCOUNT/1": true, "NEFT TO SELF SAVINGS": true, "SWEEPTRF 0012": true,
                         "POS MADE UP GROCERY STORE": false])
        try await adds("out", "2026-12", mother, to: 1_500)
        try await adds("in", "2026-12", mother, to: 0)
    }

    /// "One X before an account's last four digits is not its number": "UPI/TAX1111" is not the sister's account.
    func testOneXBeforeFourDigitsIsNotAnAccountNumber() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "UPI/TAX1111/MADE UP SHOP", 400, "out")
        try await engine.markTransfers()
        try await marks(["UPI/TAX1111/MADE UP SHOP": false])
    }

    // Review round 1 of pull request 142 (13 December 2026) found these. Each check below fails on the version it read.
    // The first ones judge rows in memory, by the rules alone: Rohan's bank (1), Meera's (2), Tara's (3) and Rohan's card (4).

    func family(mom: String = "Meera Testkumar") -> FamilyTransfers.Family {
        .init(members: [.init(personId: 1, name: "Rohan Testkumar"), .init(personId: 2, name: mom), .init(personId: 3, name: "Tara Testkumar")],
              accounts: [.init(id: 1, personId: 1, number: "000011112222", institution: "Made Up Bank"),
                         .init(id: 2, personId: 2, number: "000033334444", institution: "Made Up Bank"),
                         .init(id: 3, personId: 3, number: "000000001111", institution: "Made Up Bank"),
                         .init(id: 4, personId: 1, number: "0012345678", kind: "card", institution: "Made Up Card Bank"),
                         .init(id: 5, personId: nil, number: nil, institution: "Made Up Bank")])
    }

    /// Checks whether each row, sorted by the built-in words first as a read row is, is a family transfer.
    func judge(_ family: FamilyTransfers.Family, _ rows: [(account: Int, words: String, direction: String, transfer: Bool)],
               file: StaticString = #filePath, line: UInt = #line) {
        for r in rows {
            let category = Categorizer(rules: []).categorize(description: r.words, direction: r.direction).category
            XCTAssertEqual(FamilyTransfers.isFamilyTransfer(r.words, accountId: r.account, direction: r.direction, category: category,
                                                           family: family), r.transfer, r.words, file: file, line: line)
        }
    }

    /// "A full name is the first name and the surname side by side": a payer outside the family who shares Mom's first
    /// name, beside Harsh's own name (cut short or not, with "/" or spaces between), or a shop named after the sister
    /// stays income, also when Harsh is printed with an initial; Mom's or the sister's full name before or after Harsh's
    /// own, or Mom's with her surname first, is her. With Mom saved as "Meera Devi Testkumar", a helper called Meera Devi,
    /// a Meera Rani Testkumar or "MEERA T" isn't her either; her name with or without her middle name or its initial is,
    /// and so is a Mom saved as "Meera Rani Testkumar" whose middle initial is Harsh's initial.
    func testAFullNameIsTheFirstNameAndTheSurnameSideBySide() {
        judge(family(), [(1, "NEFT CR/MADE UP BANK/MEERA SHARMA/ROHAN TESTKUMAR", "in", false),
                         (1, "NEFT CR/ROHAN TESTKUMAR/MEERA SHARMA", "in", false), (2, "NEFT CR/TARA FASHIONS/MEERA TESTKUMAR", "in", false),
                         (1, "NEFT CR ROHAN TESTKUMAR MEERA SHARMA", "in", false), (1, "NEFT CR/ROHAN TESTKU/MADE UP EMPLOYER LTD", "in", false),
                         (1, "NEFT CR/ROHAN TESTKUMAR/MEERA TESTKUMAR", "in", true), (1, "NEFT CR/TESTKUMAR MEERA/household", "in", true),
                         (1, "NEFT CR ROHAN TESTKUMAR MEERA TESTKUMAR", "in", true), (1, "NEFT CR/ROHAN TESTKU/TARA TESTKUMAR", "in", true),
                         (1, "UPI/CR/MEERA T/okaxis", "in", false), (1, "NEFT CR MEERA TESTKUMAR ROHAN TESTKUMAR", "in", true),
                         (3, "IMPS MEERA TESTKUMAR TARA TESTKUMAR", "in", true), (1, "NEFT CR R TESTKUMAR MEERA SHARMA", "in", false),
                         (1, "NEFT CR ROHAN K TESTKUMAR MEERA SHARMA", "in", false)])
        judge(family(mom: "Meera Rani Testkumar"), [(1, "NEFT CR MEERA R TESTKUMAR/household", "in", true)])
        judge(family(mom: "Meera Devi Testkumar"), [
            (1, "UPI/CR/MEERA DEVI/maid@okaxis", "in", false), (1, "UPI/CR/MEERA RANI TESTKUMAR", "in", false),
            (1, "UPI/CR/MEERA T/okaxis", "in", false), (1, "NEFT CR/MEERA DEVI TESTKUMAR", "in", true),
            (1, "NEFT CR/MEERA D TESTKUMAR", "in", true), (1, "NEFT CR/MEERA TESTKUMAR", "in", true)])
    }

    /// "Who the money went to or came from decides": money Mom sends Harsh with a note the built-in words know ("SCHOOL
    /// FEES", "medical", "EMI") is still a transfer (Harsh: "whatever transfer my mother does to my account or my sister's
    /// account is just an internal family transfer"), while a builder, a hospital or a housing society printed before a
    /// family name is who was paid, and stays spending. A title such as "MRS", SBI's "WDL" and "DEP", a reversal's "REV"
    /// or a bank's name cut short ("MAH", "HDF") before a family name changes nothing.
    func testWhoTheMoneyWentToOrCameFromDecides() {
        judge(family(), [(2, "NEFT TO ROHAN TESTKUMAR/SCHOOL FEES", "out", true), (2, "UPI/ROHAN TESTKUMAR/rohan@okaxis/medical", "out", true),
                         (2, "WDL TFR UPI/DR/4123/TARA TESTKUMAR/SBIN/tara@oksbi/Payment", "out", true),
                         (3, "DEP TFR UPI/CR/4123/MEERA TESTKUMAR/SBIN/mom@oksbi/Payment", "in", true),
                         (2, "NEFT TO ROHAN TESTKUMAR/for EMI", "out", true), (1, "NEFT CR/MEERA TESTKUMAR/SCHOOL FEES", "in", true),
                         (3, "REV/UPI/DR/4123/MEERA TESTKUMAR", "in", true), (1, "NEFT CR/KOTAK MAH/MEERA TESTKUMAR", "in", true),
                         (1, "IMPS/HDF/TARA TESTKUMAR", "in", true), (1, "MADE UP SCHOOL FEES", "out", false), (2, "NEFT TO MRS TARA TESTKUMAR", "out", true),
                         (2, "NEFT/MADE UP BUILDERS/ROHAN TESTKUMAR/FLAT 302", "out", false),
                         (1, "NEFT/MADE UP HEALTHCARE/MEERA TESTKUMAR", "out", false),
                         (1, "NEFT/GREENPARK HOUSING SOCIETY/MEERA TESTKUMAR/MAINT", "out", false)])
    }

    /// "Money from outside on the family's own accounts keeps counting": a refund or cashback on the card, or a bill paid
    /// with it, is not the card's bill being paid; interest showing Mom's own account's number, and a dividend with only
    /// her name, are her income.
    func testMoneyFromOutsideOnTheFamilysOwnAccountsKeepsCounting() {
        judge(family(), [(4, "PAYMENT REFUND MADE UP STORE", "in", false), (4, "CASHBACK ON BILL PAYMENT", "in", false),
                         (4, "BBPS BILL PAYMENT ELECTRICITY", "out", false), (4, "PAYMENT RECEIVED THANK YOU", "in", true),
                         (2, "INT.PD XXXXXXXX4444", "in", false), (2, "ACH CR/MEERA TESTKUMAR", "in", false)])
    }

    /// "An account saved before TSP knows whose it is": Mom's dividend there stays income, a move naming the sister with
    /// nothing else is a transfer, and a shop beside her name is not.
    func testAnAccountWithNoOwnerYet() {
        judge(family(), [(5, "ACH CR/MEERA TESTKUMAR", "in", false), (5, "NEFT/TARA TESTKUMAR", "in", true),
                         (5, "NEFT/TARA TESTKUMAR/MADE UP SHOP", "out", false)])
    }

    /// "Once Harsh files one row as a family transfer, only rows from the same place follow": a first name he filed
    /// ("TARA", "MEERA") doesn't take "SITARAM SWEETS", "STARAIR TRAVELS" or "MEERAJ TRADERS" out of spending or income.
    func testARememberedFamilyTransferCountsOnlyForRowsFromTheSamePlace() async throws {
        try await read(mother, ref: "000033334444", [("2026-12-05", "UPI/TARA/sis@okaxis", 2_000, "out")])
        try await read(me, ref: "000011112222", [("2026-12-06", "UPI/CR/MEERA/maid@okaxis", 2_000, "in")])
        try await marks(["UPI/TARA/sis@okaxis": false, "UPI/CR/MEERA/maid@okaxis": false])  // a first name alone, until he files it
        for words in ["UPI/TARA/sis@okaxis", "UPI/CR/MEERA/maid@okaxis"] {
            let first = try await saved(words)
            _ = try await engine.setCategory(transaction: try XCTUnwrap(first, words), category: "Transfer", rememberSimilar: true)
        }
        try await read(mother, ref: "000033334444", [("2027-01-05", "UPI/TARA/sis@okaxis", 2_000, "out"),
                                                     ("2027-01-06", "POS SITARAM SWEETS", 450, "out"),
                                                     ("2027-01-07", "UPI/STARAIR TRAVELS/booking", 6_000, "out")])
        try await read(me, ref: "000011112222", [("2027-01-08", "NEFT CR/MEERAJ TRADERS/INV 42", 9_000, "in")])
        let next = try await store.transactions(person: nil).filter { $0.date >= "2027-01-01" }
        XCTAssertEqual(next.first { $0.description == "UPI/TARA/sis@okaxis" }?.isTransfer, true, "the place Harsh filed")
        for words in ["POS SITARAM SWEETS", "UPI/STARAIR TRAVELS/booking", "NEFT CR/MEERAJ TRADERS/INV 42"] {
            XCTAssertEqual(next.first { $0.description == words }?.isTransfer, false, words)
            XCTAssertNotEqual(next.first { $0.description == words }?.category, "Transfer", words)
        }
        try await adds("out", "2027-01", mother, to: 6_450)
        try await adds("in", "2027-01", me, to: 9_000)
    }

    /// "Filing one row as a family transfer never reaches every row the bank prints the same way": Harsh files Mom's rows
    /// that give only her first name, one after his own name; his salary, his tenant's rent printed after his own name, a
    /// shop's cheque and a row an older version filed keep counting.
    func testFilingOneRowNeverReachesEveryRowTheBankPrintsTheSameWay() async throws {
        try await store.add("category_rules", ["pattern": "NEFT CR", "category": "Transfer", "direction": "in", "from_you": true],
                            label: "made up")
        try await read(me, ref: "000011112222", [("2026-11-01", "NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR", 80_000, "in"),
                                                 ("2026-12-02", "NEFT CR/MEERA/SBIN/household", 3_000, "in"),
                                                 ("2026-12-03", "CHQ DEP/CTS INWARD/MEERA", 2_000, "in"),
                                                 ("2026-12-04", "NEFT CR/ROHAN TESTKU/MEERA", 1_000, "in")])
        let salary = try await saved("NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR")
        try await store.add("transactions", ["account_id": .from(try XCTUnwrap(salary?.accountId)), "date": "2026-11-20",
                                             "description": "NEFT CR/ROHAN TESTKU/INV 7", "amount": 5_000, "direction": "in",
                                             "category": "Transfer", "category_by": "you", "dedup_key": "old"], label: "made up")
        for words in ["NEFT CR/MEERA/SBIN/household", "CHQ DEP/CTS INWARD/MEERA", "NEFT CR/ROHAN TESTKU/MEERA"] {
            let row = try await saved(words)
            _ = try await engine.setCategory(transaction: try XCTUnwrap(row, words), category: "Transfer", rememberSimilar: true)
        }
        // January's statement comes through Mom's mailbox, so the reading guesses her as its holder; the account is still
        // saved as Rohan's, and that decides.
        try await read(mother, ref: "000011112222", [("2027-01-01", "NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR", 80_000, "in"),
                                                 ("2027-01-02", "NEFT CR/MEERA/SBIN/household", 3_000, "in"),
                                                 ("2027-01-03", "CHQ DEP/CTS INWARD/MADE UP TRADERS", 12_000, "in"),
                                                 ("2027-01-04", "NEFT CR/ROHAN TESTKU/MADE UP TENANT", 20_000, "in")])
        try await adds("in", "2026-11", me, to: 85_000)
        try await adds("in", "2027-01", me, to: 112_000)
        let marked = try await store.transactions(person: nil).filter(\.isTransfer).map(\.date).sorted()
        XCTAssertEqual(marked, ["2026-12-02", "2026-12-03", "2026-12-04", "2027-01-02"])
        XCTAssertEqual(["TO TRANSFER-UPI/DR/4123/TARA/SBIN", "NEFT/STATE BANK OF INDIA/MADE UP TRADERS", "DIRECT DR/MADE UP FINANCE/EMI",
                        "CAS PRES CHQ/MADE UP TRADERS"].map { Categorizer.merchantKey($0) }, ["TARA", "MADE UP TRADERS", "MADE UP FINANCE", "MADE UP TRADERS"])
        // Issue #147: Rohan's own name, which the bank prints on rows from anyone in his account, is never remembered.
        // (Before the fix the pick on "NEFT CR/ROHAN TESTKU/MEERA" remembered "ROHAN TESTKU".) Meera is remembered from
        // the rows that print her first; that pick, family money on a row that prints Rohan's name first, remembers
        // nothing (review of pull request 158, finding 1).
        let filed = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(filed.map(\.pattern).sorted(), ["MEERA", "NEFT CR"])
        // The holder's own name, not the family's surname: "M TESTKUMAR" may be anyone in the family (check 6).
        XCTAssertEqual(["ROHAN TESTKU", "TESTKUMAR ROHAN", "M TESTKUMAR", "ROHAN TESTKUMAR TARA"].map { FamilyTransfers.holderOnly($0, ["ROHAN", "TESTKUMAR"]) },
                       [true, true, false, false])
        XCTAssertEqual(["SMT MEERA TESTKUMAR", "MEERA TEST KUMAR"].map { FamilyTransfers.holderOnly($0, ["MEERA", "TESTKUMAR"]) }, [true, true])
    }

    /// Round 4 of the review of pull request 142: each account in one statement takes its own saved owner as the holder.
    /// A statement that lists Rohan's account first and Meera's second still reads Meera's rows with her name, so a payer's
    /// row in her account keeps counting as her income although "MEERA TESTKU" is remembered as a transfer (check 23).
    func testOneStatementWithTwoPeoplesAccountsGivesEachItsOwnOwner() async throws {
        try await addAccounts()
        let key = Categorizer.merchantKey("NEFT CR/MEERA TESTKU/MADE UP TENANT")
        XCTAssertEqual(key, "MEERA TESTKU")
        try await store.add("category_rules", ["pattern": .string(key), "category": "Transfer", "direction": "in", "from_you": true],
                            label: "made up")
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": "2027-02-28",
            "accounts": [["ref": "000011112222", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"],
                         ["ref": "000033334444", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": [
                ["account_ref": "000011112222", "date": "2027-02-01", "description": "NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR",
                 "amount": 80_000, "direction": "in"],
                ["account_ref": "000033334444", "date": "2027-02-04", "description": "NEFT CR/MEERA TESTKU/MADE UP TENANT",
                 "amount": 20_000, "direction": "in"],
            ],
        ]
        let people = try await store.people()
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        let person = me
        _ = try await engine.db.batch("Read a made-up statement", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: nil,
                               documentPerson: person, source: "upload").apply(statement)
        }
        try await engine.markTransfers()
        try await marks(["NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR": false, "NEFT CR/MEERA TESTKU/MADE UP TENANT": false])
        let rent = try await saved("NEFT CR/MEERA TESTKU/MADE UP TENANT")
        XCTAssertEqual(rent?.accountId, hers, "the row is in Meera's account, the second in the statement")
        try await adds("in", "2027-02", mother, to: 20_000, "the tenant's rent stays Meera's income")
        try await adds("in", "2027-02", me, to: 80_000)
    }

    /// "A category Harsh chose beats the transfer words": a sweep he filed as "Investments" stays his investment next
    /// month too.
    func testHarshsOwnCategoryBeatsTransferWords() async throws {
        try await read(mother, ref: "000033334444", [("2026-12-05", "AUTO SWEEP TO FD", 50_000, "out")])
        try await marks(["AUTO SWEEP TO FD": true])
        let sweep = try await saved("AUTO SWEEP TO FD")
        _ = try await engine.setCategory(transaction: try XCTUnwrap(sweep), category: "Investments", rememberSimilar: true)
        try await read(mother, ref: "000033334444", [("2027-01-05", "AUTO SWEEP TO FD", 50_000, "out")])
        let next = try await store.transactions(person: nil).first { $0.date == "2027-01-05" }
        XCTAssertEqual(next?.category, "Investments")
        XCTAssertEqual(next?.categoryBy, "you")
        XCTAssertEqual(next?.isTransfer, false)
        try await adds("out", "2027-01", mother, to: 50_000)
    }
}
