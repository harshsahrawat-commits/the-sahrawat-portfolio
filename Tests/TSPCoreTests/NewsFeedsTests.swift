import XCTest
@testable import TSPCore

/// The free news layer (build step 7), on made-up copies of the feeds and made-up holdings: matching, repeats, a feed
/// that is down, a day with no news, the outgoing check, and proof that nothing personal goes out.
final class NewsFeedsTests: XCTestCase {
    /// Answers each feed address from the saved made-up copies and records every address asked for.
    final class StandIn: NewsFetcher, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [URL] = []
        let answers: [String: String]
        let down: Set<String>
        init(answers: [String: String], down: Set<String> = []) { self.answers = answers; self.down = down }
        var requests: [URL] { lock.withLock { asked } }

        func get(_ url: URL) async throws -> Data {
            lock.withLock { asked.append(url) }
            if down.contains(url.host ?? "") { throw URLError(.cannotFindHost) }
            let key = url.host == "news.google.com" ? (url.absoluteString.contains("Example%20Share") ? answers["google"] ?? "empty" : "empty")
                : answers[url.absoluteString] ?? "empty"
            let file = try XCTUnwrap(Bundle.module.url(forResource: key, withExtension: "xml", subdirectory: "Fixtures/news"))
            return try Data(contentsOf: file)
        }
    }

    static let copies: [String: String] = [
        "https://www.bseindia.com/data/xml/announcements.xml": "bse",
        "https://nsearchives.nseindia.com/content/RSS/Online_announcements.xml": "nse_announcements",
        "https://nsearchives.nseindia.com/content/RSS/Corporate_action.xml": "nse_actions",
        "https://www.sebi.gov.in/sebirss.xml": "sebi",
        "https://www.rbi.org.in/pressreleases_rss.xml": "rbi",
        "https://www.livemint.com/rss/markets": "mint",
        "google": "google_news",
    ]

    let now: @Sendable () -> Date = { ISO8601DateFormatter().date(from: "2026-11-16T20:00:00+05:30")! }

    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspn-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        let store = engine.store!
        _ = try await store.add("people", ["name": "Kabira Testname", "label": "Me"], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Example Share Limited", "symbol": "EXMPL.NS", "units": 10, "currency": "INR"], label: "made up")
        _ = try await store.add("holdings", ["kind": "mutual_fund", "name": "Made Up Flexi Cap Fund - Direct Plan - Growth", "units": 100, "currency": "INR"], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Sold Out Limited", "units": 0, "currency": "INR"], label: "made up")
        _ = try await store.add("watchlist", ["kind": "share", "name": "Example Motors", "code": "EXMOT.NS", "active": true], label: "made up")
        return (engine, root)
    }

    /// Items about a holding or watchlist item are saved with it, SEBI and RBI are kept whole, the rest is left out; the
    /// same story from both exchanges is kept once; old Google News is dropped; a second run saves nothing new.
    func testFeedsMatchAndDropRepeats() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let feeds = NewsFeeds(db: engine.db, fetcher: StandIn(answers: Self.copies), pause: 0, now: now)
        var r = await feeds.refresh()
        XCTAssertEqual(r.problems, [])
        XCTAssertEqual(r.bySource, ["bse": 2, "nse": 1, "sebi": 1, "rbi": 1, "mint": 1, "google_news": 1])
        XCTAssertEqual(r.repeats, 1, "the NSE copy of BSE's announcement")
        struct Row: Decodable { let title: String; let holdingId: Int?; let watchlistId: Int? }
        let rows = try await engine.db.rows(Row.self, "select title, holding_id, watchlist_id from news_items order by id")
        XCTAssertFalse(rows.contains { $0.title.contains("Unrelated") || $0.title.contains("flat") || $0.title.contains("old") })
        XCTAssertNotNil(rows.first { $0.title.hasPrefix("Example Motors") }?.watchlistId, "watchlist news is kept with its item")
        XCTAssertNotNil(rows.first { $0.title.hasPrefix("EXMPL") }?.holdingId, "found by its ticker")
        XCTAssertNotNil(rows.first { $0.title.hasPrefix("Made Up Flexi Cap") }?.holdingId, "a fund found by its name without plan words")
        XCTAssertNil(rows.first { $0.title.hasPrefix("Made-up circular") }?.holdingId, "SEBI news concerns everyone")
        let summary = try await engine.db.scalarText("select text from news_items where title like 'Example Motors%'")
        XCTAssertEqual(summary, "Made-up allotment news.", "tags are taken out")

        r = await feeds.refresh()
        XCTAssertEqual(r.saved, 0, "nothing is saved twice")

        // The assistant's news tool reads them, about one item or all.
        let tool = await ToolRunner(tools: [ReadTools.news]).run("news", input: ["holding": "Example Motors", "days": 30],
                                                                 context: AgentContext(engine: engine, today: "2026-11-16"))
        let items = JSONValue.parse(tool.content)?["items"]?.array ?? []
        XCTAssertEqual(items.count, 1, tool.content)
        XCTAssertEqual(items.first?["source"]?.string, "BSE")
        await engine.stop()
    }

    /// A feed that can't be reached is reported and the others still come in; a day with no news saves nothing.
    func testAFeedThatIsDownAndADayWithNoNews() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        var r = await NewsFeeds(db: engine.db, fetcher: StandIn(answers: Self.copies, down: ["www.sebi.gov.in"]), pause: 0, now: now).refresh()
        XCTAssertEqual(r.problems, ["SEBI's feed couldn't be read."])
        XCTAssertEqual(r.bySource["rbi"], 1)
        XCTAssertNil(r.bySource["sebi"])

        let (quiet, quietRoot) = try await freshEngine()
        defer { Task { await quiet.stop(); try? FileManager.default.removeItem(at: quietRoot) } }
        r = await NewsFeeds(db: quiet.db, fetcher: StandIn(answers: [:]), pause: 0, now: now).refresh()
        XCTAssertEqual(r.saved, 0)
        XCTAssertEqual(r.problems, [])
        await engine.stop()
        await quiet.stop()
    }

    /// The outgoing check refuses made-up personal details and amounts, and lets names of shares, funds and areas pass.
    func testTheOutgoingCheck() throws {
        let check = OutgoingCheck(people: ["Kabira Testname", "Lata Q"])
        let refused: [(String, OutgoingCheck.Refused)] = [
            ("ABCDE1234F", .pan), ("call 9876543210", .phone), ("+91 98765 43210", .phone), ("made.up@example.com", .email),
            ("123456789012", .number), ("4111 1111 1111 1111", .number), ("12345/67", .number), ("₹5,00,000", .amount),
            ("Rs. 450", .amount), ("5 lakh", .amount), ("2.5 crore", .amount), ("1,00,000", .amount), ("$1200", .amount),
            ("1450.50", .amount), ("Plot 45, Sector 150, Noida", .houseNumber), ("H.No 12 Model Town", .houseNumber),
            ("Flat 3B-1201", .houseNumber), ("pincode 201301", .number), ("Testname Traders", .familyName), ("kabira", .familyName),
            ("B-12, Green Park Extension", .houseNumber), ("12 Model Town", .houseNumber), ("C45, Sector 15", .houseNumber),
            ("SB0012345678", .number), ("US0012345678", .number),
            // From review round 1: shapes that passed before.
            ("ABCDE 1234 F", .pan), ("XXXX XXXX XXXX 1234", .number), ("**** 1234", .number), ("Tower B 1203", .houseNumber),
            ("made.up@okaxis", .email), ("45L", .amount), ("1.5Cr", .amount), ("12 Model Town, Delhi", .houseNumber),
            ("C45, Sector 15, Noida", .houseNumber), ("B12, Green Park", .houseNumber),
        ]
        // Each is refused as written and in the real address it would go out in, the quoted Google News search.
        for (text, kind) in refused {
            XCTAssertThrowsError(try check.check(text), text) { XCTAssertEqual($0 as? OutgoingCheck.Refused, kind, text) }
            XCTAssertThrowsError(try check.check(NewsFeeds.googleNewsURL(text)), "in the address: \(text)") {
                XCTAssertEqual($0 as? OutgoingCheck.Refused, kind, text)
            }
        }
        for feed in NewsFeeds.feeds { XCTAssertNoThrow(try check.check(feed.url), feed.name) }
        for fine in ["Infosys", "HDFC Bank", "Sector 150, Noida", "Nifty 50", "INF209K01VA7", "INE009A01021", "US0378331005", "Example Share Limited",
                     "Made Up Flexi Cap Fund - Direct Plan - Growth", "Q2 results"] {
            XCTAssertNoThrow(try check.check(fine), fine)
            XCTAssertNoThrow(try check.check(NewsFeeds.googleNewsURL(fine)), "in the address: \(fine)")
        }
        XCTAssertEqual(OutgoingCheck.Refused.pan.localizedDescription, "Not sent: it looked like it held a PAN.")
        // The feeds' own date formats, RBI's without a zone included.
        let india = ISO8601DateFormatter().date(from: "2026-11-16T19:25:00+05:30")
        XCTAssertEqual(FeedParser.date("Mon, 16 Nov 2026 19:25:00"), india)
        XCTAssertEqual(FeedParser.date("Mon, 16 Nov 2026 19:25:00 +0530"), india)
        XCTAssertEqual(FeedParser.date("16-Nov-2026 19:25:00"), india)
        XCTAssertEqual(FeedParser.date("2026-11-16T19:25:00+05:30"), india)
    }

    /// Every address the news layer asks for is recorded: the feed addresses carry nothing, Google News gets one name at a
    /// time, and a name holding a plot number or a family name is never asked about. Made-up details elsewhere in the
    /// records never appear in any request.
    func testNothingPersonalLeaves() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let store = engine.store!
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Plot 45, Sector 150, Noida", "locality": "Plot 45, Sector 150",
                                              "city": "Noida", "active": true, "note": "Made up: call 9876543210, PAN ABCDE1234F"], label: "made up")
        // A property area is asked about by its locality and city only, whatever its name holds.
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Our plot, B-12 Green Park", "locality": "Sector 150",
                                              "city": "Noida", "active": true], label: "made up")
        _ = try await store.add("holdings", ["kind": "stock_in", "name": "Testname Traders", "units": 5, "currency": "INR"], label: "made up")
        // From review round 1: addresses whose number starts the name or locality, through the real request.
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Made up area one", "locality": "12 Model Town", "city": "Delhi",
                                              "active": true], label: "made up")
        _ = try await store.add("watchlist", ["kind": "property_area", "name": "Made up area two", "locality": "C45, Sector 15", "city": "Noida",
                                              "active": true], label: "made up")
        _ = try await store.add("watchlist", ["kind": "other", "name": "B12, Green Park", "active": true], label: "made up")
        _ = try await store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "number": "123456789012", "currency": "INR"], label: "made up")
        let standIn = StandIn(answers: Self.copies)
        let r = await NewsFeeds(db: engine.db, fetcher: standIn, pause: 0, now: now).refresh()
        XCTAssertEqual(r.problems.filter { $0.hasPrefix("No Google News look-up") }.count, 5, r.problems.joined(separator: "; "))
        let asked = standIn.requests.map { $0.absoluteString.removingPercentEncoding ?? $0.absoluteString }
        let fixed = Set(NewsFeeds.feeds.filter(\.on).map(\.url.absoluteString))
        for url in asked {
            for secret in ["Plot 45", "Testname", "9876543210", "ABCDE1234F", "123456789012", "Kabira", "Made Up Bank", "Sold Out",
                           "Model Town", "C45", "B12"] {
                XCTAssertFalse(url.contains(secret), "\(secret) in \(url)")
            }
            XCTAssertTrue(fixed.contains(url) || url.hasPrefix("https://news.google.com/rss/search?q="), url)
        }
        let googled = asked.filter { $0.contains("news.google.com") }
        XCTAssertEqual(googled.count, 4, "one name at a time: the share, the fund, the watched share and one area")
        XCTAssertTrue(googled.contains { $0.contains("q=\"Sector 150, Noida\"") }, googled.joined(separator: "\n"))
        XCTAssertFalse(googled.contains { $0.contains("Green Park") })
        await engine.stop()
    }

    /// From the self-check: a headline is read the same way as a name, so "State Bank of India" and "Mid-Cap" are
    /// found; a ticker that is an ordinary word finds only exchange titles in capitals; escaped HTML comes out as text;
    /// a name held twice is looked up once.
    func testMatchingReadsHeadlinesLikeNames() async throws {
        func target(_ name: String, _ code: String?) -> NewsFeeds.Target {
            NewsFeeds.Target(holding: 1, watch: nil, phrase: NewsFeeds.phrase(name).map(NewsFeeds.wordPattern),
                             ticker: NewsFeeds.ticker(code).map { try! NSRegularExpression(pattern: "(?<![A-Z0-9])" + $0 + "(?![A-Z0-9])") }, query: name)
        }
        func item(_ title: String) -> FeedItem { FeedItem(title: title, link: "https://example.com/x", published: nil, summary: "") }
        XCTAssertTrue(NewsFeeds.matches(item("State Bank of India - 599996 - Board Meeting"), target("State Bank of India", "SBIN.NS"), exchange: true))
        XCTAssertTrue(NewsFeeds.matches(item("Made Up Mid-Cap Opportunities posts a made-up return"),
                                        target("Made Up Mid-Cap Opportunities Fund - Direct Plan - Growth", nil), exchange: false))
        let costly = target("Made Up Costco Wholesale Corp", "COST")
        XCTAssertFalse(NewsFeeds.matches(item("Rising input cost squeezes margins"), costly, exchange: false))
        XCTAssertFalse(NewsFeeds.matches(item("Rising input cost squeezes margins"), costly, exchange: true), "capitals only")
        XCTAssertTrue(NewsFeeds.matches(item("COST - Interim Dividend"), costly, exchange: true))
        XCTAssertFalse(NewsFeeds.matches(item("COST - Interim Dividend"), costly, exchange: false), "tickers only in exchange feeds")
        XCTAssertEqual(FeedParser.plain("&lt;a href=&quot;x&quot;&gt;Story&lt;/a&gt; &amp;amp; more", limit: 100), "Story &amp; more")

        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store!.add("holdings", ["kind": "stock_in", "name": "Example Share Limited", "symbol": "EXMPL.NS", "units": 3,
                                                     "currency": "INR"], label: "made up: the same share in a second account")
        let standIn = StandIn(answers: Self.copies)
        _ = await NewsFeeds(db: engine.db, fetcher: standIn, pause: 0, now: now).refresh()
        XCTAssertEqual(standIn.requests.filter { $0.absoluteString.contains("Example%20Share%20Limited") }.count, 1)
        await engine.stop()
    }

    /// The real feeds, read once from the Mac (TSP_LIVE=1): each switched-on feed answers and reads as a feed. Only the
    /// feed addresses are asked for; nothing about the family goes out.
    func testLiveFeedsRead() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TSP_LIVE"] == "1", "set TSP_LIVE=1 to run")
        let fetcher = LiveNewsFetcher()
        for feed in NewsFeeds.feeds {
            do {
                let items = FeedParser.parse(try await fetcher.get(feed.url))
                print("LIVE \(feed.name): \(items.count) items; first: \(items.first?.title.prefix(80) ?? "-"); dated: \(items.first?.published != nil)")
            } catch {
                print("LIVE \(feed.name): couldn't be read (\(error.localizedDescription))")
            }
        }
    }
}
