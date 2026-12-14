import XCTest
@testable import TSPCore

/// Checks run on the family's own figures from a file kept on the Mac (FamilyFile). Here the file is made up: three
/// made-up people with made-up records, written by the test into /tmp.
final class FamilyFileTests: XCTestCase {
    var root: URL!
    var file: URL!
    var engine: Engine!

    override func setUp() async throws {
        let id = UUID().uuidString.prefix(6)
        root = URL(fileURLWithPath: "/tmp/tspf-\(id)", isDirectory: true)
        file = URL(fileURLWithPath: "/tmp/tspf-\(id)-family.json")
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: file)
    }

    static let madeUp = """
    {
      "format": "tsp-family-file-1",
      "about": "Made up for a test",
      "people": [
        {"ref": "me", "name": "Kavi Example", "label": "Me"},
        {"ref": "mother", "name": "Usha Example", "label": "Mother"},
        {"ref": "sister", "name": "Tara Example", "label": "Sister"}
      ],
      "properties": [
        {"ref": "flat", "name": "Flat (made up)", "kind": "flat", "city": "Pune", "value": 5000000, "note": "Made up for checks",
         "owners": [{"person": "mother", "share": 100}]}
      ],
      "accounts": [
        {"ref": "mother-savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank", "name": "Savings", "number": "4321",
         "balances": [{"as_of": "2026-11-23", "amount": 125000.5}],
         "transactions": [
           {"date": "2026-11-01", "description": "PENSION FROM MADE-UP OFFICE", "amount": 50000, "direction": "in", "balance_after": 150000.5},
           {"date": "2026-11-05", "description": "UPI/SWIGGY/ORDER", "amount": 500, "direction": "out", "balance_after": 149500.5},
           {"date": "2026-11-05", "description": "SELF TRANSFER TO OWN ACCOUNT", "amount": 24500, "direction": "out", "balance_after": 125000.5},
           {"date": "2026-11-06", "description": "MADE-UP SHOP", "amount": 99, "direction": "out", "category": "Home", "category_by": "you"}
         ]}
      ],
      "fixed_deposits": [{"person": "mother", "bank": "Made-up Bank", "number": "77", "principal": 100000, "rate": 6.5, "start_date": "2026-01-01"}],
      "loans": [{"person": "mother", "property": "flat", "lender": "Made-up Bank", "kind": "home", "outstanding": 900000, "emi": 12000, "emi_day": 10}],
      "insurance_policies": [{"person": "me", "insurer": "Made-up Insurer", "kind": "health", "premium": 15000, "frequency": "yearly"}],
      "fx_rates": [{"pair": "USDINR", "date": "2026-11-23", "rate": 90.5}]
    }
    """

    func write(_ text: String) throws { try Data(text.utf8).write(to: file) }

    func count(_ sql: String) async throws -> Int { try await engine.db.scalarInt(sql) ?? -1 }

    func testTheFamilyFileFillsAThrowawayFolderOnceInOneUndoableBatch() async throws {
        try write(Self.madeUp)
        let summary = try await FamilyFile.load(file, into: engine)
        XCTAssertEqual(summary?.people, 3)
        XCTAssertEqual(summary?.transactions, 4)

        let people = try await engine.store.people()
        XCTAssertEqual(people.map(\.name), ["Kavi Example", "Usha Example", "Tara Example"])
        XCTAssertEqual(people.map(\.label), ["Me", "Mother", "Sister"])
        let mother = people[1].id

        let banks = try await engine.store.bankAccounts(person: mother)
        XCTAssertEqual(banks.count, 1)
        XCTAssertEqual(banks.first?.balance ?? 0, 125000.5, accuracy: 0.001)

        // Rows are sorted the way a read statement's are, and a category the file gives is kept.
        let rows = try await engine.store.transactions(person: nil)
        func row(_ text: String) -> BankTransaction? { rows.first { $0.description == text } }
        XCTAssertEqual(row("PENSION FROM MADE-UP OFFICE")?.category, "Pension")
        XCTAssertEqual(row("UPI/SWIGGY/ORDER")?.category, "Food")
        XCTAssertEqual(row("SELF TRANSFER TO OWN ACCOUNT")?.isTransfer, true)
        XCTAssertEqual(row("MADE-UP SHOP")?.category, "Home")
        XCTAssertEqual(row("MADE-UP SHOP")?.categoryBy, "you")

        // Refs link the loan to its property and the property to its owner.
        let flat = try await engine.store.properties().first
        XCTAssertEqual(flat?.name, "Flat (made up)")
        let loans = try await engine.store.loans(person: mother)
        XCTAssertEqual(loans.first?.propertyId, flat?.id)
        let owners = try await count("select count(*) from property_owners where person_id = \(mother) and share = 100")
        XCTAssertEqual(owners, 1)
        let deposits = try await engine.store.fixedDeposits(person: mother)
        XCTAssertEqual(deposits.count, 1)
        let policies = try await engine.store.insurance(person: people[0].id)
        XCTAssertEqual(policies.count, 1)

        // One batch in the change history holds every record, so History shows it and Undo can take the records back.
        let batches = try await count("select count(*) from batches where label = 'The family''s figures for checks, from the family file' and source = 'setup'")
        XCTAssertEqual(batches, 1)
        let logged = try await count("""
        select count(*) from change_log c join batches b on b.id = c.batch_id
        where b.source = 'setup' and c.table_name in ('people', 'properties', 'property_owners', 'accounts', 'balances', 'transactions',
                                                      'fixed_deposits', 'loans', 'insurance_policies')
        """)
        XCTAssertEqual(logged, 3 + 1 + 1 + 1 + 1 + 4 + 1 + 1 + 1)
        let rates = try await count("select count(*) from fx_rates where pair = 'USDINR' and source = 'family file'")
        XCTAssertEqual(rates, 1)
        let history = try await count("select count(*) from networth_daily")
        XCTAssertGreaterThan(history, 0)

        // A second start finds the family already there and changes nothing, so a check keeps what it did.
        let again = try await FamilyFile.load(file, into: engine)
        XCTAssertNil(again)
        let peopleAgain = try await count("select count(*) from people"), rowsAgain = try await count("select count(*) from transactions")
        XCTAssertEqual(peopleAgain, 3)
        XCTAssertEqual(rowsAgain, 4)
    }

    func testTheFamilysFiguresNeverGoIntoTheRealDataFolder() async throws {
        let real = AppPaths(root: URL(fileURLWithPath: "/Users/someone/Library/Application Support/TSP", isDirectory: true))
        XCTAssertFalse(FamilyFile.allowed(real, real: real), "the real folder")
        XCTAssertFalse(FamilyFile.allowed(AppPaths(root: real.root.appendingPathComponent("db")), real: real), "inside the real folder")
        XCTAssertFalse(FamilyFile.allowed(SampleHousehold.paths(beside: real), real: real), "the real sample folder")
        XCTAssertTrue(FamilyFile.allowed(AppPaths(root: URL(fileURLWithPath: "/tmp/tsp-check")), real: real))

        // This engine's folder stands in for the real one: nothing is read or saved.
        try write(Self.madeUp)
        do {
            _ = try await FamilyFile.load(file, into: engine, real: engine.paths)
            XCTFail("loaded into the real folder")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("only go into a throwaway folder"), error.localizedDescription)
        }
        let saved = try await count("select count(*) from people")
        XCTAssertEqual(saved, 0)
    }

    /// A check run's own sample-family folder (such as "/tmp/tsp-check-ab12 Sample") is a throwaway folder too, but the
    /// family's figures never go in with the made-up family.
    func testTheFamilysFiguresNeverGoIntoTheSampleFamily() async throws {
        let sampleRoot = URL(fileURLWithPath: "/tmp/tspf-\(UUID().uuidString.prefix(6))-check Sample", isDirectory: true)
        let sample = SampleHousehold.engine(paths: AppPaths(root: sampleRoot))
        try await sample.start()
        defer { Task { await sample.stop(); try? FileManager.default.removeItem(at: sampleRoot) } }
        XCTAssertTrue(FamilyFile.allowed(sample.paths), "the folder alone would be allowed")
        try write(Self.madeUp)
        do {
            _ = try await FamilyFile.load(file, into: sample)
            XCTFail("loaded into the sample family")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("never the app's own data or the sample family"), error.localizedDescription)
        }
        let saved = try await sample.db.scalarInt("select count(*) from people where name = 'Usha Example'") ?? -1
        XCTAssertEqual(saved, 0)
    }

    func testOnlyACheckRunOnAThrowawayFolderAsksForTheFamilyFile() {
        let real = AppPaths(root: URL(fileURLWithPath: "/Users/someone/Library/Application Support/TSP", isDirectory: true))
        XCTAssertNil(ThrowawayRun.familyFile(environment: ["TSP_FAMILY_FILE": "/tmp/family.json"], real: real), "no throwaway folder")
        XCTAssertNil(ThrowawayRun.familyFile(environment: ["TSP_DATA_DIR": real.root.path, "TSP_FAMILY_FILE": "/tmp/family.json"], real: real),
                     "the real folder")
        XCTAssertNil(ThrowawayRun.familyFile(environment: ["TSP_DATA_DIR": "/tmp/tsp-check", "TSP_FAMILY_FILE": ""], real: real))
        XCTAssertNil(ThrowawayRun.familyFile(environment: ["TSP_DATA_DIR": "/tmp/tsp-check"], real: real))
        XCTAssertEqual(ThrowawayRun.familyFile(environment: ["TSP_DATA_DIR": "/tmp/tsp-check", "TSP_FAMILY_FILE": "/tmp/family.json"], real: real)?.path,
                       "/tmp/family.json")
        XCTAssertEqual(ThrowawayRun.familyFile(environment: ["TSP_DATA_DIR": "/tmp/tsp-check", "TSP_FAMILY_FILE": "~/family.json"], real: real)?.path,
                       NSString(string: "~/family.json").expandingTildeInPath)
    }

    func testAMistakeInTheFileIsSaidPlainlyAndSavesNothing() async throws {
        func refused(_ text: String?, _ words: String, line: UInt = #line) async throws {
            if let text { try write(text) } else { try? FileManager.default.removeItem(at: file) }
            do {
                _ = try await FamilyFile.load(file, into: engine)
                XCTFail("loaded: \(words)", line: line)
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription, line: line)
            }
            let saved = try await count("select count(*) from people") + count("select count(*) from accounts") + count("select count(*) from loans")
            XCTAssertEqual(saved, 0, "nothing saved", line: line)
        }
        let start = #"{"format": "tsp-family-file-1", "people": [{"ref": "mother", "name": "Usha Example", "label": "Mother"}], "#
        try await refused(nil, "nothing could be read")
        try await refused("not json", "isn't JSON")
        try await refused(#"{"people": []}"#, #"doesn't say "format""#)
        try await refused(#"{"format": "tsp-family-file-1", "cars": []}"#, "parts the app doesn't know: cars")
        try await refused(start + #""loans": [{"person": "mother", "lender": "X", "kind": "home", "colour": "red"}]}"#,
                          "loans, item 1 has colour, which loans doesn't have")
        try await refused(start + #""loans": [{"person": "father", "lender": "X", "kind": "home"}]}"#,
                          #"loans, item 1 names person "father", which isn't earlier in the file"#)
        try await refused(start + #""loans": [{"person_id": 1, "lender": "X", "kind": "home"}]}"#, "loans, item 1 gives person_id")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "transactions": [{"date": "2026-11-01", "amount": 0, "direction": "in", "description": "Y"}]}]}"#,
                          "accounts, item 1, statement row 1 needs a date, an amount above zero")
        try await refused(start + #""fixed_deposits": [{"person": "mother", "bank": "X", "principal": 1000, "rate": 6, "start_date": "31/02/2026"}]}"#,
                          "fixed_deposits, item 1 has a start_date that isn't a date")
        // A part written as one item instead of a list is refused, never skipped.
        try await refused(start + #""loans": {"person": "mother", "lender": "X", "kind": "home"}}"#, "loans isn't a list")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "balances": {"as_of": "2026-11-23", "amount": 1000}}]}"#,
                          "accounts, item 1, balances isn't a list")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "transactions": {"date": "2026-11-01", "amount": 5, "direction": "in", "description": "Y"}}]}"#,
                          "accounts, item 1, transactions isn't a list")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "balances": [1000]}]}"#,
                          "accounts, item 1, balance 1 isn't a set of names and values")
        try await refused(start + #""properties": [{"name": "Flat", "kind": "flat", "owners": {"person": "mother", "share": 100}}]}"#,
                          "properties, item 1, owners isn't a list")
        try await refused(start + #""properties": [{"name": "Flat", "kind": "flat", "owners": [{"person": "mother", "percent": 70}]}]}"#,
                          "properties, item 1, owner 1 has percent, which an owner doesn't have")
        try await refused(start + #""fx_rates": {"pair": "USDINR", "date": "2026-11-23", "rate": 90}}"#, "fx_rates isn't a list")
        try await refused(start + #""fx_rates": [{"pair": "USDINR", "date": "2026-11-23", "rate": 90, "bank": "X"}]}"#,
                          "fx_rates, item 1 has bank, which a dollar rate doesn't have")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "transactions": [{"date": "2026-11-01", "amount": 5, "direction": "out", "description": "Y", "category": 5}]}]}"#,
                          "accounts, item 1, statement row 1 has a category that isn't words")
        // The file never says a row is or isn't a transfer: the app decides, and a move between the family's accounts always is one.
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "transactions": [{"date": "2026-11-01", "amount": 5, "direction": "out", "description": "Y", "is_transfer": false}]}]}"#,
                          "accounts, item 1, statement row 1 has is_transfer, which the family file doesn't set")
        try await refused(start + #""accounts": [{"person": "mother", "kind": "bank", "institution": "X", "transactions": [{"date": "2026-11-01", "amount": 5, "direction": "out", "description": "Y", "is_transfer": true, "category": "Transfer"}]}]}"#,
                          "accounts, item 1, statement row 1 has is_transfer, which the family file doesn't set")
    }

    /// A date in the file is read the way a statement's is, day before month: "05/11/2026" is 5 November 2026, not 11 May.
    func testADateWrittenDayFirstIsReadTheIndianWay() async throws {
        try write(#"""
        {"format": "tsp-family-file-1",
         "people": [{"ref": "mother", "name": "Usha Example", "label": "Mother"}],
         "accounts": [{"ref": "savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank",
                       "balances": [{"as_of": "05/11/2026", "amount": 1000}, {"as_of": "2026-10-20", "amount": 900}]}],
         "fixed_deposits": [{"person": "mother", "bank": "Made-up Bank", "principal": 100000, "rate": 6.5, "start_date": "01/02/2026"}]}
        """#)
        _ = try await FamilyFile.load(file, into: engine)
        let balance = try await count("select count(*) from balances where as_of = '2026-11-05'")
        XCTAssertEqual(balance, 1)
        let deposit = try await count("select count(*) from fixed_deposits where start_date = '2026-02-01'")
        XCTAssertEqual(deposit, 1)
        let people = try await engine.store.people()
        let mother = try XCTUnwrap(people.first).id
        let banks = try await engine.store.bankAccounts(person: mother)
        XCTAssertEqual(banks.first?.balance ?? 0, 1000, accuracy: 0.001, "the newest balance shows")
    }

    /// Money moved between the family's own accounts counts as a transfer, with the category "Transfer", and stays out
    /// of spending, whether the file's category "Transfer" or the row's words say so. A category marked as Harsh's own
    /// decides alone, as in the app: it beats the words.
    func testAMoveBetweenOwnAccountsIsATransferEvenWithACategoryGiven() async throws {
        try write(#"""
        {"format": "tsp-family-file-1",
         "people": [{"ref": "mother", "name": "Usha Example", "label": "Mother"}],
         "accounts": [{"ref": "savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank", "transactions": [
           {"date": "2026-11-05", "description": "SELF TRANSFER TO OWN ACCOUNT", "amount": 24500, "direction": "out", "category": "Food"},
           {"date": "2026-11-05", "description": "NEFT TO SISTER", "amount": 20000, "direction": "out", "category": "Transfer"},
           {"date": "2026-11-06", "description": "MADE-UP SHOP", "amount": 99, "direction": "out", "category": "Home", "category_by": "you"},
           {"date": "2026-11-07", "description": "UPI/MADE-UP SWEEPER/CLEANING", "amount": 2000, "direction": "out", "category": "Home", "category_by": "you"},
           {"date": "2026-11-07", "description": "UPI/PAID TO SELF HELP GROUP", "amount": 700, "direction": "out", "category": "Gifts and family", "category_by": "you"},
           {"date": "2026-11-08", "description": "NEFT TO MADE-UP AUNT", "amount": 1500, "direction": "out", "category": "Transfer", "category_by": "you"}]}]}
        """#)
        _ = try await FamilyFile.load(file, into: engine)
        let rows = try await engine.store.transactions(person: nil)
        for words in ["SELF TRANSFER TO OWN ACCOUNT", "NEFT TO SISTER", "NEFT TO MADE-UP AUNT"] {
            let row = rows.first { $0.description == words }
            XCTAssertEqual(row?.isTransfer, true, words)
            XCTAssertEqual(row?.category, "Transfer", words)
        }
        XCTAssertEqual(rows.first { $0.description == "NEFT TO MADE-UP AUNT" }?.categoryBy, "you", "Harsh's own category stays his")
        for (words, category) in [("MADE-UP SHOP", "Home"), ("UPI/MADE-UP SWEEPER/CLEANING", "Home"), ("UPI/PAID TO SELF HELP GROUP", "Gifts and family")] {
            let row = rows.first { $0.description == words }
            XCTAssertEqual(row?.isTransfer, false, words)
            XCTAssertEqual(row?.category, category, words)
        }

        // November's spending is the shop, the sweeper and the group, and no transfer.
        let spent = try await engine.store.categoryTotals(direction: "out", month: "2026-11", person: nil)
        XCTAssertEqual(spent.map(\.category), ["Home", "Gifts and family"])
        XCTAssertEqual(spent.first?.total ?? 0, 2099, accuracy: 0.001)
        XCTAssertEqual(spent.last?.total ?? 0, 700, accuracy: 0.001)
    }

    /// Money one person sends to another's account shows up twice in the file, once going out and once coming in. Each row
    /// is told by its own words, the other person's name, with no SELF words, and both are marked as a transfer, so the
    /// money is neither spending nor income, whatever it was for: rent paid to someone in the family is a transfer too
    /// (Harsh, 13 December 2026). Rows are never paired by amount and date (Harsh, 13 December 2026: "We don't always
    /// have to guess based on that X amount entered on this account and then, on the same day, X amount left"), and only
    /// a family member's full name counts (Harsh, 13 December 2026, naming the three of them in full: "only look out for
    /// the following names"), so "NEFT FROM USHA", with a first name alone, stays income until Harsh files it as a
    /// transfer. The next day's check leaves it all as it is.
    func testMoneyBetweenTwoPeoplesAccountsIsATransferOnBothSides() async throws {
        try write(#"""
        {"format": "tsp-family-file-1",
         "people": [{"ref": "me", "name": "Kavi Example", "label": "Me"}, {"ref": "mother", "name": "Usha Example", "label": "Mother"}],
         "accounts": [
           {"ref": "mother-savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank", "transactions": [
             {"date": "2026-11-05", "description": "NEFT TO KAVI EXAMPLE", "amount": 10000, "direction": "out"},
             {"date": "2026-11-05", "description": "UPI/SWIGGY/ORDER", "amount": 500, "direction": "out"},
             {"date": "2026-11-10", "description": "NEFT TO KAVI EXAMPLE FOR RENT", "amount": 4000, "direction": "out"}]},
           {"ref": "me-savings", "person": "me", "kind": "bank", "institution": "Other Made-up Bank", "transactions": [
             {"date": "2026-11-06", "description": "NEFT FROM USHA", "amount": 10000, "direction": "in"},
             {"date": "2026-11-10", "description": "NEFT FROM USHA EXAMPLE", "amount": 4000, "direction": "in"}]}]}
        """#)
        func checkPaired(_ when: String) async throws {
            let rows = try await engine.store.transactions(person: nil)
            for words in ["NEFT TO KAVI EXAMPLE", "NEFT TO KAVI EXAMPLE FOR RENT", "NEFT FROM USHA EXAMPLE"] {
                let row = rows.first { $0.description == words }
                XCTAssertEqual(row?.isTransfer, true, "\(words), \(when)")
                XCTAssertEqual(row?.category, "Transfer", "\(words), \(when)")
            }
            XCTAssertEqual(rows.first { $0.description == "UPI/SWIGGY/ORDER" }?.isTransfer, false, when)
            XCTAssertEqual(rows.first { $0.description == "NEFT FROM USHA" }?.isTransfer, false, "a first name alone, \(when)")
            // Spending is only the food; the only money in is the row that doesn't name her in full.
            let spent = try await engine.store.categoryTotals(direction: "out", month: "2026-11", person: nil)
            XCTAssertEqual(spent.map(\.total).reduce(0, +), 500, accuracy: 0.001, when)
            let earned = try await engine.store.categoryTotals(direction: "in", month: "2026-11", person: nil)
            XCTAssertEqual(earned.map(\.total).reduce(0, +), 10000, accuracy: 0.001, when)
        }

        // Loading the file marks them on its own.
        _ = try await FamilyFile.load(file, into: engine)
        try await checkPaired("straight after loading")
        // The daily work runs the same check again, and it changes nothing.
        try await engine.markTransfers()
        try await checkPaired("after the next day's check")
    }

    /// A check run on the family's figures reads no file and asks for no Claude key, so it never calls Claude; the real
    /// app with no key still asks for one.
    func testACheckOnTheFamilysFiguresReadsNoFileAndAsksForNoKey() async throws {
        let checkRoot = URL(fileURLWithPath: "/tmp/tspf-\(UUID().uuidString.prefix(6))-check", isDirectory: true)
        let check = Engine(paths: AppPaths(root: checkRoot), secrets: MemorySecretStore(), model: FamilyFile.NoReading())
        try await check.start()
        defer { Task { await check.stop(); try? FileManager.default.removeItem(at: checkRoot) } }
        try write(Self.madeUp)
        _ = try await FamilyFile.load(file, into: check)
        let needs = await check.needsYou()
        XCTAssertFalse(needs.contains { $0.kind == .key }, "\(needs.map(\.title))")

        let paper = checkRoot.appendingPathComponent("statement.pdf")
        try PipelineTests.makePDF(PipelineTests.statementLines, to: paper)
        let read = await check.upload([paper])
        guard case .failed(let message) = read.first?.outcome else { return XCTFail("a file was read: \(String(describing: read.first?.outcome))") }
        XCTAssertTrue(message.contains("files aren't read"), message)

        let realRoot = URL(fileURLWithPath: "/tmp/tspf-\(UUID().uuidString.prefix(6))-real", isDirectory: true)
        let real = Engine(paths: AppPaths(root: realRoot), secrets: MemorySecretStore())
        try await real.start()
        defer { Task { await real.stop(); try? FileManager.default.removeItem(at: realRoot) } }
        let realNeeds = await real.needsYou()
        XCTAssertTrue(realNeeds.contains { $0.kind == .key }, "the real app with no key asks for one")
    }
}
