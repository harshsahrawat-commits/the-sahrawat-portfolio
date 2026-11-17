import XCTest
@testable import TSPCore

/// Issue #56: restoring a backup made before a database upgrade brings the restored database up to date at once, not at
/// the next start. Made-up data only.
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

        try await engine.restoring { try engine.server.restore(from: backup) }
        let version = try await engine.db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count), "upgraded at once")
        let held = try await engine.db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(held, 0, "the newer table is there")
        let people = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(people, 1, "the backup's records came back")
        XCTAssertTrue(engine.memoryAvailable)
        await engine.stop()
    }

    /// When the upgrade can't finish (here a made-up broken table in the way), the restore still counts as done: the
    /// backup is back, and the plain message says the next start finishes the update.
    func testAnUpgradeThatCantFinishSaysTheBackupIsBack() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        // An older backup whose missing table can't be made: something else already holds the name.
        try await engine.db.execute("drop table held_changes")
        try await engine.db.execute("create view held_changes as select 1 as id")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        let backup = paths.root.appendingPathComponent("older.dump")
        try engine.server.dump(to: backup)
        do {
            try await engine.restoring { try engine.server.restore(from: backup) }
            XCTFail("the upgrade can't have finished")
        } catch {
            XCTAssertEqual(error as? Engine.RestoreError, .restoredButNotUpgraded)
            XCTAssertEqual(error.localizedDescription, "The backup was restored, but bringing it up to date didn't finish. Quit and reopen the app to finish it.")
        }
        let people = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(people, 1, "the backup is back")
        XCTAssertTrue(engine.memoryAvailable)
    }
}
