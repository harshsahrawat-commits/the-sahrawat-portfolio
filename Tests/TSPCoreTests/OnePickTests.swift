import XCTest
@testable import TSPCore

/// Filing one bank row sorts the other rows from the same place, and only those (issue #147). Banks print words on rows
/// from anyone: the account holder's own name, a payment gateway's name, and their own opening line, which some
/// statements print with the branch's name over it so the letters come out jumbled. None of these is the place, so a
/// pick never spreads through them. A row already marked as money moved between the family's own accounts, or as a fixed
/// deposit, keeps its label whatever is picked on an ordinary row beside it, and follows only a correction of a row
/// marked the same way. Made-up people, banks, numbers and amounts only.
final class OnePickTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var meera = 0, rohan = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspo-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        rohan = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        meera = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Reads one made-up statement of Meera's account (or Rohan's) the way a read file is saved, with the remembered
    /// choices as they stand, then the transfer check that follows, as an upload does.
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

    func saved(_ words: String, on date: String? = nil) async throws -> BankTransaction? {
        try await store.transactions(person: nil).first { $0.description == words && (date == nil || $0.date == date) }
    }

    /// Picks a category for one row from its own menu, as the app does: rows from the same place follow. Returns how
    /// many rows changed.
    @discardableResult
    func pick(_ words: String, _ category: String) async throws -> Int {
        let found = try await saved(words)
        let row = try XCTUnwrap(found, words)
        return try await engine.setCategory(transaction: row, category: category, rememberSimilar: true)
    }

    /// Each row's category and who gave it, by its words and date.
    func shows(_ want: [(words: String, date: String, category: String, by: String)], file: StaticString = #filePath,
               line: UInt = #line) async throws {
        for w in want {
            let row = try await saved(w.words, on: w.date)
            XCTAssertEqual(row?.category, w.category, "\(w.words) on \(w.date)", file: file, line: line)
            XCTAssertEqual(row?.categoryBy, w.by, "\(w.words) on \(w.date)", file: file, line: line)
        }
    }

    func total(_ category: String, _ direction: String, _ month: String) async throws -> Double? {
        try await store.categoryTotals(direction: direction, month: month, person: nil).first { $0.category == category }?.total
    }

    /// Check 1: "Meera's March statement prints her own name first on money in from her tenant and from her employer.
    /// Harsh files the tenant's row as Rent received: only that row changes, and the employer's row still asks. In April
    /// the tenant's row is Rent received by itself, while a new payer printed the same way still asks."
    func testAPickNeverSpreadsThroughTheHoldersOwnName() async throws {
        try await read([("2027-03-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-03-03", "NEFT CR/MEERA TESTKU/MADE UP EMPLOYER", 50_000, "in")])
        let changed = try await pick("NEFT CR/MEERA TESTKU/MADE UP TENANT", "Rent received")
        XCTAssertEqual(changed, 1, "the employer's row stays as it was")
        try await shows([("NEFT CR/MEERA TESTKU/MADE UP TENANT", "2027-03-02", "Rent received", "you"),
                         ("NEFT CR/MEERA TESTKU/MADE UP EMPLOYER", "2027-03-03", "Other income", "guess")])
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["MADE UP TENANT"], "the tenant is remembered, never Meera's own name")

        try await read([("2027-04-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-04-06", "NEFT CR/MEERA TESTKU/MADE UP NEW PAYER", 4_000, "in")])
        try await shows([("NEFT CR/MEERA TESTKU/MADE UP TENANT", "2027-04-02", "Rent received", "you"),
                         ("NEFT CR/MEERA TESTKU/MADE UP NEW PAYER", "2027-04-06", "Other income", "guess")])
        let rent = try await total("Rent received", "in", "2027-04")
        XCTAssertEqual(rent, 20_000)
    }

    /// Check 2: "Rohan pays a made-up bakery twice and a made-up academy once through the same payment gateway. Filing the
    /// bakery as Food changes the bakery's two rows and leaves the academy alone."
    func testAPickNeverSpreadsThroughAPaymentGatewaysName() async throws {
        try await read([("2027-03-02", "UPI/DR/RAZORPAY/MADE UP BAKERS", 300, "out"),
                        ("2027-03-09", "UPI/DR/RAZORPAY/MADE UP BAKERS", 450, "out"),
                        ("2027-03-10", "UPI/DR/RAZORPAY SOFTWARE PVT LTD/MADE UP ACADEMY", 9_000, "out")], rohans: true)
        let changed = try await pick("UPI/DR/RAZORPAY/MADE UP BAKERS", "Food")
        XCTAssertEqual(changed, 2)
        try await shows([("UPI/DR/RAZORPAY/MADE UP BAKERS", "2027-03-09", "Food", "you"),
                         ("UPI/DR/RAZORPAY SOFTWARE PVT LTD/MADE UP ACADEMY", "2027-03-10", "Other", "guess")])
        let food = try await total("Food", "out", "2027-03")
        XCTAssertEqual(food, 750)
    }

    /// Check 3: "Meera's April has a row TSP marked as money moved between family members and a fixed deposit that
    /// matured, both from the same made-up company as a bonus row that asks. Harsh files the bonus as Interest: the
    /// family-transfer row and the deposit keep their labels, and April's Income counts only the bonus."
    func testAPickNeverTakesTheFamilyTransferOrDepositMarkOffARow() async throws {
        try await read([("2027-04-07", "NEFT/MADE UP NIDHI/BONUS", 700, "in")])
        let bonus = try await saved("NEFT/MADE UP NIDHI/BONUS")
        let account = try XCTUnwrap(bonus?.accountId)
        try await store.add("transactions", ["account_id": .from(account), "date": "2027-04-05", "description": "IMPS/MADE UP NIDHI/SELF",
                                             "amount": 5_000, "direction": "in", "category": "Transfer", "category_by": "rule",
                                             "is_transfer": true, "dedup_key": "made-up-1"], label: "made up")
        try await store.add("transactions", ["account_id": .from(account), "date": "2027-04-06", "description": "NEFT/MADE UP NIDHI/MATURED",
                                             "amount": 30_000, "direction": "in", "category": .string(Categorizer.fixedDeposit),
                                             "category_by": "rule", "is_transfer": true, "dedup_key": "made-up-2"], label: "made up")
        let changed = try await pick("NEFT/MADE UP NIDHI/BONUS", "Interest")
        XCTAssertEqual(changed, 1, "only the bonus")
        let transfer = try await saved("IMPS/MADE UP NIDHI/SELF")
        XCTAssertEqual(transfer?.category, "Transfer")
        XCTAssertEqual(transfer?.isTransfer, true)
        let deposit = try await saved("NEFT/MADE UP NIDHI/MATURED")
        XCTAssertEqual(deposit?.category, Categorizer.fixedDeposit)
        XCTAssertEqual(deposit?.isTransfer, true)
        let income = try await store.categoryTotals(direction: "in", month: "2027-04", person: nil)
        XCTAssertEqual(income.map(\.category), ["Interest"])
        XCTAssertEqual(income.first?.total, 700)
    }

    /// Check 4: "Meera's statement prints the bank's opening line with jumbled letters before the way the money moved
    /// (made up: 'Q DUEMPZ TVFKR NEFT'). Filing a made-up trust's row as Gifts and family files the trust's two rows, one
    /// sent by NEFT and one by IMPS, and leaves a made-up society's row alone."
    func testAPickNeverSpreadsThroughTheBanksOwnOpeningLine() async throws {
        try await read([("2027-03-02", "Q DUEMPZ TVFKR NEFT*MADE UP TRUST*NOV", 3_000, "in"),
                        ("2027-03-12", "Q DUEMPZ TVFKR INB IMPS/MADE UP TRUST/DEC", 3_000, "in"),
                        ("2027-03-15", "Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", 8_000, "in")])
        let changed = try await pick("Q DUEMPZ TVFKR NEFT*MADE UP TRUST*NOV", "Gifts and family")
        XCTAssertEqual(changed, 2)
        try await shows([("Q DUEMPZ TVFKR INB IMPS/MADE UP TRUST/DEC", "2027-03-12", "Gifts and family", "you"),
                         ("Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", "2027-03-15", "Other income", "guess")])
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["MADE UP TRUST"])
    }

    /// Check 5: "A choice remembered before this fix from Meera's own name ('MEERA TESTKU' as Gifts and family), from a
    /// gateway's name ('RAZORPAY' as Food) or from the bank's jumbled opening line ('Q DUEMPZ TVFKR NEFT' as Pension) no
    /// longer files the rows read later that only print those words beside another place's."
    func testAChoiceRememberedFromTheHoldersNameAGatewayOrTheBanksOpeningNoLongerFilesOtherRows() async throws {
        try await store.add("category_rules", ["pattern": "MEERA TESTKU", "category": "Gifts and family", "direction": "in",
                                               "from_you": true], label: "made up")
        try await store.add("category_rules", ["pattern": "RAZORPAY", "category": "Food", "direction": "out", "from_you": true],
                            label: "made up")
        try await store.add("category_rules", ["pattern": "Q DUEMPZ TVFKR NEFT", "category": "Pension", "direction": "in",
                                               "from_you": true], label: "made up")
        try await read([("2027-05-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-05-03", "UPI/DR/RAZORPAY/MADE UP ACADEMY", 9_000, "out"),
                        ("2027-05-04", "Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", 8_000, "in")])
        try await shows([("NEFT CR/MEERA TESTKU/MADE UP TENANT", "2027-05-02", "Other income", "guess"),
                         ("UPI/DR/RAZORPAY/MADE UP ACADEMY", "2027-05-03", "Other", "guess"),
                         ("Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", "2027-05-04", "Other income", "guess")])
    }

    /// Check 6: "Meera's statement prints her own name and her own UPI handle (made up: meera@axisbank) before the payer
    /// on some rows, and a bank's name run into one word (made up: MADEUPBANK) on others. Filing the tenant's row as Rent
    /// received files only the tenant's row, and filing a tutor's row as Gifts and family files only the tutor's: a
    /// made-up employer's and clinic's rows printed the same way still ask."
    func testAPickNeverSpreadsThroughAUPIHandlesBankOrABanksName() async throws {
        try await read([("2027-03-02", "UPI/CR/MEERA TESTKUMAR/meera@axisbank/MADE UP TENANT", 20_000, "in"),
                        ("2027-03-03", "UPI/CR/MEERA TESTKUMAR/meera@axisbank/MADE UP EMPLOYER", 50_000, "in"),
                        ("2027-03-04", "NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP TUTOR", 1_000, "in"),
                        ("2027-03-05", "NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP CLINIC", 2_000, "in")])
        let rent = try await pick("UPI/CR/MEERA TESTKUMAR/meera@axisbank/MADE UP TENANT", "Rent received")
        XCTAssertEqual(rent, 1, "the employer's row stays as it was")
        let gift = try await pick("NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP TUTOR", "Gifts and family")
        XCTAssertEqual(gift, 1, "the clinic's row stays as it was")
        try await shows([("UPI/CR/MEERA TESTKUMAR/meera@axisbank/MADE UP EMPLOYER", "2027-03-03", "Other income", "guess"),
                         ("NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP CLINIC", "2027-03-05", "Other income", "guess")])
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern).sorted(), ["MADE UP TENANT", "MADE UP TUTOR"])
    }

    /// Check 7: "Two of Meera's April rows from a made-up nidhi company were marked as money moved between family members
    /// by mistake, beside a plain bonus row and a matured deposit from the same company. Harsh corrects one of the marked
    /// rows to Interest: both marked rows and the bonus become Interest and count in April's Income, and the deposit keeps
    /// its label."
    func testCorrectingAWronglyMarkedRowCorrectsTheRowsMarkedWithIt() async throws {
        try await read([("2027-04-07", "NEFT/MADE UP NIDHI/BONUS", 700, "in")])
        let bonus = try await saved("NEFT/MADE UP NIDHI/BONUS")
        let account = try XCTUnwrap(bonus?.accountId)
        for (n, date) in ["2027-04-03", "2027-04-05"].enumerated() {
            try await store.add("transactions", ["account_id": .from(account), "date": .string(date), "description": "IMPS/MADE UP NIDHI/SELF",
                                                 "amount": 5_000, "direction": "in", "category": "Transfer", "category_by": "rule",
                                                 "is_transfer": true, "dedup_key": .string("made-up-\(n + 1)")], label: "made up")
        }
        try await store.add("transactions", ["account_id": .from(account), "date": "2027-04-06", "description": "NEFT/MADE UP NIDHI/MATURED",
                                             "amount": 30_000, "direction": "in", "category": .string(Categorizer.fixedDeposit),
                                             "category_by": "rule", "is_transfer": true, "dedup_key": "made-up-3"], label: "made up")
        let changed = try await pick("IMPS/MADE UP NIDHI/SELF", "Interest")
        XCTAssertEqual(changed, 3, "both marked rows and the bonus")
        try await shows([("IMPS/MADE UP NIDHI/SELF", "2027-04-03", "Interest", "you"), ("IMPS/MADE UP NIDHI/SELF", "2027-04-05", "Interest", "you"),
                         ("NEFT/MADE UP NIDHI/BONUS", "2027-04-07", "Interest", "you")])
        let marked = try await store.transactions(person: nil).filter(\.isTransfer).map(\.description)
        XCTAssertEqual(marked, ["NEFT/MADE UP NIDHI/MATURED"], "only the deposit is still off the Income page")
        let deposit = try await saved("NEFT/MADE UP NIDHI/MATURED")
        XCTAssertEqual(deposit?.category, Categorizer.fixedDeposit)
        let income = try await store.categoryTotals(direction: "in", month: "2027-04", person: nil)
        XCTAssertEqual(income.map(\.category), ["Interest"])
        XCTAssertEqual(income.first?.total, 10_700)
    }
}
