import XCTest
@testable import TSPCore

final class DatabaseTests: XCTestCase {
    func testMigrateInsertAndUndo() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        try await Schema.migrate(t.db)
        try await Schema.migrate(t.db) // runs once only

        let store = Store(db: t.db)
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 0], label: "Add person")
        let (_, batch) = try await t.db.batch("Made-up statement", source: "upload") { tx in
            let acct = try await tx.insert("accounts", ["person_id": .from(me), "kind": "bank", "institution": "Test Bank", "number": "000011112222"])
            try await tx.insert("balances", ["account_id": .from(acct), "as_of": "2026-10-31", "amount": 1234.5])
            try await tx.update("accounts", id: acct, ["name": "Savings"])
        }
        var accounts = try await store.accounts()
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.name, "Savings")
        XCTAssertEqual(accounts.first?.masked, "••2222")

        let history = try await store.batches()
        XCTAssertEqual(history.first?.changes, 3)

        let undone = try await store.undo(batch: batch)
        XCTAssertEqual(undone, 3)
        accounts = try await store.accounts()
        XCTAssertEqual(accounts.count, 0)
        let balances = try await t.db.scalarInt("select count(*) from balances")
        XCTAssertEqual(balances, 0)

        // Undo the undo brings it back.
        let undoBatch = try await store.batches().first!.id
        _ = try await store.undo(batch: undoBatch)
        accounts = try await store.accounts()
        XCTAssertEqual(accounts.first?.name, "Savings")
    }
}

final class PoolTests: XCTestCase {
    /// Many reads in a row must not use up the connection pool.
    func testManyQueriesDoNotExhaustPool() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        try await Schema.migrate(t.db)
        for i in 0..<60 {
            _ = try await t.db.scalarInt("select \(i)")
            _ = try await t.db.rows(Person.self, "select * from people")
            try await t.db.execute("select generate_series(1, 5)")
        }
        let n = try await t.db.scalarInt("select 42")
        XCTAssertEqual(n, 42)
    }
}
