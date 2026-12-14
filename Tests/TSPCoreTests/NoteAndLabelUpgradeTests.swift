import XCTest
@testable import TSPCore

/// The upgrade that gives bank rows a note and a label, and adds label rules (Harsh, 13 December 2026: "I also want an
/// option in TSP where I could write a brief or a short description about any money that is transferred among family
/// members"; 14 December 2026: "we should have the option to attach certain labels to certain recurring money movement or
/// even a one-time movement"). The screens that use them come in their own pull requests. Made-up people, banks and amounts
/// only.
final class NoteAndLabelUpgradeTests: XCTestCase {
    var root: URL!
    var server: PostgresServer!
    var db: DB!

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspn-\(UUID().uuidString.prefix(6))", isDirectory: true)
        server = PostgresServer(paths: AppPaths(root: root))
        try server.start()
        db = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Builds a version 6 database, as the installed app has it today, with one statement read. Returns the first bank
    /// row, the reading's change and the person.
    private func version6WithOneReading() async throws -> (row: Int, reading: Int, person: Int) {
        try await db.execute("create table if not exists meta (key text primary key, value text not null)")
        for (index, sql) in Schema.migrations.prefix(6).enumerated() {
            try await db.transaction { tx in
                for statement in Schema.splitStatements(sql) { try await tx.execute(statement) }
                try await Schema.addMissingTriggers(tx)
                try await tx.execute("insert into meta(key, value) values ('schema_version', $1) on conflict (key) do update set value = excluded.value",
                                     [.text(String(index + 1))])
            }
        }
        let ((row, person), reading) = try await db.batch("Read made-up statement", source: "upload") { tx in
            let person = try await tx.insert("people", ["name": "Made Up One", "label": "Me", "sort": 0])
            let account = try await tx.insert("accounts", ["kind": "bank", "institution": "Made Up Bank", "person_id": .from(person)])
            let row = try await tx.insert("transactions", ["account_id": .from(account), "date": "2026-11-05", "description": "NEFT TO MADE UP TWO",
                                                           "amount": 5000, "direction": "out", "dedup_key": "old-1"])
            try await tx.insert("transactions", ["account_id": .from(account), "date": "2026-11-06", "description": "UPI/MADE UP SHOP",
                                                 "amount": 300, "direction": "out", "dedup_key": "old-2"])
            return (row, person)
        }
        return (row, reading, person)
    }

    /// An edit made before the upgrade, such as a category change, still undoes after the row gets a note or a label, and
    /// the note and label stay: the edit never touched them.
    func testAnEditFromBeforeTheUpgradeStillUndoesAndKeepsTheNote() async throws {
        let (row, _, _) = try await version6WithOneReading()
        let (_, edit) = try await db.batch("Category: made up groceries", source: "manual") { tx in
            try await tx.update("transactions", id: row, ["category": "Groceries"])
        }
        try await Schema.migrate(db)
        let store = Store(db: db)
        try await store.edit("transactions", id: row, ["note": "Made up note", "label": "Made up label"], label: "Note and label")

        _ = try await store.undo(batch: edit)
        let category = try await db.scalarText("select category from transactions where id = $1", [.int(row)])
        XCTAssertNil(category, "the old category change is undone")
        let note = try await db.scalarText("select note from transactions where id = $1", [.int(row)])
        let label = try await db.scalarText("select label from transactions where id = $1", [.int(row)])
        XCTAssertEqual(note, "Made up note", "the note stays")
        XCTAssertEqual(label, "Made up label", "the label stays")
    }

    /// A version 6 database upgrades to the newest version: every bank row is kept with an empty note and label, the
    /// reading from before the upgrade can still be undone, and a note or a label written later on one of its rows holds
    /// that undo, naming the change, until that change is undone first.
    func testAVersion6DatabaseUpgradesAndAnOldReadingStillUndoes() async throws {
        let (row, reading, _) = try await version6WithOneReading()

        try await Schema.migrate(db)
        let version = try await db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(version, String(Schema.migrations.count), "upgraded to the newest version")
        let empty = try await db.scalarInt("select count(*)::int from transactions where note is null and label is null")
        XCTAssertEqual(empty, 2, "every row is kept, with an empty note and label")

        let store = Store(db: db)
        for (column, words, change) in [("note", "Made up note: rent for December", "Note on a family transfer"),
                                        ("label", "Made up salary", "Label: Made up salary")] {
            // A note or a label on one of the old rows is one change in History.
            try await store.edit("transactions", id: row, [column: .string(words)], label: change)
            let saved = try await db.scalarText("select \(column) from transactions where id = $1", [.int(row)])
            XCTAssertEqual(saved, words)

            // Undoing the old reading now would throw it away, so it is held, naming the change.
            do {
                _ = try await store.undo(batch: reading)
                XCTFail("undoing the reading should wait for the \(column)")
            } catch Store.UndoError.blocked(let label) {
                XCTAssertEqual(label, change)
            }

            // Undo puts it back to empty.
            let batches = try await store.batches()
            let made = try XCTUnwrap(batches.first { $0.label == change })
            _ = try await store.undo(batch: made.id)
            let cleared = try await db.scalarText("select \(column) from transactions where id = $1", [.int(row)])
            XCTAssertNil(cleared)
        }

        // Then the old reading undoes, taking its rows out.
        _ = try await store.undo(batch: reading)
        let left = try await db.scalarInt("select count(*)::int from transactions")
        XCTAssertEqual(left, 0, "the reading from before the upgrade still undoes")

        try await Schema.migrate(db)   // running again changes nothing
        let again = try await db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(again, String(Schema.migrations.count))
    }

    private func refused(_ body: () async throws -> Void) async -> Bool {
        do { try await body(); return false } catch { return true }
    }

    /// A label rule is a record like any other: adding one shows in History and Undo takes it back. Each rule names its
    /// place, direction and person, so no two rules fit the same row: the same place and direction can carry one label for
    /// one person and another for another person, never two for the same person, and a rule without a person or a
    /// direction, or with no place, is refused.
    func testALabelRuleIsUndoneAndKeptOnePerPersonPlaceAndDirection() async throws {
        let (_, _, one) = try await version6WithOneReading()
        try await Schema.migrate(db)
        let store = Store(db: db)
        let two = try await store.add("people", ["name": "Made Up Two", "label": "Two", "sort": 1], label: "Add a made-up person")

        _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": .from(one), "label": "Made up salary"],
                                label: "Label: Made up salary")
        _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": .from(two), "label": "Made up pay"],
                                label: "Label: Made up pay")
        let rules = try await db.scalarInt("select count(*)::int from label_rules")
        XCTAssertEqual(rules, 2, "one rule each for two people")

        let same = await refused { _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": .from(one), "label": "Another"], label: "x") }
        XCTAssertTrue(same, "a second label for the same person, place and direction is refused")
        let noDirection = await refused { _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": nil, "person_id": .from(one), "label": "Another"], label: "x") }
        XCTAssertTrue(noDirection, "a rule for both directions would overlap the one for money in, so it is refused")
        let noPerson = await refused { _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": nil, "label": "Another"], label: "x") }
        XCTAssertTrue(noPerson, "a rule for nobody in particular would overlap each person's, so it is refused")
        let noPlace = await refused { _ = try await store.add("label_rules", ["pattern": " ", "direction": "in", "person_id": .from(one), "label": "Another"], label: "x") }
        let tabPlace = await refused { _ = try await store.add("label_rules", ["pattern": "\t\u{00A0}", "direction": "in", "person_id": .from(one), "label": "Another"], label: "x") }
        XCTAssertTrue(tabPlace, "a place of only a tab and a no-break space is no place either")
        XCTAssertTrue(noPlace, "a rule with no place would fit every row whose place can't be told, so it is refused")

        let batches = try await store.batches()
        let made = try XCTUnwrap(batches.first { $0.label == "Label: Made up salary" })
        _ = try await store.undo(batch: made.id)
        let leftAfterUndo = try await db.scalarText("select string_agg(label, ',') from label_rules")
        XCTAssertEqual(leftAfterUndo, "Made up pay", "Undo takes the rule back and leaves the other person's")
    }

    /// Undo never loses a label rule quietly, and says plainly what is in the way: taking out a person waits until the
    /// person's labels are removed, bringing back a removed rule waits when a later one covers the same place and person,
    /// and bringing back a rule for a person who has since been taken out waits until that is undone.
    func testUndoNamesALabelRuleInTheWay() async throws {
        _ = try await version6WithOneReading()
        try await Schema.migrate(db)
        let store = Store(db: db)
        let two = try await store.add("people", ["name": "Made Up Two", "label": "Two", "sort": 1], label: "Add a made-up person")
        let first = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": .from(two), "label": "Made up pay"],
                                        label: "Label: Made up pay")
        let batches = try await store.batches()
        let added = try XCTUnwrap(batches.first { $0.label == "Add a made-up person" })
        do {
            _ = try await store.undo(batch: added.id)
            XCTFail("taking the person out should wait for the person's label rule")
        } catch let error as Store.UndoError {
            XCTAssertEqual(error.errorDescription, "This person has labels that repeat on later rows. Remove those labels first, then undo.")
        }
        let still = try await db.scalarInt("select count(*)::int from label_rules where person_id = $1", [.int(two)])
        XCTAssertEqual(still, 1, "the rule is kept")

        try await store.remove("label_rules", id: first, label: "Label removed")
        _ = try await store.add("label_rules", ["pattern": "MADE UP EMPLOYER", "direction": "in", "person_id": .from(two), "label": "Made up bonus"],
                                label: "Label: Made up bonus")
        let later = try await store.batches()
        let removal = try XCTUnwrap(later.first { $0.label == "Label removed" })
        do {
            _ = try await store.undo(batch: removal.id)
            XCTFail("bringing the old rule back should wait for the later one")
        } catch let error as Store.UndoError {
            XCTAssertEqual(error.errorDescription, "A later label now covers the same place and person. Remove that label first, then undo.")
        }
        let kept = try await db.scalarText("select string_agg(label, ',') from label_rules")
        XCTAssertEqual(kept, "Made up bonus", "the later rule is kept")

        // A rule removed, then its person taken out: bringing the rule back waits for the person, and says so.
        let three = try await store.add("people", ["name": "Made Up Three", "label": "Three", "sort": 2], label: "Add made-up person three")
        let rule = try await store.add("label_rules", ["pattern": "MADE UP SHOP", "direction": "out", "person_id": .from(three), "label": "Made up treat"],
                                       label: "Label: Made up treat")
        try await store.remove("label_rules", id: rule, label: "Label removed for three")
        let now = try await store.batches()
        _ = try await store.undo(batch: try XCTUnwrap(now.first { $0.label == "Add made-up person three" }).id)
        do {
            _ = try await store.undo(batch: try XCTUnwrap(now.first { $0.label == "Label removed for three" }).id)
            XCTFail("bringing back a rule for a person who was taken out should wait")
        } catch let error as Store.UndoError {
            XCTAssertEqual(error.errorDescription, "This label was for a person who has since been taken out. Undo taking them out first, then undo this.")
        }
        let none = try await db.scalarInt("select count(*)::int from label_rules where pattern = 'MADE UP SHOP'")
        XCTAssertEqual(none, 0, "nothing came back half-way")
    }

    /// A label may not be blank, on a row or on a rule. The screen keeps it to 40 letters; the database only refuses one
    /// far longer, because it counts a Hindi letter or an emoji as several. An empty label is no label at all (null).
    func testALabelIsNeverBlank() async throws {
        let (row, _, one) = try await version6WithOneReading()
        try await Schema.migrate(db)
        let store = Store(db: db)

        let hindi = String(repeating: "\u{0930}\u{093F}", count: 40)   // 40 letters that are 80 code points
        try await store.edit("transactions", id: row, ["label": .string(hindi)], label: "Label: Hindi")
        let saved = try await db.scalarText("select label from transactions where id = $1", [.int(row)])
        XCTAssertEqual(saved, hindi)

        for bad in ["", "   ", "\t", "\n \r", "\u{00A0}", String(repeating: "a", count: 201)] {
            let rowRefused = await refused { try await store.edit("transactions", id: row, ["label": .string(bad)], label: "Label: bad") }
            XCTAssertTrue(rowRefused, "a row's label of \(bad.count) letters is refused")
            let ruleRefused = await refused {
                _ = try await store.add("label_rules", ["pattern": "MADE UP SHOP", "direction": "out", "person_id": .from(one), "label": .string(bad)], label: "Label: bad")
            }
            XCTAssertTrue(ruleRefused, "a rule's label of \(bad.count) letters is refused")
        }
        let kept = try await db.scalarText("select label from transactions where id = $1", [.int(row)])
        XCTAssertEqual(kept, hindi, "a refused label changes nothing")
        try await store.edit("transactions", id: row, ["label": nil], label: "Label removed")
        let cleared = try await db.scalarText("select label from transactions where id = $1", [.int(row)])
        XCTAssertNil(cleared, "an empty label is saved as no label")
    }
}
