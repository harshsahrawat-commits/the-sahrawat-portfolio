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
}
