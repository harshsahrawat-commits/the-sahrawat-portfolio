import XCTest
@testable import TSPCore

/// The agent's memory on a throwaway PostgreSQL 18, with a made-up family: Arjun, his mother Kavita, his sister Riya.
final class MemoryTests: XCTestCase {
    struct Family { let memory: MemoryStore; let arjun: Int; let kavita: Int; let riya: Int }

    func family(_ t: TestDatabase) async throws -> Family {
        try await Schema.migrate(t.db)
        let ready = try await MemorySchema.ensure(t.db)
        XCTAssertTrue(ready)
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

    // MARK: - The time rule

    func testTimeRuleAndThirtyCases() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory

        let job = saved(try await m.remember(person: f.arjun, kind: .fact, body: "Arjun works at Northwind", source: "chat", by: .agent, on: "2025-06-01"))
        // The database itself refuses an overlapping version of one memory, and a range of no days.
        for range in ["daterange('2025-07-01', null)", "daterange('2025-07-01', '2025-07-01')"] {
            do {
                try await t.db.execute("insert into memory_versions (memory_id, valid_during, kind, body, source, changed_by) values ($1, \(range), 'fact', 'Overlap', 'test', 'agent')",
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
        let renewal = saved(try await m.remember(person: nil, kind: .reminder, body: "Car insurance renews every March", source: "chat", by: .agent, on: "2025-03-01"))
        try await m.end(renewal, on: "2025-04-01", by: .agent)
        _ = saved(try await m.remember(person: nil, kind: .event, body: "The family moved to Gurugram", source: "chat", by: .you, on: "2024-12-01"))
        _ = saved(try await m.remember(person: f.kavita, kind: .fact, body: "Kavita is 62", source: "chat", by: .agent, on: "2026-03-15"))

        let short = ["Arjun works at Northwind": "northwind", "Arjun works at Contoso Labs": "contoso", "Kavita prefers paper statements": "paper",
                     "Kavita prefers email statements": "email", "Riya plans a masters in Pune": "pune", "Riya plans a masters in Delhi": "delhi",
                     "Riya chose Delhi University": "du", "Car insurance renews every March": "renewal", "The family moved to Gurugram": "move",
                     "Kavita is 62": "age"]
        func names(_ versions: [MemoryVersion]) -> Set<String> { Set(versions.map { short[$0.body] ?? $0.body }) }

        // 1-25: what is true on a day, for everyone or one person (whose view includes the whole household's).
        let onDay: [(String, Int?, Set<String>)] = [
            ("2024-11-30", nil, []), ("2024-12-01", nil, ["move"]), ("2025-01-01", nil, ["move", "paper"]),
            ("2025-03-01", nil, ["move", "paper", "renewal"]), ("2025-03-31", nil, ["move", "paper", "renewal"]),
            ("2025-04-01", nil, ["move", "paper"]), ("2025-06-01", nil, ["move", "paper", "northwind"]),
            ("2025-08-14", nil, ["move", "paper", "northwind"]), ("2025-08-15", nil, ["move", "email", "northwind"]),
            ("2026-01-01", nil, ["move", "email", "northwind", "pune"]), ("2026-01-31", nil, ["move", "email", "northwind", "pune"]),
            ("2026-02-01", nil, ["move", "email", "contoso", "pune"]), ("2026-03-14", nil, ["move", "email", "contoso", "pune"]),
            ("2026-03-15", nil, ["move", "email", "contoso", "pune", "age"]), ("2026-04-30", nil, ["move", "email", "contoso", "pune", "age"]),
            ("2026-05-01", nil, ["move", "email", "contoso", "delhi", "age"]), ("2026-06-30", nil, ["move", "email", "contoso", "delhi", "age"]),
            ("2026-07-01", nil, ["move", "email", "contoso", "du", "age"]), ("2026-08-31", nil, ["move", "email", "contoso", "du", "age"]),
            ("2026-09-01", nil, ["move", "email", "du", "age"]),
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
        await expectError(.notFound) { try await m.change(999_999, to: "Nothing", source: "chat", by: .agent, on: "2025-06-01") }
        await expectError(.badDay) { _ = try await m.trueOn("2026-02-30") }
    }

    // MARK: - Out of the money records' change log

    func testMemoryStaysOutOfTheChangeLog() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        XCTAssertTrue(Set(Schema.loggedTables).isDisjoint(with: MemorySchema.tables))
        let triggers = try await t.db.scalarInt(
            "select count(*) from pg_trigger where not tgisinternal and tgrelid = any(array['memories', 'memory_versions', 'memory_edits']::regclass[])")
        XCTAssertEqual(triggers, 0)

        let before = try await t.db.scalarInt("select count(*) from change_log")
        let id = saved(try await f.memory.remember(person: f.riya, kind: .plan, body: "Riya plans a trip to Goa", source: "chat", by: .agent, on: "2026-01-01"))
        try await f.memory.change(id, to: "Riya plans a trip to Kerala", source: "chat", by: .you, on: "2026-02-01")
        try await f.memory.correct(id, to: "Riya plans a trip to Kochi", on: "2026-02-01")
        try await f.memory.end(id, on: "2026-04-01", by: .agent)
        try await f.memory.forget(id)
        let after = try await t.db.scalarInt("select count(*) from change_log")
        XCTAssertEqual(before, after)
    }

    // MARK: - The real delete

    func testForgetLeavesNoTrace() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory
        let marker = "ZEBRAQUARTZ" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
        for day in 1...20 {
            _ = saved(try await m.remember(person: f.kavita, kind: .reminder, body: "Kavita's book club meets on day \(day)", source: "chat", by: .agent, on: "2026-01-01"))
        }
        let id = saved(try await m.remember(person: f.riya, kind: .plan, body: "Riya wants to visit \(marker) lake", source: "chat", by: .agent, on: "2026-01-01"))
        try await m.change(id, to: "Riya will visit \(marker) lake in May", source: "chat", by: .you, on: "2026-03-01")
        try await m.correct(id, to: "Riya will visit \(marker) lake in June", on: "2026-03-01")
        try await t.db.execute("analyze")
        try await t.db.execute("checkpoint")
        // First make sure the search can see it, so the test can't pass by not looking.
        let seenBefore = try filesHolding(marker, in: t.paths.database)
        XCTAssertFalse(seenBefore.isEmpty, "the marker should be in the data folder before forgetting")

        let dumps = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dumps) }
        let oldDump = dumps.appendingPathComponent("before.dump"), newDump = dumps.appendingPathComponent("after.dump")
        try t.server.dump(to: oldDump)

        try await m.forget(id)

        XCTAssertEqual(try filesHolding(marker, in: t.paths.database), [], "the data folder still holds it")
        XCTAssertEqual(try filesHolding(marker, in: t.paths.logs), [], "the logs hold it")
        try t.server.dump(to: newDump)
        XCTAssertFalse(try plainText(of: newDump).localizedCaseInsensitiveContains(marker), "a new backup holds it")
        XCTAssertTrue(try plainText(of: oldDump).contains(marker), "the old backup should still hold it")

        // The list of forgotten memories holds an id and a time, never words.
        let file = t.paths.root.appendingPathComponent("forgotten-memories.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        for word in [marker, "Riya", "lake", "June"] { XCTAssertFalse(text.localizedCaseInsensitiveContains(word)) }
        let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        XCTAssertEqual(json?["cleanup_pending"] as? Bool, false)
        let entries = json?["forgotten"] as? [[String: Any]]
        XCTAssertEqual(entries?.count, 1)
        XCTAssertEqual(entries?.first.map { Set($0.keys) }, ["id", "created_at"])
        XCTAssertEqual(entries?.first?["id"] as? Int, id)

        let left = try await m.history(id)
        XCTAssertEqual(left.versions, [])
        XCTAssertEqual(left.edits, [])
        let others = try await m.current(on: "2026-06-01")
        XCTAssertEqual(others.count, 20)
        await expectError(.notFound) { try await m.forget(id) }
    }

    /// ANALYZE leaves an emptied table's old statistics in place, and those can quote a common wording.
    func testForgettingTheLastMemoriesLeavesNoStatistics() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let marker = "PELICANOPAL" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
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
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory
        let marker = "QUOKKAMARBLE" + String((0..<8).map { _ in "ABCDEFGHJKLMNPQRSTUVWXYZ".randomElement()! })
        let keep = saved(try await m.remember(person: f.arjun, kind: .fact, body: "Arjun's car is blue", source: "chat", by: .agent, on: "2026-01-01"))
        let id = saved(try await m.remember(person: f.arjun, kind: .plan, body: "Arjun is planning a surprise at \(marker)", source: "chat", by: .agent, on: "2026-01-01"))

        let dumps = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: dumps) }
        let backup = dumps.appendingPathComponent("backup.dump")
        try t.server.dump(to: backup)
        try await m.forget(id)
        try t.server.restore(from: backup)
        let back = try await t.db.scalarInt("select count(*) from memories where id = $1", [.int(id)])
        XCTAssertEqual(back, 1, "the old backup brings it back until it is deleted again")

        // What the app runs after a restore (Engine.restore) and at every start.
        let again = await MemorySchema.start(t.db, paths: t.paths)
        XCTAssertNotNil(again)
        let gone = try await t.db.scalarInt("select count(*) from memories where id = $1", [.int(id)])
        XCTAssertEqual(gone, 0)
        let kept = try await m.history(keep)
        XCTAssertEqual(kept.versions.map(\.body), ["Arjun's car is blue"])
        XCTAssertEqual(try filesHolding(marker, in: t.paths.database), [])
        XCTAssertEqual(try filesHolding(marker, in: t.paths.logs), [])
    }

    // MARK: - Edits

    func testEditsKeepHistoryAndTheAgentRespectsYourWording() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory

        // Harsh changing a memory keeps the old version.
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
        XCTAssertEqual(found.map(\.memoryId), [yoga])
        let near = try await m.search("Tuesday yoga", on: "2026-06-01")
        XCTAssertEqual(near.first?.memoryId, yoga)
        let old = try await m.search("SIP 5th", on: "2026-01-15")
        XCTAssertEqual(old.map(\.body), ["Riya likes her SIP on the 5th"])
        let everything = try await m.search("SIP", on: "2026-06-01", allVersions: true)
        XCTAssertEqual(everything.count, 3)
    }

    // MARK: - No money amounts

    func testAmountGuard() async throws {
        let refused = [
            "Arjun's SIP is ₹5000 a month", "Kavita keeps Rs. 20000 in the locker", "Riya's rent is Rs 15000",
            "The car loan EMI is INR 12000", "Arjun owes $300 to a friend", "The US fund is worth USD 4000",
            "Kavita gave 500 rupees to the temple", "Riya spent 40 dollars on books", "Gold bought for 2 lakh",
            "The flat cost 1.2 crore", "Arjun's bonus was 3 lacs", "The plot is valued at 90 cr",
            "Riya earns 80k a month", "Kavita's FD is 10 L", "The sofa cost 45 thousand",
            "The house is worth 1 million", "The fund manages 2 billion", "Arjun's FD is 1,00,000",
            "Riya has 100,000 in savings", "The insurance cover is 5000000 INR", "The plan costs 999/- per year",
            "Kavita paid 2500₹ for the repair", "Arjun lent 50$ to Riya", "Riya's laptop was 85,000",
            "The cook's salary is 12,000", "Rent goes up to rs.18000 in May", "Kavita's pension is 25k",
            "The car will cost 7 lakhs", "Arjun wants to save 2 crores by 2035", "The policy premium is Rs 1,25,000 a year",
        ]
        let allowed = [
            "Mother is 62", "Kavita turns 63 on 15 March", "Riya's PPF matures in 2031",
            "Arjun has 2 years left on his car loan", "3 people live in the Gurugram flat", "The SIP date is the 5th of every month",
            "Riya prefers email statements", "Kavita's policy renews every 12 months", "Arjun plans to retire at 58",
            "The flat is on the 4th floor", "Riya wants a 2BHK flat in Pune", "Arjun's car insurance renews in March 2027",
            "Kavita has 2 grandchildren", "The family has 4 bank accounts", "Riya's masters takes 2 years from 2026",
            "Arjun runs 10 kms on Sundays", "Kavita takes 2 tablets a day", "The FD rate is 7.1%",
            "Arjun's loan ends on 31/03/2030", "Riya was born in 1998", "The locker is at branch 12",
            "Kavita visits the doctor every 3 months", "Arjun holds 50 units of the index fund", "The family car is 6 years old",
            "Riya's flat number is 1203", "Kavita prefers calls after 6 pm", "Review the portfolio on 1 April every year",
            "Arjun owns 2 plots of land", "Riya's lease ends in 11 months", "Kavita's pension starts at age 60",
        ]
        XCTAssertEqual(refused.count, 30)
        XCTAssertEqual(allowed.count, 30)
        for s in refused { XCTAssertTrue(AmountGuard.holdsAmount(s), "should refuse: \(s)") }
        for s in allowed { XCTAssertFalse(AmountGuard.holdsAmount(s), "should allow: \(s)") }

        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory
        await expectError(.holdsAmount) { _ = try await m.remember(person: f.arjun, kind: .fact, body: refused[0], source: "chat", by: .agent, on: "2026-01-01") }
        let id = saved(try await m.remember(person: f.arjun, kind: .fact, body: allowed[0], source: "chat", by: .agent, on: "2026-01-01"))
        await expectError(.holdsAmount) { try await m.change(id, to: refused[1], source: "chat", by: .agent, on: "2026-02-01") }
        await expectError(.holdsAmount) { try await m.correct(id, to: refused[2], on: "2026-02-01") }
        await expectError(.empty) { try await m.correct(id, to: "   ", on: "2026-02-01") }
        await expectError(.tooLong) { try await m.correct(id, to: String(repeating: "a", count: 401), on: "2026-02-01") }
        let count = try await t.db.scalarInt("select count(*) from memory_versions")
        XCTAssertEqual(count, 1)
        let body = try await t.db.scalarText("select body from memory_versions")
        XCTAssertEqual(body, allowed[0])
    }

    // MARK: - Only on PostgreSQL 18, and never in the way of starting

    func testGateAndStartup() async throws {
        XCTAssertFalse(MemorySchema.isSupported(serverVersionNum: 170000))
        XCTAssertFalse(MemorySchema.isSupported(serverVersionNum: 179999))
        XCTAssertTrue(MemorySchema.isSupported(serverVersionNum: 180000))

        let t = try TestDatabase()
        defer { t.close() }
        try await Schema.migrate(t.db)
        let off = await MemorySchema.start(t.db, paths: t.paths, serverVersionNum: 170000)
        XCTAssertNil(off)
        let tables = try await t.db.scalarInt("select count(*) from pg_class where relname = 'memories'")
        XCTAssertEqual(tables, 0)

        // On 18 it turns WAL reuse off with a reload, no restart.
        try await t.db.execute("alter system set wal_recycle = on")
        try await t.db.execute("select pg_reload_conf()")
        let on = await MemorySchema.start(t.db, paths: t.paths)
        XCTAssertNotNil(on)
        var setting: String?
        for _ in 0..<30 {
            setting = try await t.db.scalarText("select setting || ' ' || pending_restart || ' ' || context from pg_settings where name = 'wal_recycle'")
            if setting?.hasPrefix("off") == true { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(setting, "off false superuser")

        // A data folder whose memory tables can't be made still starts, without memory.
        let broken = AppPaths(root: URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: broken.root) }
        let server = PostgresServer(paths: broken)
        try server.start()
        let raw = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
        try await raw.execute("create table memories (id text)")
        await raw.close()
        server.stop()
        let engine = Engine(paths: broken, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        XCTAssertFalse(engine.memoryAvailable)
        let people = try await engine.db.scalarInt("select count(*) from people")
        XCTAssertEqual(people, 0)
        await engine.stop()

        let fresh = AppPaths(root: URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: fresh.root) }
        let working = Engine(paths: fresh, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await working.start()
        XCTAssertTrue(working.memoryAvailable)
        await working.stop()
    }

    // MARK: - Speed

    func testSpeedWithTenThousandMemories() async throws {
        let t = try TestDatabase()
        defer { t.close() }
        let f = try await family(t)
        let m = f.memory
        try await t.db.execute("insert into memories select from generate_series(1, 10000)")
        try await t.db.execute("""
            insert into memory_versions (memory_id, valid_during, person_id, kind, body, source, changed_by)
            select id, daterange(date '2025-01-01' + (id % 300)::int, null),
                   case id % 4 when 0 then null when 1 then $1 when 2 then $2 else $3 end,
                   (array['fact', 'preference', 'plan', 'decision', 'event', 'reminder'])[1 + id % 6],
                   'Made-up note number ' || id || ' about ' || (array['the flat', 'the car', 'school', 'travel', 'health'])[1 + id % 5],
                   'test', 'agent'
            from memories
            """, [.int(f.arjun), .int(f.kavita), .int(f.riya)])
        try await t.db.execute("insert into memory_edits (memory_id, who, action, after) select memory_id, 'agent', 'remember', jsonb_build_object('body', body) from memory_versions")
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
        print(String(format: "Memory speed with 10,000 memories: current() %.0f ms (first call %.0f ms), forget() %.0f ms",
                     currentTime * 1000, firstTime * 1000, forgetTime * 1000))
        XCTAssertLessThan(currentTime, 0.1)
        XCTAssertLessThan(forgetTime, 3)
        let left = try await t.db.scalarInt("select count(*) from memories")
        XCTAssertEqual(left, 9999)
    }

    // MARK: - Helpers

    /// Files under `folder` holding `marker` in any letter case.
    func filesHolding(_ marker: String, in folder: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/grep")
        p.arguments = ["-r", "-i", "-l", "-a", "-F", "--", marker, folder.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let files = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
        if p.terminationStatus > 1 && files.isEmpty { XCTFail("the search of \(folder.path) failed") }
        return files
    }

    /// A dump as plain SQL text.
    func plainText(of dump: URL) throws -> String {
        let p = Process()
        p.executableURL = PostgresServer.binDirectory()!.appendingPathComponent("pg_restore")
        p.arguments = ["-f", "-", dump.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }

    func scratchFolder() throws -> URL {
        let url = URL(fileURLWithPath: "/tmp/tspt-dumps-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }
}
