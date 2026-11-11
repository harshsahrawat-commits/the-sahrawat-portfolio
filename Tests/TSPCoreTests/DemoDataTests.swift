import XCTest
@testable import TSPCore

/// The made-up demo data loads and every screen's query works on it.
final class DemoDataTests: XCTestCase {
    func testDemoDataAndScreenQueries() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspd-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        try await DemoData.seed(engine)
        let s = engine.store!
        let props = try await s.properties()
        XCTAssertEqual(props.count, 2)
        let months = try await s.monthlyTotals(direction: "in", months: 12, person: nil)
        XCTAssertEqual(months.count, 12)
        XCTAssertGreaterThan(months.last?.total ?? 0, 0)
        let cats = try await s.categoryTotals(direction: "out", month: Dates.monthKey(Date()), person: nil)
        XCTAssertFalse(cats.isEmpty)
        let tx = try await s.transactions(direction: "in", month: Dates.monthKey(Date()), person: nil)
        XCTAssertFalse(tx.isEmpty)
        _ = try await s.fixedDeposits(person: nil)
        _ = try await s.ppfAccounts(person: nil)
        _ = try await s.metals(person: nil)
        _ = try await s.metalFunds(person: nil)
        _ = try await s.insurance(person: nil)
        _ = try await s.loans(person: nil)
        _ = try await s.papers(property: props[0].id)
        _ = try await s.netWorthHistory(person: nil)
        _ = try await s.batches()
        let snap = try await Portfolio.snapshot(store: s, prices: engine.prices, person: nil)
        XCTAssertGreaterThan(snap.net, 0)
        await engine.stop()
    }
}
