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

    /// A matured deposit asks in "Needs you" until it is marked closed (Harsh, 2026-11-13: "yes i also like option 1").
    func testAMaturedDepositAsksUntilClosed() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let id = try await engine.store.add("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2026-01-01"], label: "made up")
        _ = try await engine.store.add("fixed_deposits", ["bank": "Other Bank", "principal": 2000, "maturity_date": "2099-01-01"], label: "made up")
        var needs = await engine.needsYou()
        XCTAssertEqual(needs.filter { $0.kind == .matured }.map(\.refId), [id])
        try await engine.store.edit("fixed_deposits", id: id, ["closed": true], label: "made up")
        needs = await engine.needsYou()
        XCTAssertTrue(needs.filter { $0.kind == .matured }.isEmpty)
        await engine.stop()
    }
}
