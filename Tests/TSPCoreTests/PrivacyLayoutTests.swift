import XCTest
@testable import TSPCore

/// Feeds many made-up statement layouts through the cleaning step and checks that no made-up name, address,
/// address, phone number, PAN, account number or email survives, that names and UPI ids go as they are, that every
/// amount and date stays, and that everything comes back exactly on the Mac.
final class PrivacyLayoutTests: XCTestCase {
    let family: [Redactor.FamilyMember] = [.init(personId: 1, name: "Rohan Testkumar"), .init(personId: 2, name: "Meera Testkumar"),
                                           .init(personId: 3, name: "Isha Testkumar")]

    /// Made-up identifiers a fraudster could use: these must never leave the Mac (Harsh's option b, 2026-11-11).
    let secrets = ["PALM GROVE", "INDIRANAGAR", "Lotus", "LOTUS", "BANER", "Whitefield", "Sector 21", "Gurugram",
                   "ABCDE1234F", "abcde1234f", "PQRST6789K", "9876543210", "98765 43210", "87654 32109", "rohan.t@example.com",
                   "meera.t@example.com", "001234567890", "50100123456789",
                   "1234567/89", "1208160000123456", "IN30000012345678", "77665544", "88776655443", "416021XXXXXX1234"]

    /// Made-up names, shop names, fund names and UPI ids: these go as they are (Harsh's decisions, 2026-11-11).
    let names = ["ROHAN TESTKUMAR", "SAMEER JOSHI", "ANAND KRISHNAN", "PRIYA", "SUNITA DEVI", "VIKRAM MEHTA", "KIRAN GUPTA",
                 "MEERA TESTKUMAR", "ISHA TESTKUMAR", "Rohan Testkumar", "Sameer Joshi", "SWIGGY", "HDFC Mid Cap Fund",
                 "RELIANCE INDUSTRIES LTD", "Made Up Flexi Cap Fund", "rohan.t@oksbi", "priya99@ybl", "ANANDK@OKAXIS"]

    let layouts: [String] = [
        // SBI-style PDF header and rows
        """
        STATE BANK OF INDIA
        Account Name : MR ROHAN TESTKUMAR
        Address : FLAT 4B, PALM GROVE SOCIETY
                  12TH CROSS, INDIRANAGAR
                  BENGALURU 560038
        Account Number : 001234567890
        CIF No : 88776655443
        Email : rohan.t@example.com   Mobile : +91 98765 43210
        Txn Date Value Date Description Ref No./Cheque No. Debit Credit Balance
        01 Oct 2026 01 Oct 2026 BY TRANSFER-NEFT*HDFC0000123*N2741234567*SAMEER JOSHI-- 25,000.00 1,25,000.00
        03 Oct 2026 03 Oct 2026 TO TRANSFER-UPI/DR/412345678901/PRIYA/YESB/priya99@ybl/dinner-- 800.00 1,24,200.00
        05 Oct 2026 05 Oct 2026 BY CLG ANAND KRISHNAN 5,000.00 1,29,200.00
        """,
        // HDFC-style
        """
        HDFC BANK Ltd.
        MR. ROHAN TESTKUMAR
        12 LOTUS APARTMENTS, BANER ROAD
        PUNE 411045 MAHARASHTRA INDIA
        Cust ID : 77665544   Account No : 50100123456789
        Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance
        05/10/26 UPI-ANAND KRISHNAN-ANANDK@OKAXIS-UTIB0001234-412345678901-RENT 0000412345678901 05/10/26 12,000.00 23,000.00
        06/10/26 NEFT CR-ICIC0000001-VIKRAM MEHTA-SALARY OCT-ICICN5201234 06/10/26 85,000.00 1,08,000.00
        07/10/26 POS 416021XXXXXX1234 SWIGGY BANGALORE 07/10/26 450.00 1,07,550.00
        """,
        // Kotak CSV export
        """
        Sl. No. | Transaction Date | Value Date | Description | Chq / Ref No. | Amount | Dr / Cr | Balance
        1 | 03-10-2026 | 03-10-2026 | UPI/SUNITA DEVI/412345678902/Groceries | UPI-412345678902 | 2499.00 | DR | 152340.75
        2 | 04-10-2026 | 04-10-2026 | IMPS-412345678903-KIRAN GUPTA-SBIN-XX4321-gift | IMPS-412345678903 | 1200.00 | DR | 151140.75
        3 | 05-10-2026 | 05-10-2026 | NEFT-STATE BANK OF INDIA-SALARY | NEFT | 85000.00 | CR | 236140.75
        4 | 06-10-2026 | 06-10-2026 | ATM WDL OPP CITY MALL KORAMANGALA | ATM | 5000.00 | DR | 231140.75
        """,
        // Canara-style with wrapped narrations and a joint holder
        """
        CANARA BANK
        Customer Name: MEERA TESTKUMAR
        Joint Holder: ISHA TESTKUMAR
        Address: H.No 221, Sector 21, Gurugram, Haryana - 122001
        PAN: PQRST6789K
        Date Particulars Deposits Withdrawals Balance
        08-10-2026 UPI/CR/412345678904/MEERA
        TESTKUMAR/CNRB/meera.t@example.com 10,000.00 2,41,140.75
        09-10-2026 CHQ DEP 123456 SAMEER JOSHI JAYANAGAR 3,000.00 2,44,140.75
        """,
        // CDSL CAS
        """
        CDSL Consolidated Account Statement for the period 01-10-2026 to 31-10-2026
        Dear Rohan Testkumar,
        PAN: ABCDE1234F  Email: rohan.t@example.com  Mobile: 9876543210
        Address: 7, Whitefield Main Road, Bengaluru 560066
        BO ID: 1208160000123456   DP ID & Client ID: IN30000012345678
        Folio No: 1234567/89
        INF179K01XQ0 HDFC Mid Cap Fund - Direct Plan - Growth 123.456 405.02 50,001.12
        INF200K01RJ1 SBI Small Cap Fund Direct Growth 50.000 180.50 9,025.00
        INE002A01018 RELIANCE INDUSTRIES LTD 10 1,388.50 13,885.00
        Total Portfolio Value 72,911.12
        """,
        // Fund house purchase confirmation email
        """
        From: Made Up AMC <service@madeupamc.example>
        Dear Mr Sameer Joshi,
        Your SIP of Rs. 5,000.00 in Made Up Flexi Cap Fund - Direct Growth (Folio 1234567/89) has been processed.
        Units allotted: 12.345 at NAV 405.0200 on 05-Oct-2026.
        For help call 87654 32109.
        """,
    ]

    func testNoMadeUpPersonalDetailSurvivesAnyLayout() {
        for (i, text) in layouts.enumerated() {
            let r = Redactor(family: family).redact(text)
            for s in secrets where text.contains(s) {
                XCTAssertFalse(r.text.contains(s), "layout \(i + 1): \"\(s)\" would be sent to Claude:\n\(r.text)")
            }
            for n in names where text.contains(n) {
                XCTAssertTrue(r.text.contains(n), "layout \(i + 1): name \"\(n)\" should go as it is:\n\(r.text)")
            }
            // Every amount and date in the layout is still there.
            let numbers = try! NSRegularExpression(pattern: #"\b\d{1,3}(?:,\d{2,3})*\.\d{2,4}\b|\b\d{4,7}\.\d{2}\b|\b\d{2}[/-]\d{2}[/-]\d{2,4}\b"#)
            let ns = text as NSString
            for m in numbers.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let value = ns.substring(with: m.range)
                XCTAssertTrue(r.text.contains(value), "layout \(i + 1): lost \(value):\n\(r.text)")
            }
            // No line is removed, and everything comes back exactly.
            XCTAssertEqual(r.text.components(separatedBy: "\n").count, text.components(separatedBy: "\n").count, "layout \(i + 1): a line was removed")
            XCTAssertEqual(r.restore(r.text), text, "layout \(i + 1) did not restore exactly")
        }
    }

    func testWordsTheReaderNeedsStay() {
        let r = Redactor(family: family).redact(layouts[4])
        for w in ["Consolidated Account Statement", "Mid Cap Fund", "Direct", "Growth", "INF179K01XQ0", "Total Portfolio Value", "SBI"] {
            XCTAssertTrue(r.text.contains(w), "lost \(w):\n\(r.text)")
        }
        let bank = Redactor(family: family).redact(layouts[1]).text
        for w in ["Narration", "Withdrawal", "Closing Balance", "SALARY", "SWIGGY", "UPI", "NEFT", "UTIB0001234"] {
            XCTAssertTrue(bank.contains(w), "lost \(w):\n\(bank)")
        }
    }

    func testMoreIdentifierShapes() {
        let text = """
        CIF No: 87654321
        Amex card 3782 822463 10005
        Aadhaar XXXX XXXX 1234
        UPI/ROHAN ELECTRONICS/x 500.00
        """
        let r = Redactor(family: family).redact(text)
        for gone in ["87654321", "3782 822463 10005", "XXXX XXXX 1234"] { XCTAssertFalse(r.text.contains(gone), "\(gone) would be sent:\n\(r.text)") }
        XCTAssertTrue(r.text.contains("UPI/ROHAN ELECTRONICS/x 500.00"), r.text)
        XCTAssertEqual(r.restore(r.text), text)
    }
}

extension PrivacyLayoutTests {
    /// Six-digit numbers that aren't PIN codes (adviser codes, fund lines) don't pull nearby lines into an address.
    func testOtherSixDigitNumbersAreNotAddresses() {
        let text = """
        Consolidated Account Statement
        HDFC Mid Cap Fund - Direct Plan - Growth
        ARN-123456 EUIN E654321
        Statement of Account
        """
        let r = Redactor(family: family).redact(text)
        XCTAssertEqual(r.text, text, "nothing here is an address:\n\(r.text)")
    }
}
