import XCTest
@testable import TSPCore

/// The daily news in "Needs you" (build step 8, second half): today's brief until it is read, each important item
/// until it is hidden, the card when today's news couldn't be prepared, and the assistant reading past briefs back.
/// Made-up data and the sample run's stand-in only.
final class NewsCardsTests: XCTestCase {
    func testTheCards() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspk-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("holdings", ["kind": "stock_in", "name": "INFOSYS LIMITED", "symbol": "INFY", "units": 10, "currency": "INR"], label: "made up")
        _ = try await engine.store!.add("holdings", ["kind": "stock_in", "name": "HDFC BANK LIMITED", "symbol": "HDFCBANK", "units": 5, "currency": "INR"], label: "made up")
        _ = try await DailyNews.sample(db: engine.db).run()

        var cards = await DailyNews.cards(engine.db)
        let brief = try XCTUnwrap(cards.first { $0.kind == .newsBrief })
        XCTAssertEqual(brief.title, "Today's news: 2 things about what you own")
        let item = try XCTUnwrap(cards.first { $0.kind == .newsItem }, "the dividend notice scores 8")
        XCTAssertEqual(item.title, "Made-up: Infosys Ltd - Made-up: record date for an interim dividend")
        XCTAssertEqual(item.detail, "BSE · INFOSYS LIMITED")
        XCTAssertEqual(cards.filter { $0.kind == .newsItem }.count, 1, "the results notice scores 5, so it has no card of its own")
        let shown = await engine.needsYou()
        XCTAssertTrue(shown.contains { $0.kind == .newsBrief } && shown.contains { $0.kind == .newsItem }, "Needs you shows them")

        // Read and Ask about this use the item's own saved record.
        let saved = await DailyNews.item(engine.db, id: try XCTUnwrap(item.refId))
        XCTAssertEqual(saved?.link, "https://example.com/sample/infosys-dividend")
        XCTAssertEqual(saved?.source, "BSE")

        // Hide takes the item's card away; reading the brief takes its card away.
        try await DailyNews.hide(engine.db, item: item.refId!)
        let found = await DailyNews.latestBrief(engine.db)
        let latest = try XCTUnwrap(found)
        try await DailyNews.markRead(engine.db, day: latest.day)
        cards = await DailyNews.cards(engine.db)
        XCTAssertTrue(cards.isEmpty, "\(cards.map(\.title))")

        // The day it gave up: a card, until hidden.
        try await engine.db.execute("insert into meta(key, value) values ('setting.news.failed', $1)", [.text(DailyNews.day(Date()))])
        cards = await DailyNews.cards(engine.db)
        XCTAssertEqual(cards.map(\.title), ["Today's news couldn't be prepared"])
        try await DailyNews.clearFailed(engine.db)
        cards = await DailyNews.cards(engine.db)
        XCTAssertTrue(cards.isEmpty)

        // The assistant's news tool reads the brief back.
        let tool = await ToolRunner(tools: [ReadTools.news]).run("news", input: ["days": 7], context: AgentContext(engine: engine, today: DailyNews.day(Date())))
        let briefs = JSONValue.parse(tool.content)?["briefs"]?.array ?? []
        XCTAssertEqual(briefs.first?["headline"]?.string, "Today's news: 2 things about what you own", tool.content)
        await engine.stop()
    }

    /// From the self-check: the item cards are the important items today's brief was given, so news sorted a day late
    /// has its card; hidden ones are left out before the five are picked; Hide on a brief marks that card's own day;
    /// only web links open; the hidden list keeps the newest 500; the news tool's briefs go by the assistant's India day.
    func testCardsAfterHidingLateNewsAndLinks() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspk-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let holding = try await engine.store!.add("holdings", ["kind": "stock_in", "name": "Example Share Limited", "symbol": "EXMPL", "units": 10, "currency": "INR"], label: "made up")
        func add(_ n: Int, importance: Int, age: String = "0 days") async throws -> Int {
            try await engine.db.execute("""
            insert into news_items(source, url, title, holding_id, relevant, kind, importance, plain_line, fetched_at)
            values ('bse', $1, $2, $3, true, 'other', $4, $2, now() - $5::interval)
            """, [.text("https://example.com/made-up/\(n)"), .text("Made-up notice \(n)"), .int(holding), .int(importance), .text(age)])
            return try await engine.db.scalarInt("select id from news_items where url = $1", [.text("https://example.com/made-up/\(n)")])!
        }
        var given: [Int] = []
        for n in 1...6 { given.append(try await add(n, importance: 9)) }
        let late = try await add(7, importance: 10, age: "2 days")
        given.append(late)
        let notGiven = try await add(8, importance: 10)
        let now = ISO8601DateFormatter().date(from: "2026-11-16T12:00:00+05:30")!
        try await engine.db.execute("insert into daily_briefs(day, text, seen_at) values ('2026-11-16', $1, now())",
                                    [.text(#"{"headline":"Made up","lines":[],"missed":[],"offered":\#(given)}"#)])

        var items = await DailyNews.cards(engine.db, now: now).filter { $0.kind == .newsItem }
        XCTAssertEqual(items.count, 5)
        XCTAssertEqual(items.first?.refId, late, "news sorted late has its card")
        XCTAssertFalse(items.contains { $0.refId == notGiven }, "only what today's brief was given")

        // Hiding the first five lets the other two show.
        for item in items { try await DailyNews.hide(engine.db, item: item.refId!) }
        items = await DailyNews.cards(engine.db, now: now).filter { $0.kind == .newsItem }
        XCTAssertEqual(items.count, 2, "\(items.map(\.title))")

        // Hide on a brief's card marks its own day, not a newer brief.
        try await engine.db.execute("insert into daily_briefs(day, text) values ('2026-11-15', '{\"headline\":\"a\",\"lines\":[],\"missed\":[]}'), ('2026-11-17', '{\"headline\":\"b\",\"lines\":[],\"missed\":[]}')")
        let earlierCards = await DailyNews.cards(engine.db, now: ISO8601DateFormatter().date(from: "2026-11-15T12:00:00+05:30")!)
        let card = try XCTUnwrap(earlierCards.first { $0.kind == .newsBrief })
        try await DailyNews.hideBrief(engine.db, cardID: card.id)
        let seen = try await engine.db.scalarText("select string_agg(day::text, ',' order by day) from daily_briefs where seen_at is not null")
        XCTAssertEqual(seen, "2026-11-15,2026-11-16")

        // Only web links open.
        XCTAssertNotNil(DailyNews.webURL("https://example.com/made-up/1"))
        XCTAssertNotNil(DailyNews.webURL(" http://example.com/a "))
        for link in ["file:///Users/example/Documents/made-up.pdf", "javascript:alert(1)", "x-apple.systempreferences:com.apple.preference",
                     "ssh://example.com", "https://", "", "/etc/hosts"] {
            XCTAssertNil(DailyNews.webURL(link), link)
        }

        // The hidden list keeps the newest 500.
        for n in 1...505 { try await DailyNews.hide(engine.db, item: 10_000 + n) }
        let hidden = await DailyNews.hiddenItems(engine.db)
        XCTAssertEqual(hidden.count, 500)
        XCTAssertEqual(hidden.first, 10_505)

        // The news tool's briefs go by the assistant's India day, not the database's clock.
        let tool = await ToolRunner(tools: [ReadTools.news]).run("news", input: ["days": 1], context: AgentContext(engine: engine, today: "2026-11-16"))
        let briefs = JSONValue.parse(tool.content)?["briefs"]?.array ?? []
        XCTAssertEqual(briefs.map { $0["day"]?.string }, ["2026-11-16"], tool.content)
        await engine.stop()
    }
}
