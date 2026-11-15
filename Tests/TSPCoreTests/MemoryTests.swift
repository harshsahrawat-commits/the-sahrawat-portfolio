import XCTest
@testable import TSPCore

/// The agent's memory on a throwaway PostgreSQL, with a made-up family: Arjun, his mother Kavita, his sister Riya.
final class MemoryTests: XCTestCase {
    struct Family { let memory: MemoryStore; let arjun: Int; let kavita: Int; let riya: Int }

    func family(_ t: TestDatabase) async throws -> Family {
        try await Schema.migrate(t.db)
        try await MemorySchema.ensure(t.db)
        let store = Store(db: t.db)
        let arjun = try await store.add("people", ["name": "Arjun", "label": "Me", "sort": 0], label: "Add person")
        let kavita = try await store.add("people", ["name": "Kavita", "label": "Mother", "sort": 1], label: "Add person")
        let riya = try await store.add("people", ["name": "Riya", "label": "Sister", "sort": 2], label: "Add person")
        return Family(memory: MemoryStore(db: t.db, paths: t.paths), arjun: arjun, kavita: kavita, riya: riya)
    }

    func saved(_ result: RememberResult, file: StaticString = #filePath, line: UInt = #line) -> Int {
        guard case .saved(let id) = result else { XCTFail("not saved: \(result)", file: file, line: line); return -1 }
        return id
    }

    func expectError(_ expected: MemoryError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("no error", file: file, line: line) } catch {
            XCTAssertEqual(error as? MemoryError, expected, file: file, line: line)
        }
    }

    func marker(_ word: String) -> String { word + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! }) }

    func testTimeRuleAndThirtyCases() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory

        let job = saved(try await m.remember(person: f.arjun, kind: .fact, body: "Arjun works at Northwind", source: "chat", by: .agent, on: "2025-06-01"))
        // The database itself refuses an overlapping version of one note, and a range of no days.
        for range in ["daterange('2025-07-01', null)", "daterange('2025-07-01', '2025-07-01')"] {
            do {
                try await t.db.execute("insert into memory_notes (note_id, created_at, valid_during, kind, body, source, changed_by) values ($1, now(), \(range), 'fact', 'Overlap', 'chat', 'agent')",
                                       [.int(job)])
                XCTFail("the database saved \(range)")
            } catch {}
        }
        // A change closes the old version and opens a new one; on the day a version started it replaces it instead.
        try await m.change(job, to: "Arjun works at Contoso", source: "chat", by: .agent, on: "2026-02-01")
        var h = try await m.history(job)
        XCTAssertEqual(h.versions.map(\.validFrom), ["2025-06-01", "2026-02-01"])
        XCTAssertEqual(h.versions.map(\.validUntil), ["2026-02-01", nil])
        try await m.change(job, to: "Arjun works at Contoso Labs", source: "chat", by: .agent, on: "2026-02-01")
        h = try await m.history(job)
        XCTAssertEqual(h.versions.map(\.body), ["Arjun works at Northwind", "Arjun works at Contoso Labs"])
        XCTAssertEqual(h.edits.map(\.action), ["remember", "change", "change"])
        XCTAssertEqual(h.edits.last?.before?["body"], .string("Arjun works at Contoso"))
        try await m.end(job, on: "2026-09-01", by: .you)

        let paper = saved(try await m.remember(person: f.kavita, kind: .preference, body: "Kavita prefers paper statements", source: "chat", by: .agent, on: "2025-01-01"))
        try await m.change(paper, to: "Kavita prefers email statements", source: "page", by: .you, on: "2025-08-15")
        let study = saved(try await m.remember(person: f.riya, kind: .plan, body: "Riya plans a masters in Pune", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(study, to: "Riya plans a masters in Delhi", source: "chat", by: .agent, on: "2026-05-01")
        try await m.change(study, to: "Riya chose Delhi University", kind: .decision, source: "chat", by: .agent, on: "2026-07-01")
        let renewal = saved(try await m.remember(person: nil, kind: .plan, body: "Car insurance renews every March", source: "chat", by: .agent, on: "2025-03-01"))
        try await m.end(renewal, on: "2025-04-01", by: .agent)
        _ = saved(try await m.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "chat", by: .you, on: "2024-12-01"))
        let age = saved(try await m.remember(person: f.kavita, kind: .fact, body: "Kavita is 62", source: "chat", by: .agent, on: "2026-03-15"))

        let short = ["Arjun works at Northwind": "northwind", "Arjun works at Contoso Labs": "contoso", "Kavita prefers paper statements": "paper",
                     "Kavita prefers email statements": "email", "Riya plans a masters in Pune": "pune", "Riya plans a masters in Delhi": "delhi",
                     "Riya chose Delhi University": "du", "Car insurance renews every March": "renewal", "The family moved to Gurugram": "move",
                     "Kavita is 62": "age"]
        func names(_ notes: [MemoryNote]) -> Set<String> { Set(notes.map { short[$0.body] ?? $0.body }) }

        // 1-25: what is true on a day, for everyone or one person (whose view includes the whole household's).
        let onDay: [(String, Int?, Set<String>)] = [
            ("2024-11-30", nil, []), ("2024-12-01", nil, ["move"]), ("2025-01-01", nil, ["move", "paper"]),
            ("2025-03-01", nil, ["move", "paper", "renewal"]), ("2025-03-31", nil, ["move", "paper", "renewal"]),
            ("2025-04-01", nil, ["move", "paper"]), ("2025-06-01", nil, ["move", "paper", "northwind"]),
            ("2025-08-14", nil, ["move", "paper", "northwind"]), ("2025-08-15", nil, ["move", "email", "northwind"]),
            ("2026-01-01", nil, ["move", "email", "northwind", "pune"]), ("2026-01-31", nil, ["move", "email", "northwind", "pune"]),
            ("2026-02-01", nil, ["move", "email", "contoso", "pune"]), ("2026-03-14", nil, ["move", "email", "contoso", "pune"]),
            ("2026-03-15", nil, ["move", "email", "contoso", "pune", "age"]), ("2026-04-30", nil, ["move", "email", "contoso", "pune", "age"]),
            ("2026-05-01", nil, ["move", "email", "contoso", "delhi", "age"]),
            ("2026-06-30", nil, ["move", "email", "contoso", "delhi", "age"]), ("2026-07-01", nil, ["move", "email", "contoso", "du", "age"]),
            ("2026-08-31", nil, ["move", "email", "contoso", "du", "age"]), ("2026-09-01", nil, ["move", "email", "du", "age"]),
            ("2026-06-01", f.kavita, ["move", "email", "age"]), ("2026-06-01", f.riya, ["move", "delhi"]),
            ("2026-06-01", f.arjun, ["move", "contoso"]), ("2025-03-15", f.arjun, ["move", "renewal"]),
            ("2025-03-15", f.kavita, ["move", "renewal", "paper"]),
        ]
        for (day, person, expected) in onDay {
            let found = try await m.trueOn(day, person: person)
            XCTAssertEqual(names(found), expected, "true on \(day) for \(person.map(String.init) ?? "everyone")")
        }
        let todayView = try await m.current(on: "2026-06-01")
        XCTAssertEqual(names(todayView), ["move", "email", "contoso", "delhi", "age"])

        // 26-30: what started and ended in a range of days (an ended version stops being true on its day).
        let ranges: [(String, String, [String])] = [
            ("2025-08-01", "2025-08-31", ["ended paper 2025-08-15", "started email 2025-08-15"]),
            ("2026-02-01", "2026-02-01", ["ended northwind 2026-02-01", "started contoso 2026-02-01"]),
            ("2026-05-01", "2026-07-01", ["ended pune 2026-05-01", "started delhi 2026-05-01", "ended delhi 2026-07-01", "started du 2026-07-01"]),
            ("2025-03-01", "2025-04-01", ["started renewal 2025-03-01", "ended renewal 2025-04-01"]),
            ("2026-09-01", "2026-12-31", ["ended contoso 2026-09-01"]),
        ]
        for (from, to, expected) in ranges {
            let found = try await m.changes(from: from, to: to).map { "\($0.what) \(short[$0.version.body] ?? $0.version.body) \($0.day)" }
            XCTAssertEqual(found, expected, "changes \(from) to \(to)")
        }

        let studyHistory = try await m.history(study)
        XCTAssertEqual(studyHistory.versions.map(\.kind), [.plan, .plan, .decision])
        XCTAssertEqual(studyHistory.versions.map(\.validUntil), ["2026-05-01", "2026-07-01", nil])

        await expectError(.notTrueThatDay) { try await m.change(renewal, to: "Renews in April", source: "chat", by: .agent, on: "2025-06-01") }
        await expectError(.useForget) { try await m.end(age, on: "2026-03-15", by: .you) }
        await expectError(.notFound) { try await m.change(999_999, to: "Nothing", source: "chat", by: .agent, on: "2025-06-01") }
        await expectError(.badDay) { _ = try await m.trueOn("2026-02-30") }
        await expectError(.empty) { try await m.correct(job, to: "   ", on: "2025-07-01") }
        await expectError(.tooLong) { try await m.correct(job, to: String(repeating: "a", count: 401), on: "2025-07-01") }
    }

    func testForgetLeavesNoTrace() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        let marker = marker("ZEBRAQUARTZ")
        for day in 1...20 {
            _ = saved(try await m.remember(person: f.kavita, kind: .plan, body: "Kavita's book club meets on day \(day)", source: "chat", by: .agent, on: "2026-01-01"))
        }
        let id = saved(try await m.remember(person: f.riya, kind: .plan, body: "Riya wants to visit \(marker) lake", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(id, to: "Riya will visit \(marker) lake in May", source: "chat", by: .you, on: "2026-03-01")
        try await m.correct(id, to: "Riya will visit \(marker) lake in June", on: "2026-03-01")
        try await t.db.execute("analyze")
        try await t.db.execute("checkpoint")
        // First make sure the search can see it, so the test can't pass by not looking.
        let seenBefore = try filesHolding(marker, in: t.paths.database)
        XCTAssertFalse(seenBefore.isEmpty, "the marker should be in the data folder before forgetting")

        let oldDump = t.paths.root.appendingPathComponent("before.dump"), newDump = t.paths.root.appendingPathComponent("after.dump")
        try t.server.dump(to: oldDump)

        try await m.forget(id)

        XCTAssertEqual(try filesHolding(marker, in: t.paths.database), [], "the data folder still holds it")
        XCTAssertEqual(try filesHolding(marker, in: t.paths.logs), [], "the logs hold it")
        try t.server.dump(to: newDump)
        XCTAssertFalse(try plainText(of: newDump).localizedCaseInsensitiveContains(marker), "a new backup holds it")
        XCTAssertTrue(try plainText(of: oldDump).contains(marker), "the old backup should still hold it")

        // The list of forgotten notes holds an id and a time, never words.
        let text = try String(contentsOf: m.forgottenFile, encoding: .utf8)
        for word in [marker, "Riya", "lake", "June"] { XCTAssertFalse(text.localizedCaseInsensitiveContains(word)) }
        let list = try m.readForgotten()
        XCTAssertEqual(list.forgotten.map(\.id), [id])
        XCTAssertFalse(list.cleanupPending)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary, ["cleanup_pending": false, "forgotten": [["id": id, "created_at": list.forgotten[0].createdAt]]])
        let left = try await m.history(id)
        XCTAssertEqual(left.versions, [])
        XCTAssertEqual(left.edits, [])
        let others = try await m.current(on: "2026-06-01")
        XCTAssertEqual(others.count, 20)
        await expectError(.notFound) { try await m.forget(id) }
    }

    /// ANALYZE leaves an emptied table's old statistics in place, and those can quote a common wording.
    func testForgettingTheLastMemoriesLeavesNoStatistics() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t)
        let marker = marker("PELICANOPAL")
        var ids: [Int] = []
        for _ in 0..<3 {
            ids.append(saved(try await f.memory.remember(person: nil, kind: .fact, body: "The family dog is called \(marker)", source: "chat", by: .you, on: "2026-01-01")))
        }
        try await t.db.execute("analyze")
        let quoted = try await t.db.scalarInt("select count(*) from pg_statistic where stavalues1::text ilike $1 or stavalues2::text ilike $1", [.text("%\(marker)%")])
        XCTAssertGreaterThan(quoted ?? 0, 0, "the statistics should quote the wording before forgetting")
        for id in ids { try await f.memory.forget(id) }
        XCTAssertEqual(try filesHolding(marker, in: t.paths.database), [])
    }

    func testRestoringAnOldBackupCantBringItBack() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        let marker = marker("QUOKKAMARBLE")
        let keep = saved(try await m.remember(person: f.arjun, kind: .fact, body: "Arjun's car is blue", source: "chat", by: .agent, on: "2026-01-01"))
        let id = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun is planning a surprise at \(marker)", source: "chat", by: .agent, on: "2026-01-01"))

        let backup = t.paths.root.appendingPathComponent("backup.dump")
        try t.server.dump(to: backup)
        try await m.forget(id)
        try t.server.restore(from: backup)
        let back = try await t.db.scalarInt("select count(*) from memory_notes where note_id = $1", [.int(id)])
        XCTAssertEqual(back, 1, "the old backup brings it back until it is deleted again")

        // What the app runs after a restore and at every start.
        let again = await MemorySchema.start(t.db, paths: t.paths)
        XCTAssertNotNil(again)
        let gone = try await t.db.scalarInt("select (select count(*) from memory_notes where note_id = $1) + (select count(*) from memory_edits where note_id = $1)",
                                            [.int(id)])
        XCTAssertEqual(gone, 0)
        let kept = try await m.history(keep)
        XCTAssertEqual(kept.versions.map(\.body), ["Arjun's car is blue"])
        XCTAssertEqual(try filesHolding(marker, in: t.paths.database), [])
        XCTAssertEqual(try filesHolding(marker, in: t.paths.logs), [])
    }

    /// A restore that fails after the database was swapped (say, while copying documents) still deletes forgotten notes.
    func testRestoreThatFailsAfterTheSwapStillForgets() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        let memory = try XCTUnwrap(engine.memory)
        let id = saved(try await memory.remember(person: nil, kind: .fact, body: "The spare key is with the neighbour", source: "chat", by: .you, on: "2026-01-01"))
        let backup = paths.root.appendingPathComponent("backup.dump")
        try engine.server.dump(to: backup)
        try await memory.forget(id)

        struct CopyFailed: Error {}
        do {
            try await engine.restoring { try engine.server.restore(from: backup); throw CopyFailed() }
            XCTFail("the restore should fail")
        } catch is CopyFailed {}
        let left = try await engine.db.scalarInt("select count(*) from memory_notes where note_id = $1", [.int(id)])
        XCTAssertEqual(left, 0)
        XCTAssertTrue(engine.memoryAvailable)
        await engine.stop()
    }

    /// Also: memory stays out of the money records' change log, whose old text would defeat a real delete.
    func testEditsKeepHistoryAndTheAgentRespectsYourWording() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        XCTAssertTrue(Set(Schema.loggedTables).isDisjoint(with: MemorySchema.tables))
        let triggers = try await t.db.scalarInt(
            "select count(*) from pg_trigger where not tgisinternal and tgrelid = any(array['memory_notes', 'memory_edits']::regclass[])")
        XCTAssertEqual(triggers, 0)
        let logged = try await t.db.scalarInt("select count(*) from change_log")

        // Harsh changing a note keeps the old version.
        let sip = saved(try await m.remember(person: f.riya, kind: .preference, body: "Riya likes her SIP on the 5th", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(sip, to: "Riya likes her SIP on the 10th", source: "page", by: .you, on: "2026-02-01")
        let sipHistory = try await m.history(sip)
        XCTAssertEqual(sipHistory.versions.map(\.body), ["Riya likes her SIP on the 5th", "Riya likes her SIP on the 10th"])
        XCTAssertEqual(sipHistory.versions.map(\.changedBy), [.agent, .you])
        XCTAssertEqual(sipHistory.versions.first?.validUntil, "2026-02-01")
        // The agent offering the wording he changed away from, in another case and spacing, is not saved...
        let offered = try await m.remember(person: f.riya, kind: .preference, body: "riya likes her  SIP on the 5TH", source: "chat", by: .agent, on: "2026-03-01")
        XCTAssertEqual(offered, .matchesWordingYouChanged(sip))
        // ...but Harsh himself may save it.
        _ = saved(try await m.remember(person: f.riya, kind: .preference, body: "Riya likes her SIP on the 5th", source: "page", by: .you, on: "2026-03-01"))

        // Correcting replaces the wording in place: no new version, and the edit keeps the old wording.
        let goal = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun plans to retire at 55", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.correct(goal, to: "Arjun plans to retire at 58", on: "2026-06-01")
        let goalHistory = try await m.history(goal)
        XCTAssertEqual(goalHistory.versions.map(\.body), ["Arjun plans to retire at 58"])
        XCTAssertEqual(goalHistory.versions.first?.validFrom, "2026-01-01")
        XCTAssertEqual(goalHistory.edits.map(\.action), ["remember", "correct"])
        XCTAssertEqual(goalHistory.edits.last?.who, .you)
        XCTAssertEqual(goalHistory.edits.last?.before?["body"], .string("Arjun plans to retire at 55"))
        let corrected = try await m.remember(person: f.arjun, kind: .plan, body: "Arjun plans to retire at 55", source: "chat", by: .agent, on: "2026-07-01")
        XCTAssertEqual(corrected, .matchesWordingYouChanged(goal))

        // A same-day change by Harsh (replaced in place) counts too.
        let yoga = saved(try await m.remember(person: f.kavita, kind: .plan, body: "Kavita joins yoga on Mondays", source: "chat", by: .agent, on: "2026-04-01"))
        try await m.change(yoga, to: "Kavita joins yoga on Tuesdays", source: "page", by: .you, on: "2026-04-01")
        let yogaHistory = try await m.history(yoga)
        XCTAssertEqual(yogaHistory.versions.map(\.body), ["Kavita joins yoga on Tuesdays"])
        let yogaAgain = try await m.remember(person: f.kavita, kind: .plan, body: "Kavita joins yoga on Mondays", source: "chat", by: .agent, on: "2026-05-01")
        XCTAssertEqual(yogaAgain, .matchesWordingYouChanged(yoga))

        // A change the agent made itself doesn't block its old wording.
        let car = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun wants a red car", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(car, to: "Arjun wants a blue car", source: "chat", by: .agent, on: "2026-02-01")
        _ = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun wants a red car", source: "chat", by: .agent, on: "2026-03-01"))

        // Search finds words and near words, among versions true that day.
        let found = try await m.search("yoga", on: "2026-06-01")
        XCTAssertEqual(found.map(\.noteId), [yoga])
        let near = try await m.search("Tuesday yoga", on: "2026-06-01")
        XCTAssertEqual(near.first?.noteId, yoga)
        let old = try await m.search("SIP 5th", on: "2026-01-15")
        XCTAssertEqual(old.map(\.body), ["Riya likes her SIP on the 5th"])
        let everything = try await m.search("SIP", on: "2026-06-01", allVersions: true)
        XCTAssertEqual(everything.count, 3)

        // Nor can the agent use a change to put his old wording back, or replace a version he wrote that same day.
        await expectError(.youChangedThis) { try await m.change(sip, to: "Riya likes her SIP on the 5th", source: "chat", by: .agent, on: "2026-04-01") }
        await expectError(.youChangedThis) { try await m.change(yoga, to: "Kavita joins yoga on Fridays", source: "chat", by: .agent, on: "2026-04-01") }
        let yogaKept = try await m.history(yoga).versions.map(\.body)
        XCTAssertEqual(yogaKept, ["Kavita joins yoga on Tuesdays"])
        // A version Harsh corrected counts as his too (the reviewer's case).
        let retire = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun retires at 55", source: "chat", by: .agent, on: "2026-11-15"))
        try await m.correct(retire, to: "Arjun retires at 58", on: "2026-11-15")
        await expectError(.youChangedThis) { try await m.change(retire, to: "Arjun retires at 60", source: "chat", by: .agent, on: "2026-11-15") }
        let retireKept = try await m.history(retire).versions.map(\.body)
        XCTAssertEqual(retireKept, ["Arjun retires at 58"])

        try await m.end(car, on: "2026-09-01", by: .you)
        try await m.forget(goal)
        let loggedAfter = try await t.db.scalarInt("select count(*) from change_log")
        XCTAssertEqual(loggedAfter, logged)
    }

    func testStartup() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        // It turns WAL reuse off with a reload, no restart.
        try await t.db.execute("alter system set wal_recycle = on")
        try await t.db.execute("select pg_reload_conf()")
        let on = await MemorySchema.start(t.db, paths: t.paths)
        XCTAssertNotNil(on)
        var setting: String?
        for _ in 0..<30 where setting?.hasPrefix("off") != true {
            try await Task.sleep(nanoseconds: 100_000_000)
            setting = try await t.db.scalarText("select setting || ' ' || pending_restart || ' ' || context from pg_settings where name = 'wal_recycle'")
        }
        XCTAssertEqual(setting, "off false superuser")

        // A data folder whose memory tables can't be made still starts, without memory.
        let broken = AppPaths(root: URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: broken.root) }
        let server = PostgresServer(paths: broken)
        try server.start()
        let raw = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
        try await raw.execute("create table memory_notes (id text)")
        await raw.close()
        server.stop()
        let engine = Engine(paths: broken, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        XCTAssertFalse(engine.memoryAvailable)
        let people = try await engine.db.scalarInt("select count(*) from people")
        XCTAssertEqual(people, 0)
        await engine.stop()
    }

    func testSpeedWithTenThousandMemories() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        try await t.db.execute("""
            insert into memory_notes (note_id, created_at, valid_during, person_id, kind, body, source, changed_by)
            select nextval('memory_note_ids'), clock_timestamp(), daterange(date '2025-01-01' + (g % 300)::int, null),
                   case g % 4 when 0 then null when 1 then $1 when 2 then $2 else $3 end,
                   (array['decision', 'preference', 'plan', 'fact'])[1 + g % 4],
                   'Made-up note number ' || g || ' about ' || (array['the flat', 'the car', 'school', 'travel', 'health'])[1 + g % 5],
                   'chat', 'agent'
            from generate_series(1, 10000) g
            """, [.int(f.arjun), .int(f.kavita), .int(f.riya)])
        try await t.db.execute("insert into memory_edits (note_id, who, action, after) select note_id, 'agent', 'remember', jsonb_build_object('body', body) from memory_notes")
        try await t.db.execute("analyze")

        var clock = Date()
        let first = try await m.current(on: "2026-11-14")
        let firstTime = Date().timeIntervalSince(clock)
        clock = Date()
        let now = try await m.current(on: "2026-11-14")
        let currentTime = Date().timeIntervalSince(clock)
        XCTAssertEqual(first.count, 10000)
        XCTAssertEqual(now.count, 10000)
        clock = Date()
        try await m.forget(5000)
        let forgetTime = Date().timeIntervalSince(clock)
        print(String(format: "Memory speed with 10,000 notes: current() %.0f ms (first call %.0f ms), forget() %.0f ms",
                     currentTime * 1000, firstTime * 1000, forgetTime * 1000))
        XCTAssertLessThan(currentTime, 0.1)
        XCTAssertLessThan(forgetTime, 3)
        let left = try await t.db.scalarInt("select count(*) from memory_notes")
        XCTAssertEqual(left, 9999)
    }

    /// Runs a tool and returns its exit status and what it printed.
    func run(_ tool: URL, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), out = Pipe()
        p.executableURL = tool
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Files under `folder` holding `marker` in any letter case.
    func filesHolding(_ marker: String, in folder: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let (status, text) = try run(URL(fileURLWithPath: "/usr/bin/grep"), ["-r", "-i", "-l", "-a", "-F", "--", marker, folder.path])
        let files = text.split(separator: "\n").map(String.init)
        if status > 1 && files.isEmpty { XCTFail("the search of \(folder.path) failed") }
        return files
    }

    /// A dump as plain SQL text.
    func plainText(of dump: URL) throws -> String {
        let (status, text) = try run(PostgresServer.binDirectory()!.appendingPathComponent("pg_restore"), ["-f", "-", dump.path])
        XCTAssertEqual(status, 0)
        return text
    }
}
