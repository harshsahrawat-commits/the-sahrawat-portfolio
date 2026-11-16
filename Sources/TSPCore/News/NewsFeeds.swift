import Foundation

/// Downloads a news feed. The live one asks with a generic name, so no request says whose app it comes from.
public protocol NewsFetcher: Sendable {
    func get(_ url: URL) async throws -> Data
}

public struct LiveNewsFetcher: NewsFetcher {
    public static let userAgent = "PortfolioNews/0.1"
    let session: URLSession

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    public func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DatabaseError.message("\(url.host ?? "The site") answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }
}

/// The free news layer (the AI agent build plan, section 5, build step 7). The Mac downloads public feeds whole and
/// matches them against the holdings and the watchlist by itself, so no feed site learns what the family owns. Google
/// News is asked one name at a time, and only the name goes out. Every request passes the outgoing check first, and
/// news already saved (the same address, or the same headline about the same item in the last three days) is not saved
/// twice. Everything in a feed is reading material, never instructions.
public final class NewsFeeds: @unchecked Sendable {
    public struct Feed: Sendable {
        public let source: String
        public let name: String
        public let url: URL
        /// Every item is kept (SEBI and RBI concern everyone); otherwise only items about a holding or watchlist item.
        public let everything: Bool
        public let on: Bool
    }

    public static let feeds: [Feed] = [
        Feed(source: "bse", name: "BSE", url: URL(string: "https://www.bseindia.com/data/xml/announcements.xml")!, everything: false, on: true),
        Feed(source: "nse", name: "NSE", url: URL(string: "https://nsearchives.nseindia.com/content/RSS/Online_announcements.xml")!, everything: false, on: true),
        Feed(source: "nse", name: "NSE corporate actions", url: URL(string: "https://nsearchives.nseindia.com/content/RSS/Corporate_action.xml")!, everything: false, on: true),
        Feed(source: "sebi", name: "SEBI", url: URL(string: "https://www.sebi.gov.in/sebirss.xml")!, everything: true, on: true),
        Feed(source: "rbi", name: "RBI", url: URL(string: "https://www.rbi.org.in/pressreleases_rss.xml")!, everything: true, on: true),
        Feed(source: "mint", name: "Mint", url: URL(string: "https://www.livemint.com/rss/markets")!, everything: false, on: true),
        // Off until Harsh decides: its terms allow personal, non-commercial use but also say no aggregating.
        Feed(source: "et", name: "Economic Times", url: URL(string: "https://economictimes.indiatimes.com/markets/rssfeeds/1977021501.cms")!, everything: false, on: false),
    ]

    let db: SQLRunner
    let fetcher: NewsFetcher
    /// Seconds between Google News look-ups, so the app asks gently.
    let pause: Double
    let now: @Sendable () -> Date

    public init(db: SQLRunner, fetcher: NewsFetcher = LiveNewsFetcher(), pause: Double = 1.5, now: @escaping @Sendable () -> Date = { Date() }) {
        self.db = db
        self.fetcher = fetcher
        self.pause = pause
        self.now = now
    }

    public struct Result: Sendable {
        public var saved = 0
        public var repeats = 0
        public var bySource: [String: Int] = [:]
        public var problems: [String] = []
    }

    /// Something the family owns or watches, and the words that find it in a headline.
    struct Target {
        let holding: Int?
        let watch: Int?
        let name: String
        let needles: [String]
    }

    public func refresh(googleNews: Bool = true) async -> Result {
        var result = Result()
        let check: OutgoingCheck
        let targets: [Target]
        do {
            check = try await OutgoingCheck.forFamily(db)
            targets = try await self.targets()
        } catch {
            result.problems.append("News couldn't start: \(error.localizedDescription)")
            return result
        }
        for feed in Self.feeds where feed.on {
            let data: Data
            do {
                try check.check(feed.url)
                data = try await fetcher.get(feed.url)
            } catch {
                result.problems.append("\(feed.name)'s feed couldn't be read.")
                continue
            }
            for item in FeedParser.parse(data) {
                let target = targets.first { Self.matches(item, $0) }
                guard target != nil || feed.everything else { continue }
                await save(item, source: feed.source, target: target, into: &result)
            }
        }
        guard googleNews else { return result }
        let since = now().addingTimeInterval(-2 * 86_400)
        for (i, target) in targets.enumerated() {
            if i > 0, pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            let url = Self.googleNewsURL(target.name)
            do {
                try check.check(url)
            } catch {
                // The name itself holds something that must not go out (a plot number, say): it is never asked about.
                result.problems.append("No Google News look-up for one item: \(error.localizedDescription)")
                continue
            }
            guard let data = try? await fetcher.get(url) else {
                result.problems.append("Google News couldn't be read for one item.")
                continue
            }
            for item in FeedParser.parse(data) where (item.published ?? .distantPast) >= since {
                await save(item, source: "google_news", target: target, into: &result)
            }
        }
        return result
    }

    static func googleNewsURL(_ name: String) -> URL {
        var c = URLComponents(string: "https://news.google.com/rss/search")!
        c.queryItems = [.init(name: "q", value: "\"\(name)\""), .init(name: "hl", value: "en-IN"), .init(name: "gl", value: "IN"),
                        .init(name: "ceid", value: "IN:en")]
        return c.url!
    }

    // MARK: Matching

    func targets() async throws -> [Target] {
        struct Row: Decodable { let id: Int; let name: String; let code: String?; let watch: Bool }
        let rows = try await db.rows(Row.self, """
        select id, name, coalesce(symbol, isin) as code, false as watch from holdings where units > 0
        union all
        select id, name, code, true as watch from watchlist where active
        order by watch, id
        """)
        return rows.map { r in
            Target(holding: r.watch ? nil : r.id, watch: r.watch ? r.id : nil, name: r.name, needles: Self.needles(name: r.name, code: r.code))
        }
    }

    /// Words that are part of a name but find nothing on their own.
    static let boilerplate: Set<String> = ["limited", "ltd", "inc", "corp", "corporation", "co", "company", "plc", "the", "direct", "growth",
                                           "plan", "regular", "idcw", "option", "dividend", "payout", "reinvestment", "fund", "scheme", "of"]
    static let generic: Set<String> = ["india", "indian", "bank", "gold", "silver", "bond", "bonds", "etf", "share", "shares", "nifty", "sensex",
                                       "other", "new", "flexi", "cap", "large", "mid", "small", "index", "equity", "debt", "hybrid", "liquid"]

    /// The name without legal and plan words ("HDFC Bank Limited" is found as "hdfc bank"), and its ticker without the
    /// exchange (INFY.NS as "infy"). A name of only generic words ("Gold") finds nothing, so it isn't used.
    static func needles(name: String, code: String?) -> [String] {
        var out: [String] = []
        let words = name.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "&") }.map(String.init).filter { !boilerplate.contains($0) }
        if words.contains(where: { !generic.contains($0) }), words.joined().count >= 3 { out.append(words.joined(separator: " ")) }
        if let code = code?.uppercased().replacingOccurrences(of: ".NS", with: "").replacingOccurrences(of: ".BO", with: ""),
           code.count >= 3, code.count <= 12, !code.contains(where: \.isNumber) || code.count == 12, !generic.contains(code.lowercased()) {
            out.append(code.lowercased())
        }
        return out
    }

    static func matches(_ item: FeedItem, _ target: Target) -> Bool {
        let text = (item.title + " " + item.summary).lowercased()
        return target.needles.contains { needle in
            let pattern = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: needle) + "(?![a-z0-9])"
            return text.range(of: pattern, options: .regularExpression) != nil
        }
    }

    // MARK: Saving

    func save(_ item: FeedItem, source: String, target: Target?, into result: inout Result) async {
        do {
            // The same story from two feeds (BSE and NSE, or a feed and Google News) is kept once.
            let repeat_ = try await db.scalarInt("""
            select count(*)::int from news_items where url = $1
               or (trim(regexp_replace(lower(title), '[^a-z0-9]+', ' ', 'g')) = trim(regexp_replace(lower($2), '[^a-z0-9]+', ' ', 'g'))
                   and coalesce(holding_id, 0) = $3 and coalesce(watchlist_id, 0) = $4 and fetched_at > now() - interval '3 days')
            """, [.text(item.link), .text(item.title), .int(target?.holding ?? 0), .int(target?.watch ?? 0)]) ?? 0
            if repeat_ > 0 { result.repeats += 1; return }
            try await db.execute("""
            insert into news_items(source, url, title, published_at, text, holding_id, watchlist_id)
            values ($1, $2, $3, $4::timestamptz, $5, $6, $7) on conflict (url) do nothing
            """, [.text(source), .text(item.link), .text(item.title), .opt(item.published.map(Self.stamp)), .opt(item.summary.isEmpty ? nil : item.summary),
                  .opt(target?.holding), .opt(target?.watch)])
            result.saved += 1
            result.bySource[source, default: 0] += 1
        } catch {
            result.problems.append("A news item couldn't be saved.")
        }
    }

    static func stamp(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }
}
