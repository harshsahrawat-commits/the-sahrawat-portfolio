import XCTest
@testable import TSPCore

/// Pure checks that need no database. All values are made up.
final class UnitTests: XCTestCase {
    func testIndianMoneyFormat() {
        XCTAssertEqual(Money.full(24862400), "₹2,48,62,400")
        XCTAssertEqual(Money.full(73550), "₹73,550")
        XCTAssertEqual(Money.full(999), "₹999")
        XCTAssertEqual(Money.full(-1234567), "-₹12,34,567")
        XCTAssertEqual(Money.short(184000), "₹1.84 L")
        XCTAssertEqual(Money.short(28100000), "₹2.81 Cr")
        XCTAssertEqual(Money.short(50000), "₹50,000")
        XCTAssertEqual(Money.full(1234.5, paise: true), "₹1,234.50")
        XCTAssertEqual(Money.parse("1,23,456.78"), 123456.78)
        XCTAssertEqual(Money.parse("(1,200.00)"), -1200)
        XCTAssertEqual(Money.parse("₹ 2,000 Dr"), -2000)
    }

    func testDates() {
        XCTAssertEqual(Dates.normalize("31/03/2027"), "2027-03-31")
        XCTAssertEqual(Dates.normalize("05-Nov-2026"), "2026-11-05")
        XCTAssertEqual(Dates.normalize("2026-11-05"), "2026-11-05")
        XCTAssertNil(Dates.normalize("not a date"))
        XCTAssertEqual(Dates.daysBetween("2026-01-01", "2026-01-31"), 30)
    }

    func testRedactorRemovesPersonalDetails() {
        let r = Redactor(family: [.init(personId: 1, name: "Rohan Testkumar"), .init(personId: 2, name: "Meera Testkumar")])
        let text = """
        Statement of Account
        Customer Name : ROHAN TESTKUMAR
        Address: Flat 12, Made Up Apartments
        Sample Road, Kochi 682001
        Account No: 001234567890  IFSC: SBIN0000001
        PAN: ABCDE1234F
        Email: rohan.test@example.com  Mobile: 9876543210
        Joint holder: Meera Testkumar
        05/11/2026 UPI/ANAND KRISHNAN/paytm-12345@ptys/Payment 1,200.00 45,300.50
        06/11/2026 POS SWIGGY BANGALORE 450.00 44,850.50
        Folio No: 1234567/89
        HDFC Mid Cap Fund - Direct Plan - Growth  INF179K01XQ0  123.456 units
        """
        let out = r.redact(text)
        for secret in ["ROHAN", "Rohan", "Testkumar", "TESTKUMAR", "Meera", "001234567890", "ABCDE1234F", "rohan.test@example.com",
                       "9876543210", "Made Up Apartments", "682001", "ANAND KRISHNAN", "paytm-12345@ptys", "1234567/89"] {
            XCTAssertFalse(out.text.contains(secret), "still contains \(secret)\n\(out.text)")
        }
        // What Claude needs to read the statement stays.
        for keep in ["1,200.00", "45,300.50", "05/11/2026", "SWIGGY", "INF179K01XQ0", "HDFC Mid Cap Fund", "123.456", "SBIN0000001"] {
            XCTAssertTrue(out.text.contains(keep), "lost \(keep)\n\(out.text)")
        }
        // Placeholders come back on the Mac.
        XCTAssertEqual(out.restore("[PERSON_1]"), "ROHAN TESTKUMAR", "restores exactly as written")
        let acct = out.map.first { $0.value == "001234567890" }?.key
        XCTAssertNotNil(acct)
        XCTAssertEqual(out.restore("Account \(acct!)"), "Account 001234567890")
    }

    func testAMFIParsingBothLayouts() {
        let text = """
        Scheme Code;ISIN Div Payout/ ISIN Growth;ISIN Div Reinvestment;Scheme Name;Plan;Option;Net Asset Value;Date

        Open Ended Schemes(Equity Scheme - Mid Cap Fund)

        Test Mutual Fund

        100001;INF000T01AB1;-;Test Mid Cap Fund;Direct Plan;Growth Option;123.4567;09-Nov-2026
        100002;INF000T01AC9;INF000T01AD7;Test Old Layout Fund - Growth;45.67;09-Nov-2026
        """
        let navs = PriceUpdater.parseAMFI(text)
        XCTAssertEqual(navs["INF000T01AB1"]?.nav, 123.4567)
        XCTAssertEqual(navs["INF000T01AB1"]?.date, "2026-11-09")
        XCTAssertEqual(navs["INF000T01AC9"]?.nav, 45.67)
        XCTAssertEqual(navs["INF000T01AD7"]?.nav, 45.67)
    }

    func testMIMEParsesMultipartWithPDF() {
        let pdf = Data("%PDF-1.4 made up".utf8).base64EncodedString()
        let raw = """
        From: =?UTF-8?B?VGVzdCBCYW5r?= <alerts@testbank.example>
        Subject: Your statement for October
        Date: Tue, 10 Nov 2026 09:30:00 +0530
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="XYZ"

        --XYZ
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        Dear customer, your statement is attached. Amount =E2=82=B91,200 debited.
        --XYZ
        Content-Type: application/pdf; name="statement.pdf"
        Content-Disposition: attachment; filename="statement.pdf"
        Content-Transfer-Encoding: base64

        \(pdf)
        --XYZ--
        """.replacingOccurrences(of: "\n", with: "\r\n")
        let m = MIME.parse(Data(raw.utf8))
        XCTAssertEqual(m.from, "Test Bank <alerts@testbank.example>")
        XCTAssertEqual(m.fromAddress, "alerts@testbank.example")
        XCTAssertEqual(m.subject, "Your statement for October")
        XCTAssertTrue(m.text.contains("₹1,200 debited"))
        XCTAssertEqual(m.attachments.count, 1)
        XCTAssertEqual(m.attachments.first?.fileName, "statement.pdf")
        XCTAssertEqual(m.attachments.first?.data, Data("%PDF-1.4 made up".utf8))
    }

    func testCategorizerAndRules() {
        let c = Categorizer(rules: [])
        XCTAssertEqual(c.categorize(description: "UPI/SWIGGY/swiggy@icici/Food", direction: "out").category, "Food")
        XCTAssertEqual(c.categorize(description: "PENSION CREDIT PCDA NAVY", direction: "in").category, "Pension")
        XCTAssertEqual(c.categorize(description: "Something odd", direction: "out").category, "Other")
        let key = Categorizer.merchantKey("UPI/LOCAL KIRANA STORE/q123@ybl/Paid")
        let learned = Categorizer(rules: [CategoryRule(id: 1, pattern: key, category: "Groceries", direction: "out", fromYou: true)])
        let r = learned.categorize(description: "UPI/LOCAL KIRANA STORE/q999@ybl/Paid again", direction: "out")
        XCTAssertEqual(r.category, "Groceries")
        XCTAssertEqual(r.by, "you")
    }

    func testClassifier() {
        XCTAssertEqual(Classifier.guess(text: "CDSL Consolidated Account Statement for October").docType, "cas")
        XCTAssertEqual(Classifier.guess(text: "HDFC BANK Statement of account Opening Balance Closing Balance").institution, "HDFC Bank")
        XCTAssertEqual(Classifier.institution(forEmail: "eCAS@cdslstatement.com"), "CDSL")
        XCTAssertTrue(MailService.looksMoney(address: "noreply@somefund-amc.example", subjects: ["Your SIP is registered", "NAV update"]))
        XCTAssertFalse(MailService.looksMoney(address: "friend@example.com", subjects: ["Dinner?", "Photos"]))
    }

    func testSchemaSplitKeepsFunctionsWhole() {
        let parts = Schema.splitStatements(Schema.migration1)
        XCTAssertTrue(parts.contains { $0.contains("create or replace function tsp_undo_batch") && $0.contains("end $$") })
        XCTAssertGreaterThan(parts.count, 20)
    }

    func testChunkAndMerge() {
        let text = (1...6).map { "--- Page \($0) ---\n" + String(repeating: "x", count: 400) }.joined(separator: "\n")
        let chunks = DocumentReader.chunk(text, limit: 1000)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.joined().filter { $0 == "x" }.count, 2400)
        let a: JSONValue = ["doc_type": "bank_statement", "accounts": [["ref": "[ACCT_1]", "opening_balance": 100, "closing_balance": nil]], "transactions": [["amount": 1]]]
        let b: JSONValue = ["doc_type": "bank_statement", "accounts": [["ref": "[ACCT_1]", "opening_balance": nil, "closing_balance": 50]], "transactions": [["amount": 2]]]
        let m = DocumentReader.merge([a, b])
        XCTAssertEqual(m["transactions"]?.array?.count, 2)
        XCTAssertEqual(m["accounts"]?.array?.first?["opening_balance"]?.double, 100)
        XCTAssertEqual(m["accounts"]?.array?.first?["closing_balance"]?.double, 50)
    }

    func testReadingSchemaIsStrict() {
        // Every object must forbid extra keys and list all keys as required (structured outputs rule).
        func check(_ v: JSONValue, _ path: String) {
            if let o = v.object {
                if o["type"]?.string == "object" {
                    XCTAssertEqual(o["additionalProperties"], .bool(false), path)
                    let props = Set(o["properties"]?.object?.keys.map { $0 } ?? [])
                    let req = Set(o["required"]?.array?.compactMap(\.string) ?? [])
                    XCTAssertEqual(props, req, path)
                }
                for (k, child) in o { check(child, path + "." + k) }
            } else if let a = v.array {
                for (i, child) in a.enumerated() { check(child, path + "[\(i)]") }
            }
        }
        check(ReadingSchema.schema, "schema")
        // Structured outputs allow at most 16 union-typed fields and 24 optional ones; this schema uses none.
        let text = ReadingSchema.schema.encodedString()
        XCTAssertFalse(text.contains("anyOf"))
        XCTAssertFalse(text.contains("\"null\""))
        XCTAssertEqual(DocumentReader.emptyToNull(["a": "", "b": ["c": " "], "d": "x"]), ["a": nil, "b": ["c": nil], "d": "x"])
    }

    func testSVGFreeTextHTMLStrip() {
        XCTAssertEqual(HTMLText.strip("<p>Units <b>allotted</b>: 12.5</p><style>p{}</style>"), "Units allotted: 12.5")
    }
}
