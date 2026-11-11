import XCTest
@testable import TSPCore

/// Harsh, 2026-11-11: "I don't see any issue sharing UPI IDs with Claude."
/// UPI ids go to Claude as they are, even ones built on a phone number. Plain phone numbers, emails and the rest stay hidden.
/// All values are made up.
final class UPIDecisionTests: XCTestCase {
    func testUPIIdsGoAsTheyAreButPlainPhonesStayHidden() {
        let text = """
        05/10/2026 UPI/DR/412345678901/RAVI/YESB/9876543210@ybl/Milk 120.00 24,880.00
        06/10/2026 UPI/CR/412345678902/MEENA/HDFC/meena.k@oksbi/Return 500.00 25,380.00
        07/10/2026 UPI-SHOP-paytm-9988776655@ptys-Groceries 340.00 25,040.00
        Mobile: 9876543210  Alt: +91 98765 43210
        Email: someone.madeup@example.com
        """
        let r = Redactor().redact(text)
        for kept in ["9876543210@ybl", "meena.k@oksbi", "paytm-9988776655@ptys", "RAVI", "MEENA", "120.00", "24,880.00"] {
            XCTAssertTrue(r.text.contains(kept), "lost \(kept)\n\(r.text)")
        }
        // The phone number on its own line, the email and the long reference numbers are still hidden.
        let lines = r.text.components(separatedBy: "\n")
        XCTAssertFalse(lines[3].contains("9876543210"), "plain phone number would be sent\n\(r.text)")
        XCTAssertFalse(lines[3].contains("98765 43210"), "plain phone number would be sent\n\(r.text)")
        XCTAssertFalse(r.text.contains("someone.madeup@example.com"), r.text)
        XCTAssertFalse(r.text.contains("412345678901"), r.text)
        XCTAssertFalse(r.text.contains("[KEEPUPI_"), "a stand-in leaked into the text sent to Claude\n\(r.text)")
        XCTAssertFalse(r.map.values.contains { $0.contains("@ybl") || $0.contains("@oksbi") || $0.contains("@ptys") },
                       "UPI ids should not be swapped for placeholders")
        XCTAssertEqual(r.restore(r.text), text, "restores exactly as written")
    }

    func testSameRedactorKeepsEachUPIIdRightAcrossParts() {
        // Long statements are cleaned in parts with one Redactor, so set-aside UPI ids must not mix up between parts.
        let redactor = Redactor()
        let first = redactor.redact("01/10/2026 UPI/DR/412345678901/A/x1.madeup@okaxis/Tea 20.00")
        let second = redactor.redact("02/10/2026 UPI/DR/412345678902/B/y2.madeup@okicici/Tea 30.00\n03/10/2026 UPI/x1.madeup@okaxis 40.00")
        XCTAssertTrue(first.text.contains("x1.madeup@okaxis"), first.text)
        XCTAssertTrue(second.text.contains("y2.madeup@okicici"), second.text)
        XCTAssertTrue(second.text.contains("UPI/x1.madeup@okaxis 40.00"), second.text)
        XCTAssertFalse(second.text.contains("[KEEPUPI_"), second.text)
    }

    func testUPIIdInsideAHiddenAddressComesBackExactly() {
        let text = """
        Address: Flat 9, Made Up Residency, rent to owner.madeup@okaxis
        Sample Road, Kochi 682001
        05/10/2026 RENT 12,000.00
        """
        let r = Redactor().redact(text)
        XCTAssertFalse(r.text.contains("Made Up Residency"), r.text)
        XCTAssertFalse(r.text.contains("682001"), r.text)
        XCTAssertFalse(r.text.contains("[KEEPUPI_"), r.text)
        XCTAssertFalse(r.map.values.contains { $0.contains("[KEEPUPI_") }, "a stand-in was stored instead of the real text")
        XCTAssertEqual(r.restore(r.text), text, "restores exactly as written")
    }

    func testUPIIdsAreSharedByDefault() {
        XCTAssertFalse(Redactor.hideUPIIds)
    }
}
