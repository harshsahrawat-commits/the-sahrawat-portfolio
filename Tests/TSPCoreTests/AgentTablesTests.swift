import XCTest
import PostgresNIO
@testable import TSPCore

/// The assistant's tables (AI agent build step 1). Made-up records only.
final class AgentTablesTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    /// The watchlist is a record like any other: each change is one batch in the change history, and Undo puts it back.
    func testWatchlistChangesAreLoggedAndUndone() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        let id = try await store.add("watchlist", ["kind": "share", "name": "Example Share", "code": "EXMPL.NS",
                                                   "person_id": .number(Double(me)), "target_price": 1450.5], label: "Add watchlist item")
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Flat near work", "locality": "Sector 150", "city": "Noida"], label: "made up")
        var list = try await store.watchlist(person: nil)
        XCTAssertEqual(list.count, 2)
        let v1 = try await store.watchlist(person: me).map(\.name)
        XCTAssertEqual(v1, ["Flat near work", "Example Share"], "the family\'s item shows for Me too")
        XCTAssertEqual(list.first { $0.id == id }?.targetPrice, 1450.5)
        XCTAssertTrue(list.allSatisfy(\.active))

        try await store.edit("watchlist", id: id, ["active": false, "bought_on": "2026-11-15"], label: "Mark bought")
        list = try await store.watchlist(person: nil)
        XCTAssertEqual(list.last?.id, id, "bought ones come after the ones still watched")
        XCTAssertEqual(list.last?.boughtOn, "2026-11-15")

        let lastBatches = try await store.batches(limit: 1)
        let batch = try XCTUnwrap(lastBatches.first)
        XCTAssertEqual(batch.label, "Mark bought")
        _ = try await store.undo(batch: batch.id)
        list = try await store.watchlist(person: nil)
        XCTAssertTrue(list.first { $0.id == id }?.active == true, "Undo puts the item back on the list")
        XCTAssertNil(list.first { $0.id == id }?.boughtOn)
        await engine.stop()
    }

    func testWatchlistTakesOnlyKnownKinds() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        do {
            _ = try await engine.store.add("watchlist", ["kind": "crypto", "name": "Made up"], label: "made up")
            XCTFail("an unknown kind is refused")
        } catch {}
        await engine.stop()
    }

    /// A chat only grows: a saved message can't be changed. Deleting a chat removes its messages for good (Harsh,
    /// 2026-11-15), while a change the assistant made stays in the history, its link to the chat cleared.
    func testChatsOnlyGrowAndDeleteForGood() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let db = engine.db!
        let chat = try await db.transaction { tx in try await tx.insert("chats", ["title": "Made up chat"]) }
        let msg = try await db.transaction { tx in
            try await tx.insert("chat_messages", ["chat_id": .number(Double(chat)), "seq": 1, "role": "user",
                                                  "content": .array([["type": "text", "text": "made up"]])])
        }
        do {
            try await db.execute("update chat_messages set content = '[]'::jsonb where id = $1", [.int(msg)])
            XCTFail("a saved message can't be changed")
        } catch {}
        do {
            try await db.execute("insert into chat_messages(chat_id, seq, role, content) values ($1, 2, 'robot', '[]'::jsonb)", [.int(chat)])
            XCTFail("only user, assistant and system messages")
        } catch {}
        do {
            try await db.execute("delete from chat_messages where id = $1", [.int(msg)])
            XCTFail("a message goes only with its whole chat")
        } catch {}

        let (batch, _) = try await db.batch("Made up change", source: "assistant") { tx in
            try await tx.insert("watchlist", ["kind": "fund", "name": "Example Fund"])
        }
        _ = batch
        let lastBatch = try await db.scalarInt("select max(id)::int from batches")
        let batchId = try XCTUnwrap(lastBatch)
        try await db.execute("insert into assistant_changes(batch_id, chat_id, message_id, reason) values ($1, $2, $3, 'you asked')",
                             [.int(batchId), .int(chat), .int(msg)])

        try await db.execute("insert into held_changes(chat_id, tool, input, ask) values ($1, 'delete_record', '{}'::jsonb, 'Delete it?')", [.int(chat)])
        try await db.execute("delete from chats where id = $1", [.int(chat)])
        let v2 = try await db.scalarInt("select count(*)::int from chat_messages where chat_id = $1", [.int(chat)])
        XCTAssertEqual(v2, 0)
        let heldLeft = try await db.scalarInt("select count(*)::int from held_changes")
        XCTAssertEqual(heldLeft, 0, "a held question goes with its chat")
        let v3 = try await db.scalarInt("select count(*)::int from assistant_changes where batch_id = $1 and chat_id is null and message_id is null",
                                        [.int(batchId)])
        XCTAssertEqual(v3, 1, "the change stays, with its reason, and its chat link is cleared")
        let v4 = try await db.scalarText("select reason from assistant_changes where batch_id = $1", [.int(batchId)])
        XCTAssertEqual(v4, "you asked")
        await engine.stop()
    }

    /// A database from before the assistant (version 4) upgrades to version 5 keeping its records and their undo.
    func testAVersion4DatabaseUpgradesKeepingData() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspt-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let server = PostgresServer(paths: AppPaths(root: root))
        try server.start()
        defer { server.stop(); try? FileManager.default.removeItem(at: root) }
        let db = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)

        // Version 4, as the installed app has it today.
        try await db.execute("create table if not exists meta (key text primary key, value text not null)")
        for (index, sql) in Schema.migrations.prefix(4).enumerated() {
            try await db.transaction { tx in
                for statement in Schema.splitStatements(sql) { try await tx.execute(statement) }
                try await Schema.addMissingTriggers(tx)
                try await tx.execute("insert into meta(key, value) values ('schema_version', $1) on conflict (key) do update set value = excluded.value",
                                     [.text(String(index + 1))])
            }
        }
        _ = try await db.batch("Add made up deposit", source: "manual") { tx in
            try await tx.insert("fixed_deposits", ["bank": "Test Bank", "principal": 1000, "maturity_date": "2027-01-01"])
        }
        let lastBatch = try await db.scalarInt("select max(id)::int from batches")
        let batchId = try XCTUnwrap(lastBatch)

        try await Schema.migrate(db)
        let v5 = try await db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(v5, String(Schema.migrations.count), "upgraded to the newest version")
        let v6 = try await db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(v6, 1)
        for table in ["watchlist", "chats", "chat_messages", "assistant_changes", "news_items", "daily_briefs", "ai_costs", "held_changes"] {
            let v7 = try await db.scalarInt("select count(*)::int from \(table)")
            XCTAssertNotNil(v7, table)
        }
        _ = try await db.batch("Undo", source: "undo") { tx in try await tx.scalarInt("select tsp_undo_batch($1)", [.int(batchId)]) }
        let v8 = try await db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual(v8, 0, "the old change still undoes")
        // The watchlist, added by version 5, gets its change-log trigger on the way up.
        _ = try await db.batch("Add made up item", source: "manual") { tx in try await tx.insert("watchlist", ["kind": "gold", "name": "Made up coin"]) }
        let logged = try await db.scalarInt("select count(*)::int from change_log where table_name = 'watchlist'")
        XCTAssertEqual(logged, 1)
        try await Schema.migrate(db)   // running again changes nothing
        let v9 = try await db.scalarText("select value from meta where key = 'schema_version'")
        XCTAssertEqual(v9, String(Schema.migrations.count))
    }

    /// A "Bought on" date means bought, whatever the switch says; an item for nobody in particular shows for each person;
    /// and the page's kinds are exactly the ones the database takes.
    func testWatchingBoughtAndFamilyItems() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let me = try await store.add("people", ["name": "Test Person", "label": "Me", "sort": 1], label: "made up")
        _ = try await store.add("watchlist", ["kind": "share", "name": "Bought but switch left on", "active": true, "bought_on": "2026-11-01"], label: "made up")
        _ = try await store.add("watchlist", ["kind": "fund", "name": "Family fund"], label: "made up")
        let list = try await store.watchlist(person: me)
        XCTAssertEqual(list.map(\.name), ["Family fund", "Bought but switch left on"], "the family's item shows for Me; still-watched first")
        XCTAssertTrue(list[0].isWatching)
        XCTAssertFalse(list[1].isWatching)
        for kind in WatchItem.kinds.map(\.key) {
            _ = try await store.add("watchlist", ["kind": .string(kind), "name": "Made up"], label: "made up")
        }
        await engine.stop()
    }

    /// A news item keeps its link when the item it's about is deleted, so Undo brings both back together.
    func testNewsLinksSurviveDeleteAndUndo() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        let item = try await store.add("watchlist", ["kind": "share", "name": "Example Share"], label: "made up")
        let news = try await store.db.transaction { tx in
            try await tx.insert("news_items", ["source": "nse", "url": "https://example.com/made-up", "title": "Made up news",
                                               "watchlist_id": .number(Double(item))])
        }
        try await store.remove("watchlist", id: item, label: "Remove item")
        let lastBatches = try await store.batches(limit: 1)
        _ = try await store.undo(batch: try XCTUnwrap(lastBatches.first).id)
        let link = try await store.db.scalarInt("select watchlist_id from news_items where id = $1", [.int(news)])
        XCTAssertEqual(link, item)
        let back = try await store.watchlist(person: nil)
        XCTAssertEqual(back.map(\.id), [item])
        await engine.stop()
    }
}
