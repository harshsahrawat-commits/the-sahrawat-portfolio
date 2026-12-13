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
        let v1 = try await total("out", "2026-12", mother)
        XCTAssertEqual(v1, 1_500, "only the groceries are Mom's spending")
        let v2 = try await total("in", "2026-12", me)
        XCTAssertEqual(v2, 0)
        let v3 = try await total("out", "2026-12", nil)
        XCTAssertEqual(v3, 1_500)
        // Undo puts the row back as it was.
        let v4 = try await store.batches().first { $0.label == "Marked transfers between family members" }
        let mark = try XCTUnwrap(v4)
        _ = try await store.undo(batch: mark.id)
        let v5 = try await saved("NEFT TO ROHAN TESTKUMAR")?.isTransfer
        XCTAssertEqual(v5, false)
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
        let v6 = try await saved("NEFT CR/MADE UP BANK/MEERA TESTKU/household")?.isTransfer
        XCTAssertEqual(v6, true)
        let v7 = try await saved("UPI/CR/MEERA/maid@okaxis")?.isTransfer
        XCTAssertEqual(v7, false, "a first name beside someone else's UPI id")
        let bare = try await saved("NEFT FROM MEERA")?.isTransfer
        XCTAssertEqual(bare, false, "her first name alone")
        let v8 = try await total("in", "2026-12", me)
        XCTAssertEqual(v8, 3_000, "the two rows that don't name her in full")
    }

    /// Check 3: "A row naming the last four digits of the sister's account is a family transfer." Four digits on their
    /// own, in a reference number, are not.
    func testARowShowingTheSistersAccountNumberIsAFamilyTransfer() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "IMPS/P2A/TO A/C XXXXXXXX1111/gift", 5_000, "out")
        try await row(hers, "2026-12-06", "TRANSFER TO 000000001111", 3_000, "out")
        try await row(hers, "2026-12-07", "UPI/REF 1111/MADE UP SHOP", 700, "out")
        try await engine.markTransfers()
        let v9 = try await saved("IMPS/P2A/TO A/C XXXXXXXX1111/gift")?.isTransfer
        XCTAssertEqual(v9, true)
        let v10 = try await saved("TRANSFER TO 000000001111")?.isTransfer
        XCTAssertEqual(v10, true)
        let v11 = try await saved("UPI/REF 1111/MADE UP SHOP")?.isTransfer
        XCTAssertEqual(v11, false)
        let v12 = try await total("out", "2026-12", mother)
        XCTAssertEqual(v12, 700)
    }

    /// Check 4: "Mom and the sister each sending Harsh the same amount the same day are judged by their own words, never
    /// paired by amount." So a payment to Harsh from someone outside the family that day stays his income.
    func testSameAmountsOnTheSameDayAreJudgedByTheirOwnWords() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "NEFT TO ROHAN TESTKUMAR", 5_000, "out")
        try await row(sisters, "2026-12-05", "IMPS/P2A/ROHAN TESTKUMAR/rent", 5_000, "out")
        try await row(mine, "2026-12-05", "UPI/CR/RAMU KUMAR/ramu@okaxis", 5_000, "in")
        try await engine.markTransfers()
        let v13 = try await saved("NEFT TO ROHAN TESTKUMAR")?.isTransfer
        XCTAssertEqual(v13, true)
        let v14 = try await saved("IMPS/P2A/ROHAN TESTKUMAR/rent")?.isTransfer
        XCTAssertEqual(v14, true, "rent paid to family is a transfer")
        let v15 = try await saved("UPI/CR/RAMU KUMAR/ramu@okaxis")?.isTransfer
        XCTAssertEqual(v15, false)
        let v16 = try await total("in", "2026-12", me)
        XCTAssertEqual(v16, 5_000, "Ramu's payment is Harsh's income")
        let v17 = try await total("out", "2026-12", nil)
        XCTAssertEqual(v17, 0)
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
        for words in ["UPI/RAMU SWEEPER/CLEANING", "UPI/PAID TO SELF HELP GROUP"] {
            let v18 = try await saved(words)?.isTransfer
            XCTAssertEqual(v18, false, words)
        }
        for words in ["AUTO SWEEP TO FD", "SELF TRANSFER TO OWN ACCOUNT"] {
            let v19 = try await saved(words)?.isTransfer
            XCTAssertEqual(v19, true, words)
            let v20 = try await saved(words)?.category
            XCTAssertEqual(v20, "Transfer", words)
        }
        let v21 = try await total("out", "2026-12", mother)
        XCTAssertEqual(v21, 2_700)
        XCTAssertFalse(Importer.looksLikeTransfer("UPI/RAMU SWEEPER/CLEANING"))
        XCTAssertFalse(Importer.looksLikeTransfer("UPI/PAID TO SELF HELP GROUP"))
        XCTAssertTrue(Importer.looksLikeTransfer("AUTO SWEEP"))
        XCTAssertTrue(Importer.looksLikeTransfer("IMPS-SELF TRANSFER-123"))
        XCTAssertTrue(Importer.looksLikeTransfer("TRF TO OWN A/C"))
    }

    /// Check 6: "Once Harsh files one row as a family transfer, the next similar row stays out of spending and income
    /// too" (issue #124). A row he filed as "Transfer" before this fix gets the mark as well.
    func testARowHarshFiledAsATransferTeachesTheNextOne() async throws {
        try await read(mother, ref: "000033334444", [("2026-12-05", "NEFT/M TESTKUMAR/SBIN/household", 3_000, "out")])
        let v22 = try await saved("NEFT/M TESTKUMAR/SBIN/household")
        let first = try XCTUnwrap(v22)
        XCTAssertFalse(first.isTransfer, "an initial alone doesn't name anyone in the family")
        _ = try await engine.setCategory(transaction: first, category: "Transfer", rememberSimilar: true)
        let v23 = try await total("out", "2026-12", mother)
        XCTAssertEqual(v23, 0)
        // History says it in Harsh's words too (the Mac check of 13 December 2026 found "Category: Transfer" there).
        let filed = try await store.batches().first?.label
        XCTAssertEqual(filed, "Category: Transferred money between family members")

        try await read(mother, ref: "000033334444", [("2027-01-05", "NEFT/M TESTKUMAR/SBIN/household", 3_000, "out")])
        let next = try await store.transactions(person: nil).first { $0.date == "2027-01-05" }
        XCTAssertEqual(next?.category, "Transfer")
        XCTAssertEqual(next?.categoryBy, "you", "it follows Harsh's own choice")
        XCTAssertEqual(next?.isTransfer, true)
        let v24 = try await total("out", "2027-01", mother)
        XCTAssertEqual(v24, 0)

        // A row filed as "Transfer" that missed the mark (as rows read before this fix did) gets it from the next check.
        let account = try XCTUnwrap(next?.accountId)
        let old = try await store.add("transactions", ["account_id": .from(account), "date": "2027-01-09", "description": "NEFT/AUNT/SBIN",
                                                       "amount": 1_200, "direction": "out", "category": "Transfer", "category_by": "you",
                                                       "dedup_key": "old"], label: "made up")
        try await engine.markTransfers()
        let fixed = try await store.transactions(person: nil).first { $0.id == old }
        XCTAssertEqual(fixed?.isTransfer, true)
        XCTAssertEqual(fixed?.categoryBy, "you")
        let v25 = try await total("out", "2027-01", mother)
        XCTAssertEqual(v25, 0)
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
        let v27 = try await saved("SALARY CREDIT MEERA TESTKUMAR")?.isTransfer
        XCTAssertEqual(v27, false)
        let v28 = try await saved("NEFT CR/PENSION/MEERA TESTKUMAR")?.isTransfer
        XCTAssertEqual(v28, false)
        let v29 = try await saved("NEFT TO TARA TESTKUMAR")?.isTransfer
        XCTAssertEqual(v29, true, "what she sends on to her daughter")
        let v30 = try await total("in", "2026-12", mother)
        XCTAssertEqual(v30, 85_000)
        let v31 = try await total("in", "2026-12", nil)
        XCTAssertEqual(v31, 85_000)
        let v32 = try await total("out", "2026-12", nil)
        XCTAssertEqual(v32, 0)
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
        let sent = try await saved("NEFT TO TARA TESTKUMAR")?.isTransfer
        XCTAssertEqual(sent, true, "money sent to his sister herself")
        let spent = try await total("out", "2026-12", me)
        XCTAssertEqual(spent, 35_000)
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
        let out = try await saved("NEFT DR/KKBK0000/ROHAN TESTKUMAR")?.isTransfer
        XCTAssertEqual(out, true)
        let back = try await saved("NEFT CR/HDFC0000/ROHAN TESTKUMAR")?.isTransfer
        XCTAssertEqual(back, true)
        let salary = try await saved("NEFT CR/MADE UP EMPLOYER LTD/ROHAN TESTKUMAR")?.isTransfer
        XCTAssertEqual(salary, false, "his employer is named too")
        let spent = try await total("out", "2026-12", me)
        XCTAssertEqual(spent, 0)
        let earned = try await total("in", "2026-12", nil)
        XCTAssertEqual(earned, 80_000, "only the salary came in from outside")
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
        let paid = try await saved("CC PAYMENT XXXXXX5678")?.isTransfer
        XCTAssertEqual(paid, true)
        let received = try await saved("PAYMENT RECEIVED THANK YOU")?.isTransfer
        XCTAssertEqual(received, true)
        let refund = try await saved("REFUND MADE UP STORE")?.isTransfer
        XCTAssertEqual(refund, false)
        let decemberOut = try await total("out", "2026-12", nil)
        XCTAssertEqual(decemberOut, 0, "the bill is not spent twice")
        let novemberOut = try await total("out", "2026-11", nil)
        XCTAssertEqual(novemberOut, 30_000, "the purchase is the spending")
        let decemberIn = try await total("in", "2026-12", nil)
        XCTAssertEqual(decemberIn, 500, "only the refund is money in")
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
        for words in ["AUTOSWEEP TO TD 1234", "SWEEPOUT TO FD", "IMPS/SELFTRANSFER/123"] {
            let moved = try await saved(words)?.isTransfer
            XCTAssertEqual(moved, true, words)
        }
        let cleaning = try await saved("UPI/MADE UP SWEEPERS/CLEANING")?.isTransfer
        XCTAssertEqual(cleaning, false)
        let spent = try await total("out", "2026-12", mother)
        XCTAssertEqual(spent, 1_000)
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
        let own = try await saved("NEFT CR/MEERA TESTKUMAR/MEERA TEST KUMAR")?.isTransfer
        XCTAssertEqual(own, true, "her own name twice, nothing else")
        let toTara = try await saved("IMPS/TARA TES TKUMAR")?.isTransfer
        XCTAssertEqual(toTara, true)
        let traders = try await saved("NEFT CR/MEERA TESTKUMAR/KUM AR TRADERS")?.isTransfer
        XCTAssertEqual(traders, false, "a payer outside the family is named too")
        let earned = try await total("in", "2026-12", mother)
        XCTAssertEqual(earned, 9_000)
        let spent = try await total("out", "2026-12", mother)
        XCTAssertEqual(spent, 0)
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
        let paid = try await saved("CHQ PAID/CLG/MEERA TESTKUMAR")?.isTransfer
        XCTAssertEqual(paid, true)
        let deposited = try await saved("CHQ DEP/CTS INWARD/MEERA TESTKUMAR")?.isTransfer
        XCTAssertEqual(deposited, true)
        let traders = try await saved("CHEQUE DEPOSIT/MADE UP TRADERS/MEERA TESTKUMAR")?.isTransfer
        XCTAssertEqual(traders, false, "a cheque from a payer outside the family")
        let earned = try await total("in", "2026-12", mother)
        XCTAssertEqual(earned, 12_000)
        let spent = try await total("out", "2026-12", mother)
        XCTAssertEqual(spent, 0)
    }

    /// "One X before an account's last four digits is not its number": "UPI/TAX1111" is not the sister's account.
    func testOneXBeforeFourDigitsIsNotAnAccountNumber() async throws {
        try await addAccounts()
        try await row(hers, "2026-12-05", "UPI/TAX1111/MADE UP SHOP", 400, "out")
        try await engine.markTransfers()
        let shop = try await saved("UPI/TAX1111/MADE UP SHOP")?.isTransfer
        XCTAssertEqual(shop, false)
    }
}
