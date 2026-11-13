import XCTest
@testable import TSPCore

/// The note under each file on Upload ("1 transaction", never "1 transactions").
final class SummaryWordingTests: XCTestCase {
    func testOneOfEachIsSingular() {
        var s = ImportSummary()
        s.transactions = 1; s.holdings = 1; s.investmentTransactions = 1; s.others = 1
        XCTAssertEqual(DocumentReader.summaryLine(s), "1 transaction · 1 holding · 1 purchase or sale · 1 other item")
    }

    func testMoreThanOneIsPlural() {
        var s = ImportSummary()
        s.transactions = 12; s.holdings = 3; s.investmentTransactions = 2; s.others = 4; s.notSure = 1
        XCTAssertEqual(DocumentReader.summaryLine(s), "12 transactions · 3 holdings · 2 purchases or sales · 4 other items · 1 to check")
    }

    func testNothingNew() {
        XCTAssertEqual(DocumentReader.summaryLine(ImportSummary()), "Nothing new")
    }
}
