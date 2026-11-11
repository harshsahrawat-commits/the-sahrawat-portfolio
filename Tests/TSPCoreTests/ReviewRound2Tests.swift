import XCTest
@testable import TSPCore

/// Second review of stage 1 (after commit e6a03ee): problems still open, written as tests that should pass once fixed.
/// Made-up names, numbers and places only. Each test fails on e6a03ee.
final class ReviewRound2Tests: XCTestCase {
    let family: [Redactor.FamilyMember] = [.init(personId: 1, name: "Rohan Testkumar"), .init(personId: 2, name: "Meera Testkumar")]

    func clean(_ text: String) -> String { Redactor(family: family).redact(text).text }

    func assertGone(_ words: [String], from text: String, file: StaticString = #filePath, line: UInt = #line) {
        let out = clean(text)
        for w in words { XCTAssertFalse(out.contains(w), "\"\(w)\" would be sent to Claude:\n\(out)", file: file, line: line) }
    }

    // MARK: Data loss

    /// The address rule replaces whole CSV/XLSX rows (6-digit balance + a "place word" such as india, state, gurgaon,
    /// opp, or "pin" inside "shopping"), so those transactions never reach the reader.
    func testStatementRowsAreNotRemovedAsAddresses() {
        let out = clean("""
        Date | Narration | Debit | Credit | Balance
        03/10/2026 | UPI-AMAZON INDIA-PAYMENT | 2499.00 | | 152340.75
        04/10/2026 | POS SHOPPING MALL GURGAON | 1200.00 | | 151140.75
        05/10/2026 | NEFT-STATE BANK OF INDIA-SALARY | | 85000.00 | 236140.75
        06/10/2026 | ATM WDL OPP CITY MALL | 5000.00 | | 231140.75
        """)
        for amount in ["2499.00", "1200.00", "85000.00", "5000.00"] {
            XCTAssertTrue(out.contains(amount), "the row with \(amount) was removed:\n\(out)")
        }
    }

    // MARK: Personal details that still go out

    /// The usual statement header: address lines without a PIN or an "Address" label.
    func testAddressLinesWithoutPINAreRemoved() {
        assertGone(["PALM GROVE", "INDIRANAGAR"], from: """
        MR ROHAN TESTKUMAR
        FLAT 4B, PALM GROVE SOCIETY
        12TH CROSS, INDIRANAGAR
        BENGALURU 560038
        Statement of Account
        """)
    }

    /// "Mr <name>" swallows the newline and the "Address" label, so the address under it leaks.
    func testTitledNameDoesNotSwallowTheAddressLabel() {
        assertGone(["Lotus Apartments", "Baner Road"], from: """
        Mr Sameer Joshi
        Address: 12 Lotus Apartments, Baner Road
        Pune 411045
        """)
    }

    func testPhoneWithSpacesLowercasePANAndUppercaseTitles() {
        assertGone(["98765 43210", "abcde1234f", "SAMEER", "JOSHI"], from: """
        Mobile: +91 98765 43210
        PAN abcde1234f
        Dear MR SAMEER JOSHI,
        """)
    }

    /// Payee names that share a part of the narration with numbers or amounts, or that are more than four words.
    func testPayeeNamesNextToNumbersAreRemoved() {
        assertGone(["ANAND", "KRISHNAN"], from: """
        NEFT HDFC0000001 ANAND KRISHNAN 5,000.00 Cr
        BY CLG ANAND KRISHNAN 5,000.00
        CHQ DEP 123456 ANAND KRISHNAN 5,000.00
        TRANSFER FROM 1234567890 ANAND KRISHNAN 5,000.00
        UPI-ANAND KRISHNAN 12,000.00
        05/10/26 UPI-ANAND KRISHNAN-ANANDK@OKAXIS-UTIB0001234-412345678901-RENT 0000412345678901 05/10/26 12,000.00 23,000.00
        """)
    }

    /// A name with one word that is also a merchant or fund word (Aditya, Tata, Gold...) is kept whole.
    func testNamesContainingMerchantWordsAreRemoved() {
        assertGone(["SHARMA", "RAO", "KUMAR"], from: """
        UPI/DR/412345678901/ADITYA SHARMA/HDFC/aditya.s@okhdfcbank/gift 1,000.00
        UPI/DR/412345678902/TATA RAO/ICIC/tr@ybl/loan 1,000.00
        UPI/DR/412345678903/GOLD KUMAR/ICIC/gk@ybl/x 100.00
        """)
    }

    /// Price requests go to Yahoo with the list of ISINs held; the request should not name the family.
    func testPriceRequestsDoNotNameTheFamily() {
        XCTAssertFalse(PriceUpdater.userAgent.lowercased().contains("sahrawat"), "the User-Agent ties the family name to the holdings list")
    }

    // MARK: Double counting

    /// A bank alert email (reference, no balance) and the statement row for the same payment (balance) are one payment.
    func testAlertEmailAndStatementRowAreCountedOnce() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr2-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore([SecretService.claudeKey + "\u{1F}x": "made-up-key"]),
                            model: PipelineTests.ScriptedModel { _ in [:] })
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let me = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "Add person")
        let people = try await engine.store.people()
        func apply(_ x: JSONValue, source: String) async throws {
            _ = try await engine.db.batch("probe", source: source) { tx in
                try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: []), documentId: nil, documentPerson: me, source: source).apply(x)
            }
        }
        let alert: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank",
            "accounts": [["ref": "XXXXXX1234", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": [["account_ref": "XXXXXX1234", "date": "2026-10-05", "description": "UPI payment to made up grocer",
                              "amount": 2500, "direction": "out", "ref": "412345678901"]]]
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": "2026-10-31",
            "accounts": [["ref": "001234561234", "kind": "bank", "institution": "Made Up Bank", "currency": "INR",
                          "opening_balance": 30000, "closing_balance": 27500]],
            "transactions": [["account_ref": "001234561234", "date": "2026-10-05", "description": "UPI/DR/412345678901/MADE UP GROCER/YESB",
                              "amount": 2500, "direction": "out", "balance_after": 27500]]]
        try await apply(alert, source: "email")
        try await apply(statement, source: "upload")
        let n = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(n, 1, "the same payment was saved twice, so spending for the month is doubled")
    }
}
