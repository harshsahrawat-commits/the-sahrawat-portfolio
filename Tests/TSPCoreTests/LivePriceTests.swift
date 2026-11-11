import XCTest
@testable import TSPCore

/// Hits the real public price sources. Runs only with TSP_LIVE=1. Only public security codes are sent.
final class LivePriceTests: XCTestCase {
    func testLivePrices() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TSP_LIVE"] == "1", "set TSP_LIVE=1 to run")
        let t = try TestDatabase()
        defer { t.close() }
        try await Schema.migrate(t.db)
        // Public securities only: a listed fund (by ISIN), an Indian share and a US share.
        try await t.db.insert("holdings", ["kind": "mutual_fund", "name": "Public test fund", "isin": "INF846K01WO1", "units": 1, "currency": "INR"])
        try await t.db.insert("holdings", ["kind": "stock_in", "name": "Public test share", "symbol": "RELIANCE", "units": 1, "currency": "INR"])
        try await t.db.insert("holdings", ["kind": "stock_us", "name": "Public US share", "symbol": "AAPL", "units": 1, "currency": "USD"])
        let r = await PriceUpdater(db: t.db).updateAll()
        print("funds", r.funds, "stocks", r.stocks, "fx", r.fx ?? -1, r.problems)
        XCTAssertEqual(r.funds, 1)
        XCTAssertEqual(r.stocks, 2)
        XCTAssertNotNil(r.fx)
        let rows = try await t.db.rows(Holding.self, "select h.*, null as institution, null as account_number from holdings h")
        XCTAssertTrue(rows.allSatisfy { ($0.lastPrice ?? 0) > 0 })
    }
}
