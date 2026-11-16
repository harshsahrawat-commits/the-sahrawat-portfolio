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
}
