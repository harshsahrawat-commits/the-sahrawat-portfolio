import XCTest
@testable import TSPCore

/// Issue 71: a watchlist edit can empty a field. An emptied code, reason, price to buy at or date bought used to be
/// skipped while the tool said "Changed". Made-up items only.
final class WatchlistClearTests: XCTestCase {
    func testAnEditCanEmptyAField() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let item = try await engine.store!.add("watchlist", ["kind": "share", "name": "Example Share", "code": "EXMPL.NS", "note": "Made up reason",
                                                             "target_price": 100, "bought_on": "2026-11-01"], label: "made up")
        let runner = ToolRunner(tools: ChangeTools.all)
        let r = await runner.run("change_watchlist", input: ["action": "edit", "id": .number(Double(item)), "code": .null, "why": "",
                                                             "buy_at": .null, "bought_on": .null, "city": "Made Up City", "reason": "x"],
                                 context: AgentContext(engine: engine, today: "2026-11-16"))
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        struct Row: Decodable { let code: String?; let note: String?; let targetPrice: Double?; let boughtOn: String?; let city: String? }
        let row = try await engine.db.row(Row.self, "select code, note, target_price::float8 as target_price, bought_on::text as bought_on, city from watchlist where id = $1",
                                          [.int(item)])
        XCTAssertNil(row?.code)
        XCTAssertNil(row?.note)
        XCTAssertNil(row?.targetPrice)
        XCTAssertNil(row?.boughtOn)
        XCTAssertEqual(row?.city, "Made Up City")

        // An add with an empty value just leaves it out.
        let added = await runner.run("change_watchlist", input: ["action": "add", "kind": "fund", "name": "Example Fund", "code": .null, "reason": "x"],
                                     context: AgentContext(engine: engine, today: "2026-11-16"))
        XCTAssertTrue(added.content.contains("\"changed\":true"), added.content)
        let addedCode = try await engine.db.scalarText("select coalesce(code, 'none') from watchlist where name = 'Example Fund'")
        XCTAssertEqual(addedCode, "none", "left out, not saved as empty text")

        // From the self-check: a name, kind or watching that can't be emptied is refused, and so is a misnamed field.
        for bad: JSONValue in [["action": "edit", "id": .number(Double(item)), "name": .null, "city": "Made Up City", "reason": "x"],
                               ["action": "edit", "id": .number(Double(item)), "kind": "", "reason": "x"],
                               ["action": "edit", "id": .number(Double(item)), "still_watching": .null, "reason": "x"],
                               ["action": "edit", "id": .number(Double(item)), "note": .null, "target_price": .null, "city": "Pune", "reason": "x"]] {
            let r = await runner.run("change_watchlist", input: bad, context: AgentContext(engine: engine, today: "2026-11-16"))
            XCTAssertTrue(r.isError, "\(bad): \(r.content)")
        }
        let city = try await engine.db.scalarText("select city from watchlist where id = $1", [.int(item)])
        XCTAssertEqual(city, "Made Up City", "nothing changed by a refused edit")

        // Past the limit, the question names what is emptied.
        let full = AgentContext(engine: engine, today: "2026-11-16", tally: ChangeTally())
        full.tally.add(10)
        let held = await runner.run("change_watchlist", input: ["action": "edit", "id": .number(Double(item)), "city": .null, "buy_at": .null,
                                                                "kind": "fund", "reason": "x"], context: full)
        let id = try XCTUnwrap(JSONValue.parse(held.content)?["held_id"]?.double.map(Int.init), held.content)
        let ask = try await engine.db.scalarText("select ask from held_changes where id = $1", [.int(id)]) ?? ""
        XCTAssertTrue(ask.contains(": kind to mutual fund, city removed, no price to buy at?"), ask)
        await engine.stop()
    }

    /// From the self-check: in the save tools, a value that is only a line break empties the field too, as the
    /// watchlist does, instead of being skipped while the tool says "Changed".
    func testALineBreakEmptiesASaveToolField() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let flat = try await engine.store!.add("properties", ["name": "Made Up Flat", "kind": "flat", "tenant": "Made Up Tenant"], label: "made up")
        let r = await ToolRunner(tools: SaveTools.all).run("save_property", input: ["action": "edit", "id": .number(Double(flat)), "tenant": "\n",
                                                                                   "city": "Made Up City", "reason": "x"],
                                                          context: AgentContext(engine: engine, today: "2026-11-16"))
        XCTAssertTrue(r.content.contains("\"changed\":true"), r.content)
        let tenant = try await engine.db.scalarText("select coalesce(tenant, 'none') from properties where id = $1", [.int(flat)])
        XCTAssertEqual(tenant, "none")
        await engine.stop()
    }
}
