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
        // No cookies at all, not even ones a site sets during a run: no request can be tied to the one before it.
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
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

    /// Something the family owns or watches, the words that find it in a headline, and what Google News is asked.
    struct Target {
        let holding: Int?
        let watch: Int?
        /// The name without legal and plan words, matched against a headline read the same way.
        let phrase: NSRegularExpression?
        /// The ticker, matched in capitals and only in the exchanges' own feeds, so "COST" never finds "input cost".
        let ticker: NSRegularExpression?
        /// What Google News is asked: a security's name, or for a property area its locality and city only. An "other"
        /// watchlist item is free text, so it is never asked about.
        let query: String?
        /// What the query is, for the outgoing check: a security's name or a place.
        var kind: OutgoingCheck.Kind = .security
        /// The item's own name, for the app's plain words when a look-up isn't sent. It stays on the Mac.
        var label: String = ""
        /// Its ticker or code as saved, so a look-up from the Ask panel can name it that way.
        var code: String? = nil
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
            let exchange = feed.source == "bse" || feed.source == "nse"
            for item in FeedParser.parse(data) {
                let target = targets.first { Self.matches(item, $0, exchange: exchange) }
                guard target != nil || feed.everything else { continue }
                await save(item, source: feed.source, target: target, into: &result)
            }
        }
        guard googleNews else { return result }
        let since = now().addingTimeInterval(-2 * 86_400)
        // One look-up per name, however many rows hold it.
        var asked = Set<String>()
        let toAsk = targets.filter { t in t.query.map { asked.insert($0.lowercased()).inserted } ?? false }
        for (i, target) in toAsk.enumerated() {
            guard let query = target.query else { continue }
            if i > 0, pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            let url = Self.googleNewsURL(query)
            do {
                // The bare words first, then the address as it will go.
                try check.check(query, as: target.kind)
                try check.check(url, as: target.kind)
            } catch {
                // When unsure, nothing is sent, and the app says which item and why.
                let what = (error as? OutgoingCheck.Refused)?.what ?? "something that must stay on the Mac"
                let part = target.kind == .place ? "its locality and city" : "its name"
                result.problems.append("No Google News look-up for \"\(target.label)\": \(part) may hold \(what), so it isn't sent.")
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
        struct Row: Decodable { let id: Int; let name: String; let code: String?; let watch: Bool; let kind: String; let locality: String?; let city: String? }
        let rows = try await db.rows(Row.self, """
        select id, name, coalesce(symbol, isin) as code, false as watch, kind, null as locality, null as city from holdings where units > 0
        union all
        select id, name, code, true as watch, kind, locality, city from watchlist where active
        order by watch, id
        """)
        return rows.map { r in
            let area = r.watch && r.kind == "property_area"
            // Free text with no fixed shape (an "other" holding or watchlist item, such as a private loan or a deposit):
            // it finds news in the feeds by its name, but is never sent to Google News.
            let freeText = r.kind == "other"
            // A property area is asked about by its locality and city only, never by whatever its name holds.
            let place = [r.locality, r.city].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            return Target(holding: r.watch ? nil : r.id, watch: r.watch ? r.id : nil,
                          phrase: area ? nil : Self.phrase(r.name).map(Self.wordPattern),
                          ticker: area ? nil : Self.ticker(r.code).map { try! NSRegularExpression(pattern: "(?<![A-Z0-9])" + NSRegularExpression.escapedPattern(for: $0) + "(?![A-Z0-9])") },
                          query: area ? (place.isEmpty ? nil : place) : freeText ? nil : r.name,
                          kind: area ? .place : .security, label: r.name, code: r.code)
        }
    }

    /// Words that are part of a name but find nothing on their own.
    static let boilerplate: Set<String> = ["limited", "ltd", "inc", "corp", "corporation", "co", "company", "plc", "the", "direct", "growth",
                                           "plan", "regular", "idcw", "option", "dividend", "payout", "reinvestment", "fund", "scheme", "of"]
    static let generic: Set<String> = ["india", "indian", "bank", "gold", "silver", "bond", "bonds", "etf", "share", "shares", "nifty", "sensex",
                                       "other", "new", "flexi", "cap", "large", "mid", "small", "index", "equity", "debt", "hybrid", "liquid"]

    /// Text read as words, without legal and plan words: "State Bank of India" and "HDFC Mid-Cap Fund - Direct" become
    /// "state bank india" and "hdfc mid cap", whether in a name or in a headline.
    static func words(_ text: String) -> String {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "&") }.map(String.init).filter { !boilerplate.contains($0) }.joined(separator: " ")
    }

    /// A name's words, unless they are only generic ones ("Gold"), which would find everything.
    static func phrase(_ name: String) -> String? {
        let w = words(name)
        let list = w.split(separator: " ").map(String.init)
        guard list.contains(where: { !generic.contains($0) }), w.replacingOccurrences(of: " ", with: "").count >= 3 else { return nil }
        return w
    }

    /// A ticker without its exchange (INFY.NS as INFY), in capitals; an ISIN or a code with digits isn't one.
    static func ticker(_ code: String?) -> String? {
        guard let t = code?.uppercased().replacingOccurrences(of: ".NS", with: "").replacingOccurrences(of: ".BO", with: ""),
              t.count >= 3, t.count <= 10, t.allSatisfy({ $0.isLetter || $0 == "&" || $0 == "-" }) else { return nil }
        return t
    }

    static func wordPattern(_ phrase: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(?<![a-z0-9&])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![a-z0-9&])")
    }

    static func matches(_ item: FeedItem, _ target: Target, exchange: Bool) -> Bool {
        let read = words(item.title + " " + item.summary)
        if let p = target.phrase, p.firstMatch(in: read, range: NSRange(read.startIndex..., in: read)) != nil { return true }
        guard exchange, let t = target.ticker else { return false }
        return t.firstMatch(in: item.title, range: NSRange(item.title.startIndex..., in: item.title)) != nil
    }

    // MARK: Saving

    func save(_ item: FeedItem, source: String, target: Target?, into result: inout Result) async {
        do {
            // The same address is a repeat (looked up by its index), and so is the same story from two feeds (BSE and NSE,
            // or a feed and Google News) about the same item in the last three days.
            let sameURL = try await db.scalarInt("select count(*)::int from news_items where url = $1", [.text(item.link)]) ?? 0
            let sameStory = sameURL > 0 ? 0 : try await db.scalarInt("""
            select count(*)::int from news_items where fetched_at > now() - interval '3 days'
               and coalesce(holding_id, 0) = $2 and coalesce(watchlist_id, 0) = $3
               and trim(regexp_replace(lower(title), '[^a-z0-9]+', ' ', 'g')) = trim(regexp_replace(lower($1), '[^a-z0-9]+', ' ', 'g'))
            """, [.text(item.title), .int(target?.holding ?? 0), .int(target?.watch ?? 0)]) ?? 0
            if sameURL + sameStory > 0 { result.repeats += 1; return }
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
