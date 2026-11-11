import XCTest
@testable import TSPCore

/// Final review of stage 1 (option b, commit b5523cf): postal addresses in statement headers, which usually have
/// no "Address" label. Under Harsh's option (b) an address must not reach Claude. Made-up names and places only.
/// Each test fails on b5523cf.
final class ReviewRound4Tests: XCTestCase {
    func assertAddressHidden(_ text: String, _ parts: [String], file: StaticString = #filePath, line: UInt = #line) {
        let r = Redactor(family: [.init(personId: 1, name: "Rohan Testkumar")]).redact(text)
        for p in parts { XCTAssertFalse(r.text.contains(p), "\"\(p)\" would be sent to Claude:\n\(r.text)", file: file, line: line) }
        XCTAssertEqual(r.restore(r.text), text, "restore not exact", file: file, line: line)
    }

    /// CAS-style header: address lines with no address keyword, city and PIN with a city not in the list.
    func testHeaderAddressWithoutKeywords() {
        assertAddressHidden("""
        Consolidated Account Statement
        ROHAN TESTKUMAR
        C/O MEERA TESTKUMAR, 22 GREEN AVENUE
        MODEL TOWN
        SONIPAT 131001
        PAN: ABCDE1234F
        """, ["22 GREEN AVENUE", "MODEL TOWN", "131001"])
    }

    func testBangaloreStyleLines() {
        assertAddressHidden("ROHAN TESTKUMAR\n#45, 2ND MAIN, HSR\nBANGALORE - 560102\nStatement of Account", ["#45, 2ND MAIN, HSR"])
    }

    func testDelhiStyleLines() {
        assertAddressHidden("ROHAN TESTKUMAR\nA-12 GREATER KAILASH PART 1\nNEW DELHI 110048\nStatement of Account", ["GREATER KAILASH"])
    }

    func testVillageAddressWithPinLabel() {
        assertAddressHidden("ROHAN TESTKUMAR\nVPO KHARKHODA\nDISTT SONIPAT\nPIN 131402\nStatement of Account", ["KHARKHODA", "131402"])
    }

    func testStateOnItsOwnLineAfterThePIN() {
        assertAddressHidden("ROHAN TESTKUMAR\nB 504 LODHA PALAVA\nDOMBIVLI EAST THANE 421204\nMAHARASHTRA INDIA\nStatement of Account",
                            ["LODHA PALAVA", "DOMBIVLI", "421204"])
    }

    /// Whole-rupee amounts on label lines (policy schedules, loan statements, FD advices) are not PIN codes: the amount
    /// and the lines above it stay readable.
    func testWholeRupeeAmountsAreNotTakenForPINs() {
        let samples = [
            ("LIFE INSURANCE POLICY SCHEDULE\nPlan Term Assurance\nPolicy Term 20 Years\nSum Assured 500000\nPremium Paying Term 10 Years",
             ["Sum Assured 500000", "Policy Term 20 Years", "Plan Term Assurance"]),
            ("Home Loan Statement\nLoan Type Home Loan\nSanctioned 2500000\nOutstanding Principal 450000\nRate of Interest 8.50",
             ["Outstanding Principal 450000", "Sanctioned 2500000", "Loan Type Home Loan"]),
            ("Fixed Deposit Advice\nDeposit Type Cumulative\nPrincipal 200000\nTenure 12 Months", ["Principal 200000", "Deposit Type Cumulative"]),
        ]
        for (text, kept) in samples {
            let out = Redactor(family: [.init(personId: 1, name: "Rohan Testkumar")]).redact(text).text
            for k in kept { XCTAssertTrue(out.contains(k), "\"\(k)\" was hidden from the reader:\n\(out)") }
        }
    }
}
