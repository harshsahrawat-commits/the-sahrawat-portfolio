import XCTest
@testable import TSPCore

/// Issue #110: a restore's last step swaps the backup in by renaming two databases, today's data to its
/// before-restore name and the backup's copy to the live name. Either both renames happen or neither does, so a restore
/// that fails or is stopped at that step never leaves the app empty, and the next restore never deletes the data from
/// before it. Made-up data only.
final class RestoreSwapTests: XCTestCase {
    /// The second rename is made to fail: PostgreSQL won't rename a database someone is still using, so a connection is
    /// held to the backup's copy. Today's data stays in place with nothing left under the before-restore name, memory
    /// comes back, and a restore tried again afterwards goes through.
    func testARestoreWhoseLastStepFailsLeavesTodaysDataInPlace() async throws {
        let (engine, paths) = try await freshEngine()
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        let backup = paths.root.appendingPathComponent("made-up.dump")
        try engine.server.dump(to: backup)
        // Since the backup: a record only today's data has.
        _ = try await engine.store!.add("people", ["name": "Lata Testname", "label": "Sister"], label: "made up")

        struct LastStepFailed: Error {}
        do {
            try await engine.restoring {
                try engine.server.stage(from: backup)
                let staged = DB(socketPath: engine.server.socketPath, user: engine.server.user, database: engine.server.stagedName)
                var failed = false
                do {
                    try await staged.transaction { _ in try engine.server.swapInStaged() }
                } catch { failed = true }
                await staged.close()
                if failed { throw LastStepFailed() }
            }
            XCTFail("the swap went through while the backup's copy was in use")
        } catch { XCTAssertTrue(error is LastStepFailed, "\(error)") }

        let admin = DB(socketPath: engine.server.socketPath, user: engine.server.user, database: "postgres")
        let live = try await admin.scalarInt("select count(*)::int from pg_database where datname = $1", [.text(engine.server.databaseName)])
        let before = try await admin.scalarInt("select count(*)::int from pg_database where datname = $1",
                                               [.text(engine.server.databaseName + "_before_restore")])
        await admin.close()
        XCTAssertEqual(live, 1, "the app still has its database")
        XCTAssertEqual(before, 0, "nothing is left under the before-restore name")
        let sister = try await engine.db.scalarInt("select count(*)::int from people where label = 'Sister'")
        XCTAssertEqual(sister, 1, "today's data is in place")
        XCTAssertFalse(engine.server.stagedLeftOver, "the backup's copy is gone")
        XCTAssertTrue(engine.memoryAvailable)

        // Tried again with nothing in the way, the restore goes through.
        try await engine.restoring { try await engine.restoreDatabase(from: backup) }
        let mother = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        let sisterAfter = try await engine.db.scalarInt("select count(*)::int from people where label = 'Sister'")
        XCTAssertEqual(mother, 1, "the backup's records came back")
        XCTAssertEqual(sisterAfter, 0, "and replaced today's")
        XCTAssertTrue(engine.memoryAvailable)
    }

    /// An older version of the app ran the two renames separately, so it could stop between them (the app quit, the Mac
    /// shut down, or the second rename failed), leaving today's data under its before-restore name and nothing under the
    /// live one. The next start puts it back instead of opening on an empty database, so nothing is left under that
    /// name for the next restore to delete. Both ways a start can find it: the database server stopped with the Mac, or
    /// still running because the app quit without stopping it.
    func testStartingAfterARestoreStoppedHalfWayBringsTodaysDataBack() async throws {
        for way in ["the Mac shut down", "the app quit and left the database server running"] {
            let (engine, paths) = try await halfWaySwap()
            if way == "the Mac shut down" { await engine.stop() } else { await engine.db.close() }

            let again = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
            try await again.start()
            addTeardownBlock { await again.stop() }
            let sister = try await again.db.scalarInt("select count(*)::int from people where label = 'Sister'")
            let mother = try await again.db.scalarInt("select count(*)::int from people where label = 'Mother'")
            XCTAssertEqual(sister, 1, "\(way): today's data came back, not an empty database and not the backup")
            XCTAssertEqual(mother, 1, way)
            let before = try await again.db.scalarInt("select count(*)::int from pg_database where datname = $1",
                                                      [.text(engine.server.databaseName + "_before_restore")])
            XCTAssertEqual(before, 0, "\(way): nothing is left under the before-restore name for the next restore to delete")
            XCTAssertTrue(again.memoryAvailable, way)
            await again.stop()
        }
    }

    /// When the server can't say whether today's data is waiting under its before-restore name (here the database it is
    /// asked through is missing), the start stops instead of opening on a new, empty database that the next restore would
    /// then swap over the real one. Once the server can answer again, the next start puts today's data back.
    func testAStartThatCantTellWhereTodaysDataIsStopsInsteadOfStartingEmpty() async throws {
        let (engine, paths) = try await halfWaySwap()
        let name = engine.server.databaseName
        let template = DB(socketPath: engine.server.socketPath, user: engine.server.user, database: "template1")
        try await template.execute("drop database postgres with (force)")
        await template.close()
        await engine.stop()

        let again = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        addTeardownBlock { await again.stop() }
        do {
            try await again.start()
            XCTFail("the app started without knowing where today's data was")
        } catch {}
        let check = DB(socketPath: engine.server.socketPath, user: engine.server.user, database: "template1")
        let live = try await check.scalarInt("select count(*)::int from pg_database where datname = $1", [.text(name)])
        let before = try await check.scalarInt("select count(*)::int from pg_database where datname = $1", [.text(name + "_before_restore")])
        XCTAssertEqual(live, 0, "no empty database was made")
        XCTAssertEqual(before, 1, "today's data is still waiting")
        try await check.execute("create database postgres template template0")
        await check.close()
        await again.stop()

        let third = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await third.start()
        addTeardownBlock { await third.stop() }
        let sister = try await third.db.scalarInt("select count(*)::int from people where label = 'Sister'")
        XCTAssertEqual(sister, 1, "today's data came back")
    }

    /// The state an older version of the app left when it stopped between the two renames: the backup staged, today's
    /// data (Mother from before the backup, Sister since) renamed to its before-restore name, and nothing live.
    private func halfWaySwap() async throws -> (Engine, AppPaths) {
        let (engine, paths) = try await freshEngine()
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        let backup = paths.root.appendingPathComponent("made-up.dump")
        try engine.server.dump(to: backup)
        _ = try await engine.store!.add("people", ["name": "Lata Testname", "label": "Sister"], label: "made up")
        try engine.server.stage(from: backup)
        let name = engine.server.databaseName
        let admin = DB(socketPath: engine.server.socketPath, user: engine.server.user, database: "postgres")
        try await admin.execute("select pg_terminate_backend(pid) from pg_stat_activity where datname = '\(name)' and pid <> pg_backend_pid()")
        try await admin.execute("alter database \(name) rename to \(name)_before_restore")
        await admin.close()
        return (engine, paths)
    }

    /// An engine on a throwaway folder.
    private func freshEngine() async throws -> (Engine, AppPaths) {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true))
        addTeardownBlock { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        return (engine, paths)
    }
}
