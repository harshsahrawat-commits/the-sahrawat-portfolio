import XCTest
@testable import TSPCore

/// Filing one bank row sorts the other rows from the same place, and only those (issue #147). Banks print words on rows
/// from anyone: the account holder's own name, a payment gateway's name, and their own opening line, which some
/// statements print with the branch's name over it so the letters come out jumbled. None of these is the place, so a
/// pick never spreads through them. A row already marked as money moved between the family's own accounts, or as a fixed
/// deposit, keeps its label whatever is picked on an ordinary row beside it, and follows only a correction of a row
/// marked the same way. A pick of family money or a deposit on a row that prints the holder's own name before anything
/// else changes that row alone (review of pull request 158). Made-up people, banks, numbers and amounts only.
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
    /// (made up: 'Q DUEMPZ TVFKR NEFT'). Filing a made-up trust's row as Gifts and family files the trust's four rows, sent
    /// by NEFT, IMPS, UPI and RTGS, and leaves a made-up society's two rows alone, one sent by NEFT and one by UPI." The UPI
    /// and RTGS rows were added in review round 1 of pull request 158 (finding 3: no test had an opening ending in them).
    func testAPickNeverSpreadsThroughTheBanksOwnOpeningLine() async throws {
        try await read([("2027-03-02", "Q DUEMPZ TVFKR NEFT*MADE UP TRUST*NOV", 3_000, "in"),
                        ("2027-03-12", "Q DUEMPZ TVFKR INB IMPS/MADE UP TRUST/DEC", 3_000, "in"),
                        ("2027-03-15", "Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", 8_000, "in"),
                        ("2027-03-20", "Q DUEMPZ TVFKR UPI/MADE UP TRUST/JAN", 3_000, "in"),
                        ("2027-03-22", "Q DUEMPZ TVFKR RTGS/MADE UP TRUST/FEB", 3_000, "in"),
                        ("2027-03-25", "Q DUEMPZ TVFKR UPI/MADE UP SOCIETY/HALL", 6_000, "in")])
        let changed = try await pick("Q DUEMPZ TVFKR NEFT*MADE UP TRUST*NOV", "Gifts and family")
        XCTAssertEqual(changed, 4)
        try await shows([("Q DUEMPZ TVFKR INB IMPS/MADE UP TRUST/DEC", "2027-03-12", "Gifts and family", "you"),
                         ("Q DUEMPZ TVFKR UPI/MADE UP TRUST/JAN", "2027-03-20", "Gifts and family", "you"),
                         ("Q DUEMPZ TVFKR RTGS/MADE UP TRUST/FEB", "2027-03-22", "Gifts and family", "you"),
                         ("Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", "2027-03-15", "Other income", "guess"),
                         ("Q DUEMPZ TVFKR UPI/MADE UP SOCIETY/HALL", "2027-03-25", "Other income", "guess")])
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["MADE UP TRUST"])
    }

    /// Check 5: "A choice remembered before this fix from Meera's own name ('MEERA TESTKU' as Gifts and family, or her
    /// handle's name run together, 'MEERATESTKUMAR'), from a gateway's name ('RAZORPAY' as Food) or from the bank's jumbled
    /// opening line ('Q DUEMPZ TVFKR NEFT' as Pension) no longer files the rows read later that only print those words
    /// beside another place's." The run-together name was added in review round 2 of pull request 158.
    func testAChoiceRememberedFromTheHoldersNameAGatewayOrTheBanksOpeningNoLongerFilesOtherRows() async throws {
        try await store.add("category_rules", ["pattern": "MEERA TESTKU", "category": "Gifts and family", "direction": "in",
                                               "from_you": true], label: "made up")
        try await store.add("category_rules", ["pattern": "MEERATESTKUMAR", "category": "Gifts and family", "direction": "in",
                                               "from_you": true], label: "made up")
        try await store.add("category_rules", ["pattern": "RAZORPAY", "category": "Food", "direction": "out", "from_you": true],
                            label: "made up")
        try await store.add("category_rules", ["pattern": "Q DUEMPZ TVFKR NEFT", "category": "Pension", "direction": "in",
                                               "from_you": true], label: "made up")
        try await read([("2027-05-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-05-03", "UPI/DR/RAZORPAY/MADE UP ACADEMY", 9_000, "out"),
                        ("2027-05-04", "Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", 8_000, "in"),
                        ("2027-05-05", "UPI/CR/meeratestkumar@okaxis/MADE UP CHOIR", 2_000, "in")])
        try await shows([("NEFT CR/MEERA TESTKU/MADE UP TENANT", "2027-05-02", "Other income", "guess"),
                         ("UPI/CR/meeratestkumar@okaxis/MADE UP CHOIR", "2027-05-05", "Other income", "guess"),
                         ("UPI/DR/RAZORPAY/MADE UP ACADEMY", "2027-05-03", "Other", "guess"),
                         ("Q DUEMPZ TVFKR NEFT*MADE UP SOCIETY*SHARE", "2027-05-04", "Other income", "guess")])
    }

    /// Check 6: "Meera's statement prints her own name and her own UPI handle before the payer on some rows: the handle at
    /// a bank no list names (made up: meera@ptyes), and the handle as her whole name run together (made up:
    /// meeratestkumar@okaxis) or cut short (made up: meera.t@oksbi). Other rows print a bank's name run into one word (made
    /// up: MADEUPBANK). Each pick files only the payer's own row: a tenant's as Rent received, a tutor's as Gifts and family,
    /// a gym's as Refunds and a coach's as Family business, while a made-up employer's, choir's, pottery class's and club's
    /// rows printed the same way still ask. A payer whose one-word name only begins like Meera's (made up: Meerat,
    /// meerat@okaxis, with no dot) is a place of his own: filing his January row as Gifts and family files his February row
    /// too." The three handles were made sharper in review round 1 of pull request 158 (finding 2: Meera's whole-name
    /// handle became the place; finding 3: no test needed the handle's bank to be taken out), and Meerat was added in round
    /// 2 (finding 1: a first name with a few letters after it was taken for hers on any row).
    func testAPickNeverSpreadsThroughAUPIHandleOrABanksName() async throws {
        try await read([("2027-03-02", "UPI/CR/MEERA TESTKUMAR/meera@ptyes/MADE UP TENANT", 20_000, "in"),
                        ("2027-03-03", "UPI/CR/MEERA TESTKUMAR/meera@ptyes/MADE UP EMPLOYER", 50_000, "in"),
                        ("2027-03-04", "UPI/CR/meeratestkumar@okaxis/MADE UP TUTOR", 1_000, "in"),
                        ("2027-03-05", "UPI/CR/meeratestkumar@okaxis/MADE UP CHOIR", 2_000, "in"),
                        ("2027-03-06", "UPI/CR/meera.t@oksbi/MADE UP GYM", 500, "in"),
                        ("2027-03-07", "UPI/CR/meera.t@oksbi/MADE UP POTTERY", 700, "in"),
                        ("2027-03-08", "NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP COACH", 3_000, "in"),
                        ("2027-03-09", "NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP CLUB", 4_000, "in"),
                        ("2027-03-10", "UPI/CR/MEERAT/meerat@okaxis/JAN", 1_500, "in"),
                        ("2027-03-11", "UPI/CR/MEERAT/meerat@okaxis/FEB", 1_500, "in")])
        for (words, category, other) in [("UPI/CR/MEERA TESTKUMAR/meera@ptyes/MADE UP TENANT", "Rent received", "employer"),
                                         ("UPI/CR/meeratestkumar@okaxis/MADE UP TUTOR", "Gifts and family", "choir"),
                                         ("UPI/CR/meera.t@oksbi/MADE UP GYM", "Refunds", "pottery class"),
                                         ("NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP COACH", "Family business", "club")] {
            let changed = try await pick(words, category)
            XCTAssertEqual(changed, 1, "the \(other)'s row stays as it was")
        }
        try await shows([("UPI/CR/MEERA TESTKUMAR/meera@ptyes/MADE UP EMPLOYER", "2027-03-03", "Other income", "guess"),
                         ("UPI/CR/meeratestkumar@okaxis/MADE UP CHOIR", "2027-03-05", "Other income", "guess"),
                         ("UPI/CR/meera.t@oksbi/MADE UP POTTERY", "2027-03-07", "Other income", "guess"),
                         ("NEFT CR/MEERA TESTKU/MADEUPBANK/MADE UP CLUB", "2027-03-09", "Other income", "guess")])
        let meerat = try await pick("UPI/CR/MEERAT/meerat@okaxis/JAN", "Gifts and family")
        XCTAssertEqual(meerat, 2, "Meerat's January and February rows")
        try await shows([("UPI/CR/MEERAT/meerat@okaxis/FEB", "2027-03-11", "Gifts and family", "you")])
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern).sorted(), ["MADE UP COACH", "MADE UP GYM", "MADE UP TENANT", "MADE UP TUTOR", "MEERAT"])
        // An initial with the surname run together may be anyone in the family, as "M TESTKUMAR" may (FamilyTransfersTests,
        // check 6), so it is not taken for Meera's own.
        XCTAssertEqual(Categorizer.merchantKey("UPI/CR/mtestkumar@oksbi/MADE UP GYM", holder: ["MEERA", "TESTKUMAR"]), "MTESTKUMAR")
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

    /// Check 8: "The assistant is asked to file two of Meera's rows that print her name first, from two made-up tenants, as
    /// Rent received and to remember them: it counts two rows and two remembered tenants, four records toward its limit of
    /// ten. Asked to file two more such rows as money moved between family members, it counts two rows and nothing
    /// remembered." Added in review round 1 of pull request 158 (finding 3: no test counted what the assistant remembers).
    func testTheAssistantCountsEachPlaceItRemembersOnce() async throws {
        try await read([("2027-06-02", "NEFT CR/MEERA TESTKU/MADE UP TENANT", 20_000, "in"),
                        ("2027-06-03", "NEFT CR/MEERA TESTKU/MADE UP SECOND TENANT", 15_000, "in"),
                        ("2027-06-04", "NEFT CR/MEERA TESTKU/HOME", 5_000, "in"),
                        ("2027-06-05", "NEFT CR/MEERA TESTKU/SAVINGS", 6_000, "in")])
        let runner = ToolRunner(tools: SaveTools.all)
        func ids(_ words: [String]) async throws -> JSONValue {
            var out: [JSONValue] = []
            for w in words {
                let row = try await saved(w)
                out.append(.number(Double(try XCTUnwrap(row, w).id)))
            }
            return .array(out)
        }
        let tenants = try await ids(["NEFT CR/MEERA TESTKU/MADE UP TENANT", "NEFT CR/MEERA TESTKU/MADE UP SECOND TENANT"])
        let rent = AgentContext(engine: engine, today: "2027-06-30", tally: ChangeTally())
        var r = await runner.run("set_category", input: ["transaction_ids": tenants, "category": "Rent received", "remember_similar": true,
                                                         "reason": "x"], context: rent)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        XCTAssertEqual(rent.tally.records, 4, "two rows and two tenants")

        let moved = try await ids(["NEFT CR/MEERA TESTKU/HOME", "NEFT CR/MEERA TESTKU/SAVINGS"])
        let family = AgentContext(engine: engine, today: "2027-06-30", tally: ChangeTally())
        r = await runner.run("set_category", input: ["transaction_ids": moved, "category": "Transfer", "remember_similar": true,
                                                     "reason": "x"], context: family)
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        XCTAssertEqual(family.tally.records, 2, "two rows, and no place remembered after Meera's own name")
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern).sorted(), ["MADE UP SECOND TENANT", "MADE UP TENANT"])
    }

    /// Check 9: "Meera owns an account of a kind TSP keeps no other details for (made up: one kept as 'other'). An older
    /// version remembered her own name, 'MEERA TESTKU', as money moved between family members and filed her tenant's row
    /// there by it, printed with her name first. The next transfer check knows the account is hers, so it doesn't mark the
    /// tenant's row as moved money." Added in review round 1 of pull request 158 (finding 3: the check read the holder only
    /// for bank, cash, wallet and card accounts, and no test had another kind).
    func testTheTransferCheckKnowsTheHolderOfEveryKindOfAccount() async throws {
        let other = try await store.add("accounts", ["kind": "other", "institution": "Made Up Club", "person_id": .from(meera)],
                                        label: "made up")
        try await store.add("category_rules", ["pattern": "MEERA TESTKU", "category": "Transfer", "direction": "in", "from_you": true],
                            label: "made up")
        try await store.add("transactions", ["account_id": .from(other), "date": "2027-06-02", "description": "NEFT CR/MEERA TESTKU/MADE UP TENANT",
                                             "amount": 20_000, "direction": "in", "category": "Transfer", "category_by": "you",
                                             "is_transfer": false, "dedup_key": "made-up-other"], label: "made up")
        try await engine.markTransfers()
        let tenant = try await saved("NEFT CR/MEERA TESTKU/MADE UP TENANT")
        XCTAssertEqual(tenant?.isTransfer, false)
    }

    /// Check 10: "Meera's June statement prints her name first on a row whose only other word is a note (made up: HOME),
    /// and Rohan's prints his name first on his tenant's row with the same note. Harsh files Meera's row as money moved
    /// between family members: only her row changes and nothing is remembered. Then he files a row of Meera's that names
    /// HOME first as money moved between family members: Rohan's tenant's row keeps counting as his income, in June and
    /// in July's statement read later. The same holds for two of Meera's rows that print her own handle first, her whole
    /// name run together (made up: meeratestkumar@okaxis), then a note (made up: GARDEN): filing her own money there as
    /// moved between family members leaves her tenant's row worded the same way as income." Added in review round 1 of
    /// pull request 158 (finding 1: the note after the holder's name was remembered as the place, and took the tenant's
    /// rent out of Income); the handle rows in round 2 (finding 2: no test had a handle first).
    func testAFamilyMoneyPickOnARowThatShowsTheHoldersNameFirstChangesThatRowAlone() async throws {
        try await read([("2027-06-02", "NEFT CR/MEERA TESTKU/HOME", 5_000, "in"),
                        ("2027-06-09", "IMPS/HOME/JUNE", 2_000, "in"),
                        ("2027-06-10", "UPI/CR/meeratestkumar@okaxis/GARDEN", 2_000, "in"),
                        ("2027-06-11", "UPI/CR/meeratestkumar@okaxis/GARDEN", 20_000, "in")])
        try await read([("2027-06-03", "NEFT CR/ROHAN TESTKU/HOME", 20_000, "in")], rohans: true)
        let alone = try await pick("NEFT CR/MEERA TESTKU/HOME", "Transfer")
        XCTAssertEqual(alone, 1, "Rohan's tenant's row stays as it was")
        var rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), [], "nothing is remembered from a note after Meera's own name")

        let named = try await pick("IMPS/HOME/JUNE", "Transfer")
        XCTAssertEqual(named, 1, "Rohan's tenant's row prints HOME only after his own name")
        rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["HOME"])
        let own = try await saved("UPI/CR/meeratestkumar@okaxis/GARDEN", on: "2027-06-10")
        let handle = try await engine.setCategory(transaction: try XCTUnwrap(own), category: "Transfer", rememberSimilar: true)
        XCTAssertEqual(handle, 1, "her tenant's row worded the same way stays as it was")
        try await read([("2027-07-03", "NEFT CR/ROHAN TESTKU/HOME", 20_000, "in")], rohans: true)
        try await shows([("NEFT CR/ROHAN TESTKU/HOME", "2027-06-03", "Other income", "guess"),
                         ("NEFT CR/ROHAN TESTKU/HOME", "2027-07-03", "Other income", "guess"),
                         ("UPI/CR/meeratestkumar@okaxis/GARDEN", "2027-06-11", "Other income", "guess")])
        rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["HOME"])
        let marked = try await store.transactions(person: nil).filter(\.isTransfer).map(\.date).sorted()
        XCTAssertEqual(marked, ["2027-06-02", "2027-06-09", "2027-06-10"])
        let june = try await total("Other income", "in", "2027-06")
        XCTAssertEqual(june, 40_000, "Rohan's tenant and Meera's tenant")
        let july = try await total("Other income", "in", "2027-07")
        XCTAssertEqual(july, 20_000)
    }

    /// Check 11: "Meera's June statement prints her name first on a row whose only other word is a note (made up: KITTY),
    /// and Rohan's prints his name first on his tenant's row with the same note. Harsh files Meera's row as a fixed deposit
    /// that matured: only her row changes and nothing is remembered. Then he files a row of Meera's that names KITTY first
    /// as a fixed deposit: Rohan's tenant's row keeps counting as his income, in June and in July's statement read later."
    /// Added in review round 2 of pull request 158 (finding 2: the fixed-deposit half of the round 1 fix had no test).
    func testADepositPickOnARowThatShowsTheHoldersNameFirstChangesThatRowAlone() async throws {
        try await read([("2027-06-02", "NEFT CR/MEERA TESTKU/KITTY", 30_000, "in"),
                        ("2027-06-09", "IMPS/KITTY/MAY", 40_000, "in")])
        try await read([("2027-06-03", "NEFT CR/ROHAN TESTKU/KITTY", 20_000, "in")], rohans: true)
        let alone = try await pick("NEFT CR/MEERA TESTKU/KITTY", Categorizer.fixedDeposit)
        XCTAssertEqual(alone, 1, "Rohan's tenant's row stays as it was")
        var rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), [], "nothing is remembered from a note after Meera's own name")

        let named = try await pick("IMPS/KITTY/MAY", Categorizer.fixedDeposit)
        XCTAssertEqual(named, 1, "Rohan's tenant's row prints KITTY only after his own name")
        rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.map(\.pattern), ["KITTY"])
        try await read([("2027-07-03", "NEFT CR/ROHAN TESTKU/KITTY", 20_000, "in")], rohans: true)
        try await shows([("NEFT CR/ROHAN TESTKU/KITTY", "2027-06-03", "Other income", "guess"),
                         ("NEFT CR/ROHAN TESTKU/KITTY", "2027-07-03", "Other income", "guess"),
                         ("NEFT CR/MEERA TESTKU/KITTY", "2027-06-02", Categorizer.fixedDeposit, "you"),
                         ("IMPS/KITTY/MAY", "2027-06-09", Categorizer.fixedDeposit, "you")])
        let june = try await total("Other income", "in", "2027-06")
        XCTAssertEqual(june, 20_000)
        let july = try await total("Other income", "in", "2027-07")
        XCTAssertEqual(july, 20_000)
    }
}
