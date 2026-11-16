import XCTest
@testable import TSPCore

/// The agent's memory on a throwaway PostgreSQL, with a made-up family: Arjun, his mother Kavita, his sister Riya.
final class MemoryTests: XCTestCase {
    struct Family { let memory: MemoryStore; let store: Store; let arjun: Int; let kavita: Int; let riya: Int }

    func family(_ t: TestDatabase) async throws -> Family {
        try await Schema.migrate(t.db)
        try await MemorySchema.ensure(t.db)
        let store = Store(db: t.db)
        let arjun = try await store.add("people", ["name": "Arjun", "label": "Me", "sort": 0], label: "Add person")
        let kavita = try await store.add("people", ["name": "Kavita", "label": "Mother", "sort": 1], label: "Add person")
        let riya = try await store.add("people", ["name": "Riya", "label": "Sister", "sort": 2], label: "Add person")
        return Family(memory: MemoryStore(db: t.db, paths: t.paths), store: store, arjun: arjun, kavita: kavita, riya: riya)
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

    /// Why, why not, a link and a day to look again.
    func testDetailsAndSource() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        let account = try await t.db.insert("accounts", ["person_id": .from(f.arjun), "kind": "bank", "institution": "Test Bank", "number": "000000001111"])
        let details = NoteDetails(why: "It has the lowest charges", whyNot: "The other bank is too far", link: NoteLink(.account, account),
                                  lookAgainOn: "2027-01-15")
        let id = saved(try await m.remember(person: f.arjun, kind: .decision, body: "Arjun keeps his salary in Test Bank", details: details,
                                            source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(id, to: "Arjun keeps his salary in Test Bank for now", source: "page", by: .you, on: "2026-03-01")
        let versions = try await m.history(id).versions
        XCTAssertEqual(versions.count, 2)
        for v in versions {  // a change keeps the details it wasn't given
            XCTAssertEqual(v.why, "It has the lowest charges")
            XCTAssertEqual(v.whyNot, "The other bank is too far")
            XCTAssertEqual(v.link, NoteLink(.account, account))
            XCTAssertEqual(v.lookAgainOn, "2027-01-15")
        }
        _ = saved(try await m.remember(person: nil, kind: .plan, body: "Save for Riya's wedding", details: NoteDetails(link: NoteLink(.goal, 7)),
                                       source: "document:12", by: .agent, on: "2026-01-01"))
        await expectError(.linkNotFound) {
            _ = try await m.remember(person: nil, kind: .fact, body: "Gold fund note", details: NoteDetails(link: NoteLink(.holding, 999)), source: "chat", by: .agent)
        }
        await expectError(.holdsAmount) {
            _ = try await m.remember(person: nil, kind: .fact, body: "A note", details: NoteDetails(why: "It saves Rs 500"), source: "chat", by: .agent)
        }
        await expectError(.tooLong) {
            _ = try await m.remember(person: nil, kind: .fact, body: "A note", details: NoteDetails(whyNot: String(repeating: "b", count: 401)), source: "chat", by: .agent)
        }
    }

    func testForgetLeavesNoTrace() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        let marker = marker("ZEBRAQUARTZ")
        for day in 1...20 {
            _ = saved(try await m.remember(person: f.kavita, kind: .plan, body: "Kavita's book club meets on day \(day)", source: "chat", by: .agent, on: "2026-01-01"))
        }
        let id = saved(try await m.remember(person: f.riya, kind: .plan, body: "Riya wants to visit \(marker) lake", details: NoteDetails(why: "Her friends went to \(marker)"),
                                            source: "chat", by: .agent, on: "2026-01-01"))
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

    /// While a restore runs, memory is away: engine.memory is nil, and a store taken before the restore refuses reads,
    /// so a note forgotten since the backup can't be read before it is deleted again (issue #55).
    func testMemoryIsAwayWhileARestoreRuns() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        let old = try XCTUnwrap(engine.memory)
        let id = saved(try await old.remember(person: nil, kind: .fact, body: "The spare key is with the neighbour", source: "chat", by: .you, on: "2026-01-01"))
        let backup = paths.root.appendingPathComponent("backup.dump")
        try engine.server.dump(to: backup)
        try await old.forget(id)

        // The moment that matters: the backup has been copied in (it still holds the note) and the forgotten notes
        // haven't been deleted again. A read then, through the store taken before the restore, must not see the note.
        // The restore step is synchronous, so the read runs in a task of its own and is waited for.
        var awayBefore = false, awayAfter = false
        let readThen = ReadResult()
        try await engine.restoring {
            awayBefore = engine.memory == nil
            try engine.server.restore(from: backup)
            awayAfter = engine.memory == nil
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                do { readThen.set(.success(try await old.current())) } catch { readThen.set(.failure(error)) }
                done.signal()
            }
            done.wait()
        }
        XCTAssertTrue(awayBefore && awayAfter, "memory is away while the restore runs")
        switch readThen.value {
        case .success(let notes)?: XCTFail("the old store answered during the restore" + (notes.contains { $0.noteId == id } ? ", with the forgotten note" : ""))
        case .failure(let error)?: XCTAssertEqual(error as? MemoryError, .beingRestored, "\(error)")
        case nil: XCTFail("no read")
        }

        // The store taken before the restore keeps refusing; the new one is back, without the note.
        await expectError(.beingRestored) { _ = try await old.current() }
        let new = try XCTUnwrap(engine.memory)
        XCTAssertFalse(new === old)
        let notes = try await new.current()
        XCTAssertFalse(notes.contains { $0.noteId == id })
        await engine.stop()
    }

    /// One read's outcome, handed from the task that made it.
    final class ReadResult: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Result<[MemoryNote], Error>?
        var value: Result<[MemoryNote], Error>? { lock.withLock { stored } }
        func set(_ r: Result<[MemoryNote], Error>) { lock.withLock { stored = r } }
    }

    /// A store closed for a restore refuses every read and write with a plain message, never an old answer.
    func testAClosedStoreRefuses() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        let id = saved(try await m.remember(person: nil, kind: .fact, body: "Arjun's car is blue", source: "chat", by: .you, on: "2026-01-01"))
        m.close()
        await expectError(.beingRestored) { _ = try await m.current() }
        await expectError(.beingRestored) { _ = try await m.search("car") }
        await expectError(.beingRestored) { _ = try await m.history(id) }
        await expectError(.beingRestored) { _ = try await m.remember(person: nil, kind: .fact, body: "Riya likes tea", source: "chat", by: .you) }
        XCTAssertEqual(MemoryError.beingRestored.errorDescription, "Memory is being restored. Try again in a moment.")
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

    /// Undoing "Add person" while the agent keeps notes about that person explains itself in plain words.
    func testUndoingAPersonWithNotesSaysWhy() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t)
        _ = saved(try await f.memory.remember(person: f.riya, kind: .fact, body: "Riya is moving to Pune", source: "chat", by: .agent, on: "2026-01-01"))
        let addRiya = try await f.store.batches().first { $0.label == "Add person" }?.id
        do {
            _ = try await f.store.undo(batch: try XCTUnwrap(addRiya))
            XCTFail("the undo should be refused")
        } catch {
            guard case .personHasNotes? = error as? Store.UndoError else { return XCTFail("not a plain message: \(error)") }
            XCTAssertEqual(error.localizedDescription, "The agent keeps notes about this person. Forget those notes first, then undo.")
        }
        let people = try await t.db.scalarInt("select count(*) from people")
        XCTAssertEqual(people, 3)
    }

    /// What a note may say: no money amounts in its wording, and a source of a fixed shape.
    func testTheStoreRefusesAmountsAndOddSources() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let f = try await family(t), m = f.memory
        await expectError(.holdsAmount) { _ = try await m.remember(person: f.arjun, kind: .fact, body: "Riya's SIP is 5000 every month", source: "chat", by: .agent, on: "2026-01-01") }
        let id = saved(try await m.remember(person: f.arjun, kind: .fact, body: "Mother is 62", source: "chat", by: .agent, on: "2026-01-01"))
        await expectError(.holdsAmount) { try await m.change(id, to: "Kavita's pension is 25k", source: "chat", by: .agent, on: "2026-02-01") }
        await expectError(.holdsAmount) { try await m.correct(id, to: "The car loan EMI is INR 12000", on: "2026-02-01") }
        for source in ["chat about the rent", "statement", "email:", "page:12a", ""] {
            await expectError(.badSource) { _ = try await m.remember(person: nil, kind: .fact, body: "A note", source: source, by: .agent) }
        }
        let bodies = try await t.db.scalarText("select string_agg(body, '|') from memory_notes")
        XCTAssertEqual(bodies, "Mother is 62")
    }

    func testAmountGuard() async throws {
        let refused = [
            "Arjun's SIP is ₹5000 a month", "Kavita keeps Rs. 20000 in the locker", "The car loan EMI is INR 12000", "Arjun owes $300 to a friend",
            "The US fund is worth USD 4000", "Kavita gave 500 rupees to the temple", "Gold bought for 2 lakh", "The flat cost 1.2 crore",
            "Arjun's bonus was 3 lacs", "The plot is valued at 90 cr", "Riya earns 80k a month", "Kavita's FD is 10 L",
            "The house is worth 1 million", "Arjun's FD is 1,00,000", "Riya has 100,000 in savings", "The plan costs 999/- per year",
            "Kavita paid 2500₹ for the repair", "Riya's laptop was 85,000",
            // Bare numbers of 4 or more digits that aren't years, number words, and currency words, signs and codes.
            "Riya's SIP is 5000 every month", "Kavita's pension is 25000", "Arjun lent fifty thousand to a friend", "The repair cost a few hundred",
            "The bonus was two lakh", "Kavita prefers to be paid in rupees", "Keep the US shares in dollars", "The fees are paid in EUR",
            "The trip cost £90", "The flat number is 1203", "Rent went up by 1500 this year", "Arjun saves 12000 every month",
        ]
        let allowed = [
            "Mother is 62", "Kavita turns 63 on 15 March", "Riya's PPF matures in 2031", "Arjun has 2 years left on his car loan",
            "3 people live in the Gurugram flat", "The SIP date is the 5th of every month", "Riya prefers email statements",
            "Kavita's policy renews every 12 months", "Arjun plans to retire at 58", "The flat is on the 4th floor", "Riya wants a 2BHK flat in Pune",
            "Arjun's car insurance renews in March 2027", "Kavita has 2 grandchildren", "The family has 4 bank accounts",
            "Riya's masters takes 2 years from 2026", "Arjun runs 10 kms on Sundays", "Kavita takes 2 tablets a day", "The FD rate is 7.1%",
            "Arjun's loan ends on 31/03/2030", "Riya was born in 1998", "The locker is at branch 12", "Kavita visits the doctor every 3 months",
            "Arjun holds 50 units of the index fund", "The family car is 6 years old", "Kavita prefers calls after 6 pm",
            "Review the portfolio on 1 April every year", "Arjun owns 2 plots of land", "Riya's lease ends in 11 months",
            "Kavita's pension starts at age 60", "Grandfather was born in 1931 and the house was built in 2099",
        ]
        XCTAssertEqual(refused.count, 30)
        XCTAssertEqual(allowed.count, 30)
        for s in refused { XCTAssertTrue(AmountGuard.holdsAmount(s), "should refuse: \(s)") }
        for s in allowed { XCTAssertFalse(AmountGuard.holdsAmount(s), "should allow: \(s)") }
        // Found by the self-check: a year before a full stop or comma is still a year; salaries in LPA and "bucks" are amounts.
        for s in ["Riya's PPF matures in 2031.", "In 2027, Arjun moves to Pune", "Born in 1998; moved in 2024."] {
            XCTAssertFalse(AmountGuard.holdsAmount(s), "should allow: \(s)")
        }
        for s in ["Arjun earns 12 LPA", "Riya earns 1.2 lpa", "Arjun pays 50 bucks", "The fund grew to 2031.5"] {
            XCTAssertTrue(AmountGuard.holdsAmount(s), "should refuse: \(s)")
        }
        // Found in review: a currency code written right against the number is still a currency code.
        for s in ["Kavita paid Rs500 for the repair", "Arjun gave 500rs to Riya", "The fee is INR750", "Arjun sent USD300 home", "Riya spent two crore"] {
            XCTAssertTrue(AmountGuard.holdsAmount(s), "should refuse: \(s)")
        }
        // ...while ordinary words that contain those letters are fine.
        for s in ["Arjun works long hours", "Mrs Sharma lives next door", "Riya is 25 yrs old", "The app has 3 users", "Kavita likes Indian stocks",
                  "Arjun has 2 credit cards", "Riya walks across the park", "Kavita visits Europe in May", "Arjun prefers yours to ours"] {
            XCTAssertFalse(AmountGuard.holdsAmount(s), "should allow: \(s)")
        }
    }

    /// Every border of every amount word, checked where letters, digits and punctuation touch (review rounds 1 and 2).
    func testAmountGuardBorders() {
        func mixed(_ w: String) -> String { String(w.enumerated().map { $0.offset % 2 == 0 ? Character($0.element.uppercased()) : $0.element }) }
        let words = ["rs", "inr", "usd", "eur", "gbp", "rupee", "rupees", "dollar", "dollars", "euro", "euros", "paise", "buck", "bucks",
                     "hundred", "hundreds", "thousand", "thousands", "lakh", "lakhs", "lac", "lacs", "crore", "crores",
                     "million", "millions", "billion", "billions"]
        for w in words {
            for form in ["5\(w)", "\(w)5", "5 \(w)", "5-\(w)", "\(w)-5", "5 \(w).", "5 \(w),", "5\(w).", "5 \(mixed(w))", "\(w.uppercased())500"] {
                XCTAssertTrue(AmountGuard.holdsAmount("It came to \(form) in all"), "should refuse: \(form)")
            }
        }
        for form in ["50k", "50 k", "50k.", "50k,", "50K", "50k-", "50k5", "10L", "10 l.", "2cr", "2 Cr,", "12lpa", "12 LPA.", "999/-", "999 /-",
                     "ab1,00,000cd", "x100,000.", "A5000", "5000B", "5000-", "id12345"] {
            XCTAssertTrue(AmountGuard.holdsAmount("It came to \(form) in all"), "should refuse: \(form)")
        }
        // Found by the self-check of round 2: a number right after a comma or full stop, plural suffixes, and a few more words.
        for s in ["Paid the rent,15000 this month", "Paid the rent,25,000 this month", "Paid the rent.15000 later", "FD of 5 Crs", "Paid 2 Ls", "Pays 5Ks",
                  "Paid 50 paisa", "Paid 50 cents", "Paid 2 trillion", "Paid 5 hazaar", "Paid 5 hazar", "Paid 5 grand", "Paid ＄300", "Paid ﹩300"] {
            XCTAssertTrue(AmountGuard.holdsAmount(s), "should refuse: \(s)")
        }
        // Ordinary words and units that touch the same letters stay allowed. "millionaire" and "Lakshmi" are not amounts;
        // "crores" is the plural of an amount word, so it is refused above.
        for s in ["Arjun works long hours", "Mrs Sharma lives next door", "Riya is 25 yrs old", "The app has 3 users", "Kavita likes Indian stocks",
                  "Arjun has 2 credit cards", "Riya walks across the park", "Kavita visits Europe in May", "Arjun prefers yours to ours",
                  "There is no lack of time", "Riya runs 5 kilometres", "Arjun walks 5km a day", "The millionaire's daughter is a friend",
                  "Lakshmi is Kavita's friend", "The parcel weighs 5kg", "Arjun runs 10 kms on Sundays", "Riya drinks 3 litres of water",
                  "Riya is a thousandth fan", "In the 2030s Riya moves abroad", "The FD rate rose 10 per cent", "Interest is 7.125% a year",
                  "Arjun holds 0.12345 units", "Kavita's grandmother lives in Pune", "They met at the Grand Hyatt", "Arjun avoids every hazard",
                  "The bag weighs 10 lbs", "Riya bought 3 percent more"] {
            XCTAssertFalse(AmountGuard.holdsAmount(s), "should allow: \(s)")
        }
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

        // The read's own time in the database (issue #60): the fastest of five EXPLAIN ANALYZE readings of the very query
        // current() runs, without per-step timing, is held to 0.1 s. It leaves out sending and decoding the notes, which a
        // busy Mac slows most, so it is far less sensitive to the Mac's load, though not immune to it (it is still elapsed
        // time). The fastest whole read, with the app's own decoding, is held to 0.25 s as a backstop.
        let warm = try await m.current(on: "2026-11-14")
        XCTAssertEqual(warm.count, 10000)
        var database: [Double] = [], times: [TimeInterval] = []
        for _ in 0..<5 {
            let plan = try await t.db.jsonText("explain (analyze, timing off, format json) " + MemoryStore.asJSON(MemoryStore.currentNotesSQL),
                                               [.text("2026-11-14"), .opt(Int?.none)])
            database.append((JSONValue.parse(plan)?.array?.first?["Execution Time"]?.double ?? .infinity) / 1000)
            let clock = Date()
            let now = try await m.current(on: "2026-11-14")
            times.append(Date().timeIntervalSince(clock))
            XCTAssertEqual(now.count, 10000)
        }
        // forget() keeps one timing: it is around 0.3 s against 3 s, so a busy Mac doesn't come near the limit.
        let clock = Date()
        try await m.forget(5000)
        let forgetTime = Date().timeIntervalSince(clock)
        print("Memory speed with 10,000 notes: in the database " + database.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")
              + String(format: " ms (fastest %.0f ms); current() ", (database.min() ?? 0) * 1000)
              + times.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")
              + String(format: " ms (fastest %.0f ms); forget() %.0f ms", (times.min() ?? 0) * 1000, forgetTime * 1000))
        XCTAssertLessThanOrEqual(database.min() ?? .infinity, 0.1, "the database's own time for the read")
        XCTAssertLessThan(times.min() ?? .infinity, 0.25, "the whole read, as a backstop")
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
