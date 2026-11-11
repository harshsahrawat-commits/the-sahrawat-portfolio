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
        // One Redactor can clean more than one text, so set-aside UPI ids must not mix up between texts.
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

    /// Emails broken by line-wrapping or a scan look like UPI ids; they must still be hidden (review of PR #3).
    func testBrokenEmailsAreStillHidden() {
        let text = """
        Email: rohan.t@gmail com
        Email : ROHAN.T@GMAILCOM
        E-mail: rohan.t@gmail.
        com
        Registered email rohan.t@yahoo,co.in
        Contact meera.x@outlook for help
        rohan.t@madeupcompany.
        in
        Contact rohan.t@madeupcompany io
        rohan.t@madeupcompany.
        co.uk
        rohan.testkumar@madeup
        corp.com
        Write to rohan.t@gm
        ail.com
        Write to rohan.t@madeupcorp
        .com
        Contact rohan.t@my-company com
        Reach rohan.t@madeupcorpcom any time
        Pay shop.owner@newbankhandle for the order
        05/10/2026 UPI/DR/412345678901/RAVI/YESB/9876543210@ybl/Milk 120.00
        06/10/2026 UPI/CR/412345678902/MEENA/HDFC/meena.k@oksbi/Return 500.00
        07/10/2026 UPI-ANAND KRISHNAN-ANANDK@OKAXIS-UTIB0001234-RENT 12,000.00
        08/10/2026 UPI-SHOP-paytm-9988776655@ptys-Groceries 340.00
        """
        let r = Redactor().redact(text)
        for gone in ["rohan.t@gmail", "ROHAN.T@GMAILCOM", "rohan.t@yahoo", "meera.x@outlook", "rohan.t@madeupcompany",
                     "rohan.testkumar@madeup", "rohan.t@gm", "rohan.t@madeupcorp", "rohan.t@my", "rohan.t@madeupcorpcom", "shop.owner@newbankhandle"] {
            XCTAssertFalse(r.text.contains(gone), "\(gone) would be sent to Claude\n\(r.text)")
        }
        for kept in ["9876543210@ybl", "meena.k@oksbi", "ANANDK@OKAXIS", "paytm-9988776655@ptys"] {
            XCTAssertTrue(r.text.contains(kept), "lost \(kept)\n\(r.text)")
        }
        XCTAssertEqual(r.text.components(separatedBy: "\n").count, text.components(separatedBy: "\n").count, "no line removed")
        XCTAssertEqual(r.restore(r.text), text, "restores exactly as written")
    }

    /// Real UPI ids go as they are: a known handle anywhere, or any handle on a UPI payment line.
    func testClearUPIIdsStillGoAsTheyAre() {
        let text = """
        Paid to swiggy@ybl and blinkit@yesbank, fuel at iocl@icici, dinner at zomato@hdfcbank
        05/10/2026 UPI/DR/412345678901/SHOP/abc.store@newbankhandle/Paid 300.00
        VPA: rent.collect@someupi
        """
        let r = Redactor().redact(text)
        for kept in ["swiggy@ybl", "blinkit@yesbank", "iocl@icici", "zomato@hdfcbank", "abc.store@newbankhandle", "rent.collect@someupi"] {
            XCTAssertTrue(r.text.contains(kept), "lost \(kept)\n\(r.text)")
        }
    }

    func testUPIIdsAreSharedByDefault() {
        XCTAssertFalse(Redactor.hideUPIIds)
    }
}
