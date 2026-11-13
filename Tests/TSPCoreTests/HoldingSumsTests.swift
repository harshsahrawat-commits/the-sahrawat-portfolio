import XCTest
@testable import TSPCore

/// The Stocks and Mutual funds totals. Made-up holdings only.
final class HoldingSumsTests: XCTestCase {
    func holding(_ id: Int, units: Double, price: Double?, invested: Double?, currency: String = "INR", statementValue: Double? = nil) -> Holding {
        Holding(id: id, accountId: nil, personId: nil, kind: currency == "USD" ? "stock_us" : "stock_in", name: "Example \(id)", isin: nil,
                symbol: nil, plan: nil, metal: nil, units: units, avgCost: nil, invested: invested, currency: currency, lastPrice: price,
                lastPriceDate: nil, priceSource: nil, statementValue: statementValue, statementDate: nil, asOf: nil, notSure: false,
                note: nil, institution: nil, accountNumber: nil)
    }

    /// The bug: only one of four holdings had a buying price, and the page showed the other three's whole worth as gain.
    func testAHoldingWithNoBuyingPriceIsNotCountedAsGain() {
        let sums = Portfolio.sums([
            holding(1, units: 10, price: 100, invested: nil),   // worth 1,000, no buying price
            holding(2, units: 10, price: 50, invested: 400),     // worth 500, paid 400
            holding(3, units: 5, price: 200, invested: nil),     // worth 1,000, no buying price
            holding(4, units: 1, price: nil, invested: 300, statementValue: 250), // worth 250 from the statement, paid 300
        ], fx: nil)
        XCTAssertEqual(sums.worth, 2_750)
        XCTAssertEqual(sums.paid, 700)
        XCTAssertEqual(sums.gain, 50)           // (500 + 250) - (400 + 300), not 2,750 - 700
        XCTAssertEqual(sums.gainPercent!, 50.0 / 700 * 100, accuracy: 0.0001)
        XCTAssertEqual(sums.counted, 2)
        XCTAssertEqual(sums.total, 4)
    }

    func testNoBuyingPriceAtAllMeansGainNotKnown() {
        let sums = Portfolio.sums([holding(1, units: 10, price: 100, invested: nil)], fx: nil)
        XCTAssertEqual(sums.worth, 1_000)
        XCTAssertNil(sums.gain)
        XCTAssertNil(sums.gainPercent)
        XCTAssertEqual(sums.paid, 0)
        XCTAssertEqual(sums.counted, 0)
        XCTAssertEqual(sums.total, 1)
    }

    /// A US holding counts only once the day's dollar rate is known; without it, it is in neither the worth nor the gain.
    func testUSHoldingNeedsTheDollarRate() {
        let us = holding(1, units: 2, price: 150, invested: 200, currency: "USD")
        let without = Portfolio.sums([us], fx: nil)
        XCTAssertEqual(without.worth, 0)
        XCTAssertEqual(without.paid, 0)
        XCTAssertNil(without.gain)
        XCTAssertEqual(without.counted, 0)
        let with = Portfolio.sums([us], fx: 90)
        XCTAssertEqual(with.worth, 27_000)
        XCTAssertEqual(with.paid, 18_000)
        XCTAssertEqual(with.gain, 9_000)
        XCTAssertEqual(with.gainPercent!, 50, accuracy: 0.0001)
    }

    /// A holding with a buying price but no value yet (no price fetched) stays out of both "Paid" and the gain, so
    /// Paid and Gain always cover the same holdings.
    func testAHoldingWithNoValueStaysOutOfPaidAndGain() {
        let sums = Portfolio.sums([holding(1, units: 3, price: nil, invested: 600), holding(2, units: 1, price: 120, invested: 100)], fx: nil)
        XCTAssertEqual(sums.paid, 100)
        XCTAssertEqual(sums.gain, 20)
        XCTAssertEqual(sums.counted, 1)
        XCTAssertEqual(sums.total, 2)
    }
}
