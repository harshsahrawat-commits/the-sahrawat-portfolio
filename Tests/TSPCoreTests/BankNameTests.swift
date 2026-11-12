import XCTest
@testable import TSPCore

/// Look-alike bank and broker names are never taken for each other (issue #8). All values are made up.
final class BankNameTests: XCTestCase {
    func testKnownNamesAreToldApartByTheirFullNames() {
        let pairs: [(String, String)] = [
            ("Bank of Baroda", "Bank of Baroda"), ("BANK OF INDIA", "Bank of India"), ("Central Bank of India", "Central Bank of India"),
            ("State Bank of India", "SBI"), ("Union Bank of India", "Union Bank of India"), ("Punjab National Bank", "Punjab National Bank"),
            ("Punjab & Sind Bank", "Punjab & Sind Bank"), ("ICICI Bank Ltd", "ICICI Bank"), ("ICICI Securities Limited", "ICICI Securities"),
            ("HDFC Bank", "HDFC Bank"), ("HDFC Securities", "HDFC Securities"), ("South Indian Bank", "South Indian Bank"),
            ("Indian Bank", "Indian Bank"), ("Indian Overseas Bank", "Indian Overseas Bank"), ("Zerodha Broking Limited", "Zerodha"),
        ]
        for (written, known) in pairs { XCTAssertEqual(Classifier.canonical(written), known, written) }
        XCTAssertEqual(Classifier.guess(text: "CENTRAL BANK OF INDIA\nStatement of account\nOpening balance").institution, "Central Bank of India")
    }

    /// Two accounts at look-alike banks with the same last four digits stay two accounts.
    func testLookAlikeBanksWithTheSameLastFourDigitsStayApart() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspn-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let model = FakeModel([:])
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")

        func statement(_ bank: String, _ ref: String, _ n: Int) -> JSONValue {
            ["doc_type": "bank_statement", "institution": .string(bank), "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
             "accounts": [["ref": .string(ref), "kind": "bank", "institution": .string(bank), "opening_balance": 100, "closing_balance": .number(100 + Double(n)), "currency": "INR"]],
             "transactions": [["account_ref": .string(ref), "date": "2026-10-05", "description": .string("SALARY \(n)"), "amount": .number(Double(n)), "direction": "in", "balance_after": .number(100 + Double(n)), "ref": ""]]]
        }
        var n = 0
        func read(_ bank: String, _ ref: String) async throws {
            n += 1
            model.answer = statement(bank, ref, n)
            let file = root.appendingPathComponent("statement-\(n).csv")
            try Data("Date,Narration,Amount\n05/10/2026,SALARY \(n),\(n).00\n".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        try await read("Bank of India", "000123451234")
        try await read("Bank of Baroda", "XXXXXXXX1234")           // look-alike name, same last four digits
        try await read("Punjab National Bank", "XXXXXX1234")
        try await read("Punjab & Sind Bank", "XXXXXX1234")
        try await read("Saraswat Co-operative Bank", "XXXX1234")    // not a known bank
        try await read("Saraswat Bank", "XXXX1234")                 // different full name: kept apart
        try await read("BANK OF INDIA", "XXXXXXXX1234")             // the same bank written differently: joins the first
        try await read("Saraswat Co-operative Bank Ltd", "XXXX1234") // the same unknown bank with "Ltd": joins
        let accounts = try await engine.store.accounts().filter { $0.kind == "bank" }.map(\.institution).sorted()
        XCTAssertEqual(accounts, ["Bank of Baroda", "Bank of India", "Punjab & Sind Bank", "Punjab National Bank", "Saraswat Bank", "Saraswat Co-operative Bank"])
        await engine.stop()
    }

    /// Two deposits at one bank with the same amount and start date but different numbers stay two deposits.
    func testTwoDepositsWithDifferentNumbersStayApart() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspq-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let model = FakeModel([:])
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        for (i, number) in ["FD-0001", "FD-0002", "FD-0001"].enumerated() {
            model.answer = ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar",
                            "fixed_deposits": [["bank": "Test Bank", "number_ref": .string(number), "principal": 100_000, "rate": 7,
                                                "start_date": "2026-01-15", "maturity_date": "2027-01-15"]]]
            let file = root.appendingPathComponent("fd-\(i).txt")
            try Data("Fixed deposit advice \(i), made up".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        let fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.compactMap(\.number).sorted(), ["FD-0001", "FD-0002"], "the third advice repeats the first")
        await engine.stop()
    }

    // MARK: Review of #9, round 1

    func engine(_ model: FakeModel, _ tag: String) async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tsp\(tag)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        return (engine, root)
    }

    /// A short name written alone is the known bank; inside a longer name it is not.
    func testShortNamesPairWithTheirBank() {
        let pairs: [(String, String?)] = [("HDFC", "HDFC Bank"), ("ICICI", "ICICI Bank"), ("Kotak", "Kotak Mahindra Bank"), ("PNB", "Punjab National Bank"),
                                          ("The HDFC Bank Ltd.", "HDFC Bank"), ("HDFC Life", "HDFC Life"), ("HDFC Securities", "HDFC Securities"),
                                          ("ICICI Prudential", "ICICI Prudential Life"), ("Punjab and Sind Bank", "Punjab & Sind Bank"), ("Saraswat Bank", nil)]
        for (written, known) in pairs { XCTAssertEqual(Classifier.canonical(written), known, written) }
        XCTAssertEqual(Importer.institutionKey("Saraswat Co-operative Bank"), Importer.institutionKey("The Saraswat Co-op Bank Ltd"))
        XCTAssertEqual(Importer.institutionKey("Saraswat Cooperative Bank Limited"), Importer.institutionKey("Saraswat Co-op. Bank"))
        XCTAssertEqual(Importer.institutionKey("Ltd"), "", "a name that is only a suffix is no name")
    }

    /// The bank guess ignores the Reserve Bank and similar bodies, prefers the sender and the header, and matches whole words.
    func testTheBankGuessIsNotFooledByFootersOrPayees() {
        let footer = "\n\n\n" + String(repeating: "05/10 UPI/ANAND KRISHNAN/ICICI Bank/Rent 12,000.00\n", count: 40)
            + "Deposits are insured by DICGC. Regulated by the Reserve Bank of India. Member, Indian Banks' Association."
        XCTAssertEqual(Classifier.guess(text: "HDFC BANK LTD\nStatement of account" + footer).institution, "HDFC Bank")
        XCTAssertEqual(Classifier.guess(text: "Canara Bank\nStatement of account" + footer).institution, "Canara Bank")
        XCTAssertNil(Classifier.guess(text: "Statement of account\nRegulated by the Reserve Bank of India").institution, "not Bank of India")
        XCTAssertNil(Classifier.guess(text: "Member of the Indian Banks' Association").institution, "not Indian Bank")
        XCTAssertEqual(Classifier.guess(text: "Axis Bank\nStatement" + footer).institution, "Axis Bank", "a payee in a narration doesn't win")
        XCTAssertEqual(Classifier.guess(text: "Your ICICI Bank card was used", sender: "HDFC Bank Alerts <alerts@hdfcbank.net>").institution, "HDFC Bank",
                       "the sender's domain decides")
        XCTAssertEqual(Classifier.institution(forEmail: "Alerts <alerts@hdfcbank.net>"), "HDFC Bank")
    }

    /// An alert that says only "HDFC" joins the "HDFC Bank" account instead of starting a second one.
    func testAnAlertWithAShortNameJoinsTheAccount() async throws {
        let model = FakeModel([:])
        let (engine, root) = try await engine(model, "a")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        for (i, (bank, ref)) in [("HDFC Bank", "50100012341234"), ("HDFC", "XX1234"), ("The Saraswat Co-operative Bank", "XX9876"), ("Saraswat Co-op Bank Ltd", "XX9876")].enumerated() {
            model.answer = ["doc_type": "bank_statement", "institution": .string(bank), "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                            "accounts": [["ref": .string(ref), "kind": "bank", "institution": .string(bank), "currency": "INR"]],
                            "transactions": [["account_ref": .string(ref), "date": "2026-10-05", "description": .string("UPI \(i)"), "amount": .number(Double(i + 1)), "direction": "out"]]]
            let file = root.appendingPathComponent("alert-\(i).txt")
            try Data("A made-up bank alert, number \(i), with enough text to read".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        let banks = try await engine.store.accounts().filter { $0.kind == "bank" }.map(\.institution).sorted()
        XCTAssertEqual(banks, ["HDFC Bank", "The Saraswat Co-operative Bank"])
        await engine.stop()
    }

    /// Two unnumbered deposits in one statement stay two; one deposit written two ways is one; "SBI" and "State Bank of
    /// India" are one bank, saved under its known name.
    func testDepositsInOneStatementAndNumbersWrittenTwoWays() async throws {
        let model = FakeModel([:])
        let (engine, root) = try await engine(model, "d")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        func read(_ deposits: [JSONValue], _ n: Int) async throws {
            model.answer = ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar", "fixed_deposits": .array(deposits)]
            let file = root.appendingPathComponent("fd-\(n).txt")
            try Data("Fixed deposit advice \(n), made up".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        try await read([["bank": "Test Bank", "principal": 50_000, "rate": 7.0, "start_date": "2026-02-01"],
                        ["bank": "Test Bank", "principal": 50_000, "rate": 7.25, "start_date": "2026-02-01"]], 1)
        var fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.compactMap(\.rate).sorted(), [7.0, 7.25], "two deposits in one statement, each with its own rate")
        try await read([["bank": "Test Bank", "number_ref": "FD 0012 345", "principal": 80_000, "start_date": "2026-03-01"]], 2)
        try await read([["bank": "Test Bank", "number_ref": "0012345", "principal": 80_000, "rate": 7.1, "start_date": "2026-03-01"]], 3)
        try await read([["bank": "State Bank of India", "number_ref": "SBI-77", "principal": 20_000, "start_date": "2026-04-01"]], 4)
        try await read([["bank": "SBI", "number_ref": "SBI77", "principal": 20_000, "rate": 6.8, "start_date": "2026-04-01"]], 5)
        fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.count, 4)
        XCTAssertEqual(fds.filter { $0.principal == 80_000 }.count, 1, "FD 0012 345 and 0012345 are one deposit")
        XCTAssertEqual(fds.filter { $0.principal == 20_000 }.map(\.bank), ["SBI"], "saved under the known name, once")
        await engine.stop()
    }

    // MARK: Self-review of the round 1 fixes

    /// Short names belong to a bank's own items: a demat account or an insurer written "Kotak" or "HDFC" is not the bank.
    /// Names whose spaces were lost are still known; a contract note names its broker even when its bank comes first.
    func testShortNamesStayWithBanksAndSpacesCanBeLost() {
        XCTAssertNil(Classifier.canonical("HDFC", shortNames: false))
        XCTAssertEqual(Classifier.canonical("HDFCBank"), "HDFC Bank")
        XCTAssertEqual(Classifier.guess(text: "HDFCBANKLIMITED\nStatementofaccount").institution, "HDFC Bank")
        XCTAssertEqual(Classifier.guess(text: "Settlement bank: Kotak Mahindra Bank\nKotak Securities Limited\nContract Note").institution, "Kotak Securities")
        XCTAssertNil(Classifier.guess(text: "Regulated by the Reserve Bank of India Reserve Bank of India").institution, "two non-bank names side by side")
    }

    func testDemataccountNamedKotakIsNotTheBank() async throws {
        let model = FakeModel([:])
        let (engine, root) = try await engine(model, "k")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        for (i, (kind, bank, ref)) in [("bank", "Kotak", "XX4321"), ("demat", "Kotak", "1208160000012345")].enumerated() {
            model.answer = ["doc_type": "bank_statement", "institution": .string(bank), "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                            "accounts": [["ref": .string(ref), "kind": .string(kind), "institution": .string(bank), "currency": "INR"]]]
            let file = root.appendingPathComponent("k-\(i).txt")
            try Data("A made-up statement, number \(i), with enough text to read".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        let accounts = try await engine.store.accounts().map { "\($0.kind): \($0.institution)" }.sorted()
        XCTAssertEqual(accounts, ["bank: Kotak Mahindra Bank", "demat: Kotak"])
        await engine.stop()
    }

    /// A numbered deposit listed twice in one statement is one deposit; "FD/2026/0001" and "TD/2026/0001" are two;
    /// a deposit saved earlier under "State Bank of India" is found by an "SBI" advice; an unknown bank written two
    /// ways is one bank.
    func testDepositMatchingAcrossSpellingsAndListings() async throws {
        let model = FakeModel([:])
        let (engine, root) = try await engine(model, "s")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        func read(_ deposits: [JSONValue], _ n: Int) async throws {
            model.answer = ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar", "fixed_deposits": .array(deposits)]
            let file = root.appendingPathComponent("d-\(n).txt")
            try Data("Fixed deposit advice \(n), made up, enough text".utf8).write(to: file)
            _ = await engine.upload([file])
        }
        try await read([["bank": "Test Bank", "number_ref": "FD-0001", "principal": 10_000, "start_date": "2026-01-01"],
                        ["bank": "Test Bank", "number_ref": "FD-0001", "principal": 10_000, "rate": 7.0, "start_date": "2026-01-01"]], 1)
        try await read([["bank": "Test Bank", "number_ref": "FD/2026/0001", "principal": 20_000, "start_date": "2026-02-01"]], 2)
        try await read([["bank": "Test Bank", "number_ref": "TD/2026/0001", "principal": 30_000, "start_date": "2026-03-01"]], 3)
        _ = try await engine.store.add("fixed_deposits", ["bank": "State Bank of India", "number": "SB-9", "principal": 40_000], label: "made-up older row")
        try await read([["bank": "SBI", "number_ref": "SB-9", "principal": 40_000, "rate": 6.5]], 4)
        try await read([["bank": "The Saraswat Co-operative Bank", "number_ref": "SC-1", "principal": 50_000]], 5)
        try await read([["bank": "Saraswat Co-op Bank Ltd", "number_ref": "SC-1", "principal": 50_000, "rate": 7.2]], 6)
        let fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.map(\.principal).sorted(), [10_000, 20_000, 30_000, 40_000, 50_000])
        await engine.stop()
    }

    // MARK: Review of #9, round 2

    /// The letters-only fallback is only for text that lost its spaces; it prefers the name that comes first; and a
    /// curly apostrophe reads like a straight one.
    func testTheLettersOnlyFallbackIsOnlyForTextWithoutSpaces() {
        XCTAssertNil(Classifier.guess(text: "Please keep for your records. Thank you.").institution, "not EPFO")
        XCTAssertNil(Classifier.canonical("eyes bank"), "not Yes Bank")
        XCTAssertEqual(Classifier.canonical("HDFCBANKLTD"), "HDFC Bank")
        XCTAssertEqual(Classifier.flatMatch(in: "axisbankstatementpaytohdfcbank")?.name, "Axis Bank", "the first name wins")
        XCTAssertEqual(Classifier.canonical("Punjab & Sind Bank"), Classifier.canonical("Punjab and Sind Bank"))
        XCTAssertNil(Classifier.guess(text: "Member of the Indian Banks\u{2019} Association").institution, "a curly apostrophe is an apostrophe")
    }

    /// An unnumbered advice that matches both a numbered and an unnumbered saved deposit updates the unnumbered one.
    func testAnUnnumberedAdvicePrefersTheUnnumberedDeposit() async throws {
        let model = FakeModel([:])
        let (engine, root) = try await engine(model, "u")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "number": "FD-1", "principal": 60_000, "start_date": "2026-05-01", "rate": 6.0], label: "made up")
        _ = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "principal": 60_000, "start_date": "2026-05-01", "rate": 6.0], label: "made up")
        model.answer = ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar",
                        "fixed_deposits": [["bank": "Test Bank", "principal": 60_000, "rate": 7.5, "start_date": "2026-05-01"]]]
        let file = root.appendingPathComponent("u.txt")
        try Data("Fixed deposit advice, made up, no number printed".utf8).write(to: file)
        _ = await engine.upload([file])
        let fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.first { $0.number == "FD-1" }?.rate, 6.0, "the numbered deposit is left alone")
        XCTAssertEqual(fds.first { $0.number == nil }?.rate, 7.5)
        await engine.stop()
    }
}
