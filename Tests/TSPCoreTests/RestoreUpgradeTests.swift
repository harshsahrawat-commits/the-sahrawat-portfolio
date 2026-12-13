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

    // MARK: - From review round 2 of #86

    /// A restore that changes nothing still leaves no trace of a note forgotten since the backup. Staging the backup
    /// writes the note's words into PostgreSQL's change journal (WAL), so the clean-up must run even though nothing was
    /// swapped in. The ways a restore can stop before the swap: the backup can't be brought up to date; pg_restore fails
    /// part-way (here: the copy is staged, then dropped, as `stage` does on a failure); a forget finishing its own
    /// clean-up just as the restore starts (it clears the saved mark); and a separate copy that wasn't removed.
    func testARestoreThatChangesNothingLeavesNoForgottenWords() async throws {
        for way in ["can't be brought up to date", "pg_restore fails part-way", "a clean-up finishes as it starts",
                    "the separate copy wasn't removed"] {
            let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
            defer { try? FileManager.default.removeItem(at: paths.root) }
            let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
            try await engine.start()
            addTeardownBlock { await engine.stop() }
            let marker = "WOMBATLANTERN" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
            let memory = try XCTUnwrap(engine.memory)
            let note = try await memory.remember(person: nil, kind: .fact, body: "The made-up spare key is under \(marker)",
                                                 source: "chat", by: .you, on: "2026-01-01")
            guard case .saved(let id) = note else { return XCTFail("the made-up note wasn't saved: \(note)") }
            // An older backup that holds the note and can't be brought up to date (a view is in the way of the newer table).
            try await engine.db.execute("drop table held_changes")
            try await engine.db.execute("create view held_changes as select 1 as id")
            try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
            let backup = paths.root.appendingPathComponent("older.dump")
            try engine.server.dump(to: backup)
            try await engine.db.execute("drop view held_changes")
            try await Schema.migrate(engine.db)
            // Harsh forgets the note: its words leave the database folder.
            try await XCTUnwrap(engine.memory).forget(id)
            XCTAssertEqual(try filesHolding(marker, in: paths.database), [], "\(way): forgetting cleans")

            struct StoppedPartWay: Error {}
            do {
                switch way {
                case "pg_restore fails part-way":
                    try await engine.restoring {
                        try engine.server.stage(from: backup)
                        // The search can see the words while the copy is there, so the checks below aren't passing by not looking.
                        XCTAssertFalse(try self.filesHolding(marker, in: paths.database).isEmpty, "the staged words can be found")
                        engine.server.dropStaged()
                        throw StoppedPartWay()
                    }
                case "a clean-up finishes as it starts":
                    try await engine.restoring {
                        try MemoryStore(db: engine.db, paths: paths).updateForgotten { $0.cleanupPending = false }
                        try await engine.restoreDatabase(from: backup)
                    }
                case "the separate copy wasn't removed":
                    try await engine.restoring { try engine.server.stage(from: backup); throw StoppedPartWay() }
                default:
                    try await engine.restoring { try await engine.restoreDatabase(from: backup) }
                }
                XCTFail("\(way): the restore went through")
            } catch {}
            XCTAssertEqual(try filesHolding(marker, in: paths.database), [], "\(way): the forgotten words stay gone")
            XCTAssertEqual(try filesHolding(marker, in: paths.logs), [], "\(way): and aren't in the logs")
            XCTAssertFalse(engine.server.stagedLeftOver, "\(way): no separate copy is left")
            XCTAssertTrue(engine.memoryAvailable, way)
            await engine.stop()
        }
    }

    /// The Restore button's own path (Engine.restore, through an encrypted backup image) brings an older backup up to
    /// date at once (issue #56).
    func testTheRestoreButtonBringsAnOlderBackupUpToDate() async throws {
        let (engine, paths) = try await backupEngine()
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        try await engine.db.execute("drop table held_changes")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        let image = try engine.backup.backUp(to: drive(paths))
        try await Schema.migrate(engine.db)
        try await engine.db.execute("delete from people where label = 'Mother'")

        try await engine.restore(from: image, passphrase: "made-up-backup-phrase")
        let version = try await engine.db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count), "upgraded at once")
        let held = try await engine.db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(held, 0, "the newer table is there")
        let mother = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(mother, 1, "the backup's records came back")
        XCTAssertTrue(engine.memoryAvailable)
    }

    /// Through the Restore button, a backup that can't be brought up to date changes nothing: no record, and no document
    /// deleted since the backup comes back, while the screen says nothing was restored.
    func testTheRestoreButtonWithABackupThatCantBeBroughtUpToDateChangesNothing() async throws {
        let (engine, paths) = try await backupEngine()
        try FileManager.default.createDirectory(at: paths.documents, withIntermediateDirectories: true)
        let document = paths.documents.appendingPathComponent("made-up-statement.pdf")
        try Data("a made-up statement".utf8).write(to: document)
        try await engine.db.execute("drop table held_changes")
        try await engine.db.execute("create view held_changes as select 1 as id")
        try await engine.db.execute("update meta set value = '5' where key = 'schema_version'")
        let image = try engine.backup.backUp(to: drive(paths))
        try await engine.db.execute("drop view held_changes")
        try await Schema.migrate(engine.db)
        // Since the backup: the document was deleted and a record was added.
        try FileManager.default.removeItem(at: document)
        _ = try await engine.store!.add("people", ["name": "Lata Testname", "label": "Sister"], label: "made up")

        do {
            try await engine.restore(from: image, passphrase: "made-up-backup-phrase")
            XCTFail("a backup that can't be brought up to date was restored")
        } catch {
            XCTAssertEqual(error as? Engine.RestoreError, .couldNotUpgrade)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: document.path), "no document came back")
        let sister = try await engine.db.scalarInt("select count(*)::int from people where label = 'Sister'")
        XCTAssertEqual(sister, 1, "the live records are as they were")
        let version = try await engine.db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count))
        XCTAssertTrue(engine.memoryAvailable)
    }

    // MARK: - From review round 3 of #86

    /// The app quits part-way through a restore, after the backup's notes went into the change journal and before memory
    /// was set up again. The next start finishes the clean-up, so a note forgotten since the backup leaves no trace.
    func testQuittingDuringARestoreLeavesNoForgottenWordsAfterTheNextStart() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
        addTeardownBlock { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        let marker = "WOMBATLANTERN" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
        let note = try await XCTUnwrap(engine.memory).remember(person: nil, kind: .fact, body: "The made-up spare key is under \(marker)",
                                                              source: "chat", by: .you, on: "2026-01-01")
        guard case .saved(let id) = note else { return XCTFail("the made-up note wasn't saved: \(note)") }
        let backup = paths.root.appendingPathComponent("made-up.dump")
        try engine.server.dump(to: backup)
        try await XCTUnwrap(engine.memory).forget(id)
        XCTAssertEqual(try filesHolding(marker, in: paths.database), [], "forgetting cleans")

        struct Quit: Error {}
        do {
            try await engine.restoring {
                try engine.server.stage(from: backup)
                engine.server.dropStaged()
                // The app quits here: its database stops, so nothing after this can clean up.
                engine.server.stop()
                throw Quit()
            }
            XCTFail("the restore went through")
        } catch { XCTAssertTrue(error is Quit, "\(error)") }
        XCTAssertFalse(try filesHolding(marker, in: paths.database).isEmpty, "the words are in the change journal when the app quits")
        await engine.stop()

        let again = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await again.start()
        addTeardownBlock { await again.stop() }
        XCTAssertTrue(again.memoryAvailable)
        XCTAssertEqual(try filesHolding(marker, in: paths.database), [], "the next start finishes the clean-up")
        await again.stop()
    }

    /// Settings can close while a restore runs (the screen locks), and then its Restore button can be pressed again. The
    /// second restore is refused before it touches anything, so the first one's separate copy is still there to swap in.
    func testASecondRestoreIsRefusedWhileOneIsRunning() async throws {
        let (engine, paths) = try await backupEngine()
        _ = try await engine.store!.add("people", ["name": "Kabira Testname", "label": "Mother"], label: "made up")
        let backup = paths.root.appendingPathComponent("made-up.dump")
        try engine.server.dump(to: backup)
        let image = try engine.backup.backUp(to: drive(paths))
        try await engine.db.execute("delete from people where label = 'Mother'")

        try await engine.restoring {
            try engine.server.stage(from: backup)
            // Pressed twice: being refused once doesn't let the next press through while the first still runs.
            for press in ["second", "third"] {
                do {
                    try await engine.restore(from: image, passphrase: "a mistyped made-up phrase")
                    XCTFail("the \(press) restore ran")
                } catch {
                    XCTAssertEqual(error as? Engine.RestoreError, .alreadyRestoring, "the \(press) restore")
                    XCTAssertEqual(error.localizedDescription, "A restore is already running, so this one didn't start. Wait for it to finish, then try again.")
                }
            }
            XCTAssertTrue(engine.server.stagedLeftOver, "the first restore's separate copy is still there")
            XCTAssertFalse(engine.memoryAvailable, "memory stays away until the first restore ends")
            try engine.server.swapInStaged()
        }
        var mother = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(mother, 1, "the first restore went through")
        XCTAssertTrue(engine.memoryAvailable)

        // Once no restore is running, another can start, also after one that failed.
        do {
            try await engine.restore(from: image, passphrase: "a mistyped made-up phrase")
            XCTFail("a mistyped phrase opened the backup")
        } catch { XCTAssertNil(error as? Engine.RestoreError, "\(error)") }
        try await engine.db.execute("delete from people where label = 'Mother'")
        try await engine.restore(from: image, passphrase: "made-up-backup-phrase")
        mother = try await engine.db.scalarInt("select count(*)::int from people where label = 'Mother'")
        XCTAssertEqual(mother, 1)
    }

    /// An engine on a throwaway folder with a made-up backup passphrase.
    private func backupEngine() async throws -> (Engine, AppPaths) {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspu-\(UUID().uuidString.prefix(6))", isDirectory: true))
        addTeardownBlock { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        try engine.backup.setPassphrase("made-up-backup-phrase")
        return (engine, paths)
    }

    private func drive(_ paths: AppPaths) throws -> URL {
        let folder = paths.root.appendingPathComponent("pen-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The files under `folder` holding `marker`, read as raw bytes.
    private func filesHolding(_ marker: String, in folder: URL) throws -> [String] {
        let grep = Process()
        grep.executableURL = URL(fileURLWithPath: "/usr/bin/grep")
        grep.arguments = ["-r", "-i", "-l", "-a", "-F", "--", marker, folder.path]
        let out = Pipe()
        grep.standardOutput = out
        grep.standardError = FileHandle.nullDevice
        try grep.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        grep.waitUntilExit()
        let files = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        if grep.terminationStatus > 1 && files.isEmpty { XCTFail("the search of \(folder.path) failed") }
        return files
    }
}
