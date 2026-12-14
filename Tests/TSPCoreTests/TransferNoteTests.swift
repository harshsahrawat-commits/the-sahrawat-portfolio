import XCTest
@testable import TSPCore

/// Harsh's short note on money moved between family members (Harsh, 13 December 2026: "I also want an option in TSP where
/// I could write a brief or a short description about any money that is transferred among family members"). Made-up
/// people, banks and amounts only.
final class TransferNoteTests: XCTestCase {
    /// Check 8 (sent with the plan, 13 December 2026): Harsh writes a short note on a family transfer. It shows on the row,
    /// is one change in History that Undo takes back, and can be changed or taken away. A note goes only on money moved
    /// between family members, stays short, and stays on the Mac: the assistant's answer about the row leaves it out.
    func testHarshWritesANoteOnAFamilyTransferAndUndoTakesItAway() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        let mother = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up")
        let mine = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "number": "000011112222",
                                                    "person_id": .from(me)], label: "made up")
        try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "number": "000033334444",
                                         "person_id": .from(mother)], label: "made up")
        for (n, (words, amount, direction)) in [("NEFT CR/MADE UP BANK/MEERA TESTKU/household", 10000.0, "in"),
                                                 ("UPI/MADE UP SHOP/okaxis", 300.0, "out")].enumerated() {
            let sorted = Categorizer(rules: []).categorize(description: words, direction: direction)
            try await store.add("transactions", ["account_id": .from(mine), "date": "2026-12-05", "description": .string(words),
                                                 "amount": .number(amount), "direction": .string(direction),
                                                 "category": .string(sorted.category), "category_by": .string(sorted.by),
                                                 "dedup_key": .string("n\(n)")], label: "made up")
        }
        try await engine.markTransfers()
        func row(_ words: String) async throws -> BankTransaction {
            let rows = try await store.transactions(person: nil)
            return try XCTUnwrap(rows.first { $0.description == words })
        }
        let transfer = try await row("NEFT CR/MADE UP BANK/MEERA TESTKU/household")
        XCTAssertTrue(transfer.isTransfer, "money from the made-up mother is a family transfer")
        XCTAssertNil(transfer.note, "a new row has no note")

        // Harsh writes a note: saved without the spaces around it, as one change in History.
        try await store.setTransferNote(transfer.id, note: "  Made up: rent for December  ")
        let first = try await row(transfer.description).note
        XCTAssertEqual(first, "Made up: rent for December")
        var history = try await store.batches()
        XCTAssertEqual(history.first?.label, "Note on a family transfer")

        // The same note again is no change at all.
        let lines = history.count
        try await store.setTransferNote(transfer.id, note: "Made up: rent for December")
        history = try await store.batches()
        XCTAssertEqual(history.count, lines, "saving the same note again adds nothing to History")

        // He changes it, and Undo puts the first note back.
        try await store.setTransferNote(transfer.id, note: "Made up: rent and groceries")
        let changed = try await row(transfer.description).note
        XCTAssertEqual(changed, "Made up: rent and groceries")
        history = try await store.batches()
        _ = try await store.undo(batch: try XCTUnwrap(history.first).id)
        let back = try await row(transfer.description).note
        XCTAssertEqual(back, "Made up: rent for December")

        // An empty note takes it away, named so in History, and Undo brings it back.
        try await store.setTransferNote(transfer.id, note: "   ")
        let gone = try await row(transfer.description).note
        XCTAssertNil(gone)
        history = try await store.batches()
        XCTAssertEqual(history.first?.label, "Removed a note on a family transfer")
        _ = try await store.undo(batch: try XCTUnwrap(history.first).id)
        let again = try await row(transfer.description).note
        XCTAssertEqual(again, "Made up: rent for December")

        // A note stays short: one letter over the limit is refused and nothing changes.
        do {
            try await store.setTransferNote(transfer.id, note: String(repeating: "a", count: Store.noteLimit + 1))
            XCTFail("a note over the limit should be refused")
        } catch let error as Store.NoteError {
            XCTAssertEqual(error, .tooLong)
        }
        let kept = try await row(transfer.description).note
        XCTAssertEqual(kept, "Made up: rent for December")

        // A note goes only on money moved between family members: not on a shop payment.
        let shop = try await row("UPI/MADE UP SHOP/okaxis")
        XCTAssertFalse(shop.isTransfer)
        do {
            try await store.setTransferNote(shop.id, note: "Made up note")
            XCTFail("a note on a shop payment should be refused")
        } catch let error as Store.NoteError {
            XCTAssertEqual(error, .notATransfer)
        }
        let none = try await row(shop.description).note
        XCTAssertNil(none)

        // The note stays on the Mac: the assistant's answer names the row but not Harsh's note.
        let answer = await ToolRunner(tools: ReadTools.all).run("find_transactions", input: ["words": "household"],
                                                               context: AgentContext(engine: engine))
        XCTAssertFalse(answer.isError, answer.content)
        XCTAssertTrue(answer.content.contains("MEERA TESTKU"), "the row is in the answer")
        XCTAssertFalse(answer.content.contains("rent for December"), "Harsh's note is not")
    }

    /// A row shown as "Transferred money between family members" takes a note even when the app didn't mark it a transfer
    /// itself, such as one Harsh filed under Transfer by an older remembered place: the note follows what the row shows.
    func testARowFiledAsTransferTakesANote() async throws {
        let base = try TestDatabase()
        defer { base.close() }
        try await Schema.migrate(base.db)
        let store = Store(db: base.db)
        let me = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        let account = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "person_id": .from(me)], label: "made up")
        let row = try await store.add("transactions", ["account_id": .from(account), "date": "2026-12-05", "description": "MADE UP PLACE",
                                                       "amount": 500, "direction": "out", "category": "Transfer", "category_by": "you",
                                                       "is_transfer": false, "dedup_key": "f1"], label: "made up")
        try await store.setTransferNote(row, note: "Made up: pocket money")
        let saved = try await base.db.scalarText("select note from transactions where id = $1", [.int(row)])
        XCTAssertEqual(saved, "Made up: pocket money")
    }

    /// A note is never stuck: once a row with a note stops counting as a family transfer (say Harsh files it under
    /// Groceries), the note can still be changed and taken away, each one change in History. A note of exactly the
    /// longest length is kept.
    func testANoteCanStillBeChangedAfterItsRowStopsBeingATransfer() async throws {
        let base = try TestDatabase()
        defer { base.close() }
        try await Schema.migrate(base.db)
        let store = Store(db: base.db)
        let me = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        let account = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "person_id": .from(me)], label: "made up")
        let row = try await store.add("transactions", ["account_id": .from(account), "date": "2026-12-05", "description": "NEFT CR/MEERA TESTKU",
                                                       "amount": 500, "direction": "in", "category": "Transfer", "category_by": "auto",
                                                       "is_transfer": true, "dedup_key": "s1"], label: "made up")
        let longest = String(repeating: "a", count: Store.noteLimit)
        try await store.setTransferNote(row, note: longest)
        let kept = try await base.db.scalarText("select note from transactions where id = $1", [.int(row)])
        XCTAssertEqual(kept, longest, "a note of exactly \(Store.noteLimit) letters is kept")

        try await store.edit("transactions", id: row, ["category": "Salary", "is_transfer": false], label: "Category: Salary")
        try await store.setTransferNote(row, note: "Made up: it was pay after all")
        let changed = try await base.db.scalarText("select note from transactions where id = $1", [.int(row)])
        XCTAssertEqual(changed, "Made up: it was pay after all", "the note can still be changed")
        try await store.setTransferNote(row, note: "")
        let gone = try await base.db.scalarText("select note from transactions where id = $1", [.int(row)])
        XCTAssertNil(gone, "and taken away")
        let history = try await store.batches()
        XCTAssertEqual(Array(history.prefix(2).map(\.label)), ["Removed a note on a family transfer", "Note on a family transfer"],
                       "each one change in History")
    }

    /// A fixed deposit opened or matured counts as the family's own money moving, but not between family members, so it
    /// takes no note (the fixed deposit label, Harsh, 14 December 2026).
    func testAFixedDepositRowTakesNoNote() async throws {
        let base = try TestDatabase()
        defer { base.close() }
        try await Schema.migrate(base.db)
        let store = Store(db: base.db)
        let me = try await store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "made up")
        let account = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "person_id": .from(me)], label: "made up")
        let row = try await store.add("transactions", ["account_id": .from(account), "date": "2026-12-05", "description": "TRF TO FD MADE UP",
                                                       "amount": 500, "direction": "out", "category": "Fixed deposit", "category_by": "auto",
                                                       "is_transfer": true, "dedup_key": "d1"], label: "made up")
        do {
            try await store.setTransferNote(row, note: "Made up note")
            XCTFail("a fixed deposit row should take no note")
        } catch let error as Store.NoteError {
            XCTAssertEqual(error, .notATransfer)
        }
    }
}
