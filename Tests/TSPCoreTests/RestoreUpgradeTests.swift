import XCTest
@testable import TSPCore

/// Issue #56: restoring a backup made before a database upgrade brings it up to date at once, not at the next start. It
/// is upgraded in a separate copy before it replaces anything, so a backup that can't be brought up to date changes
/// nothing. Made-up data only.
final class RestoreUpgradeTests: XCTestCase {
    func testARestoredOlderBackupIsUpgradedAtOnce() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")

        // A backup from before the newest upgrade (version 6 adds the table for changes held for Harsh's Yes).
        try await engine.db.execute("drop table held_changes")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        let backup = paths.root.appendingPathComponent("older.dump")
        try engine.server.dump(to: backup)
        // The running app is up to date.
        try await Schema.migrate(engine.db)

        try await engine.restoring { try await engine.restoreDatabase(from: backup) }
        let version = try await engine.db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count), "upgraded at once")
        let held = try await engine.db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(held, 0, "the newer table is there")
        let people = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(people, 1, "the backup's records came back")
        XCTAssertTrue(engine.memoryAvailable)
        await engine.stop()
    }

    /// From review round 1 of #86: a backup that can't be brought up to date (here a made-up view is in the way of the
    /// newer table) changes nothing. The live database is as it was, the separate copy is gone, the app keeps working,
    /// and Harsh is told to try a newer backup. He is never left with a database the app can't start on.
    func testABackupThatCantBeBroughtUpToDateChangesNothing() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        // An older backup whose newer table can't be made: a view already holds the name.
        try await engine.db.execute("drop table held_changes")
        try await engine.db.execute("create view held_changes as select 1 as id")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        let backup = paths.root.appendingPathComponent("older.dump")
        try engine.server.dump(to: backup)
        // The running app is up to date again, and has a record the backup doesn't.
        try await engine.db.execute("drop view held_changes")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        try await Schema.migrate(engine.db)
        _ = try await engine.store!.add("people", ["name": "Lata Testname", "label": "Sister"], label: "made up")

        do {
            try await engine.restoring { try await engine.restoreDatabase(from: backup) }
            XCTFail("a backup that can't be brought up to date was restored")
        } catch {
            XCTAssertEqual(error as? Engine.RestoreError, .couldNotUpgrade)
            XCTAssertEqual(error.localizedDescription,
                           "That backup couldn't be brought up to date, so nothing was restored and everything is as it was. Try a newer backup.")
        }
        let sister = try await engine.db.scalarInt("select count(*)::int from people where label = 'Sister'")
        XCTAssertEqual(sister, 1, "the live database is as it was")
        let version = try await engine.db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count))
        let held = try await engine.db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(held, 0, "the live database still has its newer table")
        let staged = try await engine.db.scalarInt("select count(*)::int from pg_database where datname = $1", [.text(engine.server.stagedName)])
        XCTAssertEqual(staged, 0, "the separate copy is gone")
        XCTAssertTrue(engine.memoryAvailable)
        // The app keeps working: a fresh start on the same data is fine.
        await engine.stop()
        let again = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await again.start()
        addTeardownBlock { await again.stop() }
        let people = try await again.db.scalarInt("select count(*)::int from people")
        XCTAssertEqual(people, 2)
    }
}
