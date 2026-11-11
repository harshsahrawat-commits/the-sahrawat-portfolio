import XCTest
@testable import TSPCore

/// Harsh, 2026-11-12: "lets go with option A". Statements and emails go to Claude as they are; passwords never do.
/// All values are made up.
final class SendAsIsTests: XCTestCase {
    func testTextGoesAsItIsAndThePromptSaysSo() {
        XCTAssertFalse(Redactor.hideBeforeReading)
        let text = "Account No: 001234567890  PAN: ABCDE1234F  Mobile: 9876543210\nAddress: Flat 12, Made Up Apartments, Kochi 682001"
        let r = Redactor.prepare(text, family: [])
        XCTAssertEqual(r.text, text)
        XCTAssertTrue(r.map.isEmpty)
        XCTAssertEqual(r.restore("[ACCT_1] stays as written"), "[ACCT_1] stays as written")
        XCTAssertTrue(ReadingSchema.system.contains("exactly as printed"))
        XCTAssertFalse(ReadingSchema.system.contains("[PAN_1]"), "no talk of placeholders while nothing is hidden")
    }

    /// The cleaning code is kept and still works, so it can be switched back on.
    func testTheCleaningStillWorksIfSwitchedBackOn() {
        let r = Redactor(family: []).redact("PAN: ABCDE1234F")
        XCTAssertFalse(r.text.contains("ABCDE1234F"))
        XCTAssertEqual(r.restore(r.text), "PAN: ABCDE1234F")
    }
}
