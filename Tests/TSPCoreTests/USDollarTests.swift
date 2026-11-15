import XCTest
@testable import TSPCore

/// US holdings in dollars by default, or in rupees at the latest rate (Harsh, 2026-11-14). Made-up values only.
final class USDollarTests: XCTestCase {
    func us(_ id: Int, units: Double, price: Double?, invested: Double?) -> Holding {
        Holding(id: id, accountId: nil, personId: nil, kind: "stock_us", name: "Example US \(id)", isin: nil, symbol: "EX\(id)", plan: nil,
                metal: nil, units: units, avgCost: nil, invested: invested, currency: "USD", lastPrice: price, lastPriceDate: nil,
                priceSource: nil, statementValue: nil, statementDate: nil, asOf: nil, notSure: false, note: nil, institution: nil, accountNumber: nil)
    }

    /// In dollars, a US holding is as it is; in rupees, buying price and value both use the latest rate, so the gain
    /// percentage is the same and currency movement is left out (Harsh's answer 3).
    func testDollarsAndRupeesGiveTheSameGainPercentage() {
        let list = [us(1, units: 10, price: 120, invested: 1_000), us(2, units: 2, price: 50, invested: nil)]
        let d = Portfolio.sums(list, fx: 90, dollars: true)
        XCTAssertEqual(d.worth, 1_300)
        XCTAssertEqual(d.paid, 1_000)
        XCTAssertEqual(d.gain, 200)
        let r = Portfolio.sums(list, fx: 90)
        XCTAssertEqual(r.worth, 117_000)
        XCTAssertEqual(r.paid, 90_000)
        XCTAssertEqual(r.gain, 18_000)
        XCTAssertEqual(d.gainPercent!, r.gainPercent!, accuracy: 0.0001)
        XCTAssertEqual(d.gainPercent!, 20, accuracy: 0.0001)
    }

    /// Dollars need no rate for a US holding; rupees do.
    func testDollarsWithoutTheRate() {
        let list = [us(1, units: 10, price: 120, invested: 1_000)]
        XCTAssertEqual(Portfolio.sums(list, fx: nil, dollars: true).gain, 200)
        XCTAssertNil(Portfolio.sums(list, fx: nil).gain)
    }

    func testARupeeHoldingInDollarsUsesTheLatestRate() {
        var h = us(1, units: 1, price: 9_000, invested: nil)
        h.currency = "INR"
        XCTAssertEqual(Portfolio.inDollars(h.value, h, fx: 90), 100)
        XCTAssertNil(Portfolio.inDollars(h.value, h, fx: nil))
        XCTAssertEqual(Portfolio.inDollars(50, us(2, units: 1, price: 50, invested: nil), fx: nil), 50)
    }

    /// One rule for rows, totals and bars: rupees, dollars, or each holding in its own currency.
    func testShownCurrency() {
        let usd = us(1, units: 1, price: 50, invested: nil)
        var inr = us(2, units: 1, price: 9_000, invested: nil)
        inr.currency = "INR"
        XCTAssertEqual(Portfolio.shown(50, usd, fx: 90, as: .rupees)?.amount, 4_500)
        XCTAssertEqual(Portfolio.shown(50, usd, fx: 90, as: .rupees)?.dollars, false)
        XCTAssertNil(Portfolio.shown(50, usd, fx: nil, as: .rupees), "no rate, no rupee figure (never ₹0)")
        XCTAssertEqual(Portfolio.shown(9_000, inr, fx: nil, as: .rupees)?.amount, 9_000)
        XCTAssertEqual(Portfolio.shown(9_000, inr, fx: 90, as: .dollars)?.amount, 100)
        XCTAssertEqual(Portfolio.shown(9_000, inr, fx: 90, as: .dollars)?.dollars, true)
        XCTAssertEqual(Portfolio.shown(50, usd, fx: nil, as: .dollars)?.amount, 50)
        XCTAssertEqual(Portfolio.shown(50, usd, fx: nil, as: .own)?.dollars, true)
        XCTAssertEqual(Portfolio.shown(9_000, inr, fx: nil, as: .own)?.dollars, false)
        XCTAssertNil(Portfolio.shown(nil, usd, fx: 90, as: .own))
    }

    /// Gold and silver's "Through funds": a US gold fund counts in rupees at the latest rate. The old sum of raw values
    /// gave 200 + 45,000 = 45,200 here.
    func testAUSGoldFundCountsInRupees() {
        var indian = us(1, units: 100, price: 450, invested: nil)
        indian.currency = "INR"; indian.kind = "etf"; indian.metal = "gold"
        var american = us(2, units: 10, price: 20, invested: 150)
        american.kind = "etf"; american.metal = "gold"
        XCTAssertEqual(Portfolio.rupeeWorth([indian, american], fx: 90), 45_000 + 18_000)
        XCTAssertEqual(Portfolio.rupeeWorth([indian, american], fx: nil), 45_000, "without the rate the US fund is left out, never counted as rupees")
    }

    /// A row elsewhere that opens Stocks picks the tab its holding is on.
    func testStocksTabForEachKind() {
        XCTAssertEqual(Portfolio.stocksTab(for: "stock_us"), "us")
        XCTAssertEqual(Portfolio.stocksTab(for: "stock_in"), "in")
        XCTAssertEqual(Portfolio.stocksTab(for: "gold_bond"), "in")
        XCTAssertEqual(Portfolio.stocksTab(for: "bond"), "in")
        XCTAssertNil(Portfolio.stocksTab(for: "mutual_fund"))
        XCTAssertNil(Portfolio.stocksTab(for: "etf"))
    }

    /// A gold fund filed as "other" is listed on Mutual funds, so its row on Gold and silver opens Mutual funds, not
    /// Stocks (#35). The rule and the pages' own lists agree for every kind.
    func testEachKindOpensThePageThatListsIt() {
        XCTAssertEqual(Portfolio.page(forHolding: "other"), .funds)
        XCTAssertEqual(Portfolio.page(forHolding: "etf"), .funds)
        XCTAssertEqual(Portfolio.page(forHolding: "mutual_fund"), .funds)
        XCTAssertEqual(Portfolio.page(forHolding: "gold_bond"), .stocks(tab: "in"))
        XCTAssertEqual(Portfolio.page(forHolding: "stock_us"), .stocks(tab: "us"))
        for kind in Portfolio.stockKinds {
            if case .stocks = Portfolio.page(forHolding: kind) {} else { XCTFail("\(kind) is listed on Stocks") }
        }
        for kind in Portfolio.fundKinds { XCTAssertEqual(Portfolio.page(forHolding: kind), .funds, kind) }
        XCTAssertTrue(Set(Portfolio.stockKinds).isDisjoint(with: Portfolio.fundKinds))
        XCTAssertNil(Portfolio.page(forHolding: "something new"), "a kind no page lists opens nothing")
    }

    func testDollarsWithoutCents() {
        XCTAssertEqual(Money.dollars(1_234.5), "$1,234.50")
        XCTAssertEqual(Money.dollars(1_234.5, cents: false), "$1,235")
        XCTAssertEqual(Money.dollars(-20, cents: false), "-$20")
    }

    /// The Holdings overview keeps its rupee figures for the totals and carries the dollar ones for the US row.
    func testOverviewLineCarriesDollars() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("holdings", ["kind": "stock_us", "name": "Example US", "units": 10, "last_price": 120,
                                                    "invested": 1_000, "currency": "USD"], label: "made up")
        try await engine.db.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', current_date, 90, 'test')")
        let line = try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: nil).lines.first { $0.kind == "stock_us" }
        XCTAssertEqual(line?.usdValue, 1_200)
        XCTAssertEqual(line?.usdCost, 1_000)
        XCTAssertEqual(line?.usdGain, 200)
        XCTAssertEqual(line?.value, 108_000)
        XCTAssertEqual(line?.cost, 90_000)
        await engine.stop()
    }
}
