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

    /// Money moved between the family's own accounts counts as a transfer even when the file gives the row a category.
    func testAMoveBetweenOwnAccountsIsATransferEvenWithACategoryGiven() async throws {
        try write(#"""
        {"format": "tsp-family-file-1",
         "people": [{"ref": "mother", "name": "Usha Example", "label": "Mother"}],
         "accounts": [{"ref": "savings", "person": "mother", "kind": "bank", "institution": "Made-up Bank", "transactions": [
           {"date": "2026-11-05", "description": "SELF TRANSFER TO OWN ACCOUNT", "amount": 24500, "direction": "out", "category": "Transfer"},
           {"date": "2026-11-06", "description": "MADE-UP SHOP", "amount": 99, "direction": "out", "category": "Home", "category_by": "you"}]}]}
        """#)
        _ = try await FamilyFile.load(file, into: engine)
        let rows = try await engine.store.transactions(person: nil)
        XCTAssertEqual(rows.first { $0.description == "SELF TRANSFER TO OWN ACCOUNT" }?.isTransfer, true)
        XCTAssertEqual(rows.first { $0.description == "SELF TRANSFER TO OWN ACCOUNT" }?.category, "Transfer")
        XCTAssertEqual(rows.first { $0.description == "MADE-UP SHOP" }?.isTransfer, false)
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
