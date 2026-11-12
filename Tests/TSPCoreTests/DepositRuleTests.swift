import XCTest
@testable import TSPCore

/// One rule decides whether a deposit counts, so the FD page and net worth always agree. Made-up values only.
final class DepositRuleTests: XCTestCase {
    func fd(maturing: String?, closed: Bool = false) -> FixedDeposit {
        FixedDeposit(id: 1, personId: nil, bank: "Test Bank", number: nil, principal: 1000, rate: 7, startDate: "2026-01-01",
                     maturityDate: maturing, maturityAmount: nil, payout: "cumulative", closed: closed, note: nil)
    }

    func testOneRuleForEveryTotal() {
        let today = "2026-11-13"
        XCTAssertFalse(fd(maturing: "2026-11-13").hasMatured(today), "maturing today hasn't matured yet")
        XCTAssertTrue(fd(maturing: "2026-11-12").hasMatured(today))
        XCTAssertFalse(fd(maturing: nil).hasMatured(today))
        XCTAssertFalse(fd(maturing: "2027-01-01", closed: true).counts(today), "a closed deposit never counts")
        XCTAssertTrue(fd(maturing: "2027-01-01").counts(today))
        XCTAssertEqual(fd(maturing: "2026-11-12").counts(today), FixedDeposit.maturedStillCounts, "a matured one follows Harsh's rule")
    }
}
