import Foundation

/// The wider web part of a news look-up (Harsh, 2026-12-13): after the 15 trusted sites, a normal news search of the open
/// web through Firecrawl, once he has typed his own Firecrawl key in Settings.
///
/// It is handed only search words that `ResearchRoom.lookUp` has already checked (names already in TSP, as Google News
/// gets them) and a topic from the fixed list, and it writes each search itself: the name, the topic's fixed words, India
/// and the past month. Nothing Harsh typed and no amount goes out. What comes back is a headline, its date, its link and
/// sometimes a short excerpt; no page is opened. The 11 sites Harsh dropped the same day are left out here, on the Mac,
/// before Claude sees anything: Firecrawl's own way to leave sites out gave no news at all when it was tried on
/// 2026-12-13. The key is kept only in the keychain and goes only to api.firecrawl.dev.
public struct WiderSearch: Sendable {
    let db: SQLRunner
    let secrets: SecretStore
    let call: WiderCall
    let now: @Sendable () -> Date
    let calendar: Calendar

    public init(db: SQLRunner, secrets: SecretStore) { self.init(db: db, secrets: secrets, call: FirecrawlCall()) }

    init(db: SQLRunner, secrets: SecretStore, call: WiderCall, now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current) {
        self.db = db
        self.secrets = secrets
        self.call = call
        self.now = now
        self.calendar = calendar
    }

    struct Item: Equatable, Sendable {
        var title: String; var url: String; var site: String; var date: String; var excerpt: String
        /// Found by Firecrawl, but on one of the 15 trusted sites.
        var trusted: Bool { WiderSearch.under(site, ResearchRoom.trustedSites) }
    }
    struct Outcome: Equatable, Sendable {
        var items: [Item]
        /// Why the wider web wasn't searched, or not for every name; nil when it was.
        var note: String?
    }

    /// Firecrawl's free plan: 1,000 credits a month, 2 for each search of up to 10 results (its pricing, checked
    /// 2026-12-13). The search stops there, so it never costs money.
    public static let monthlyCredits = 1000
    public static let creditsPerSearch = 2
    static let results = 10

    /// The 11 sites Harsh dropped on 2026-12-13, after each one's terms were checked, with the other addresses two of
    /// them also use. An address under one of these (uk.finance.yahoo.com) is left out too, and so is all of yahoo.com,
    /// because Yahoo serves its finance stories there as well, under the same terms.
    static let droppedSites = [
        "economictimes.indiatimes.com", "economictimes.com", "timesofindia.indiatimes.com", "timesofindia.com", "business-standard.com",
        "moneycontrol.com", "cnbctv18.com", "financialexpress.com", "apnews.com", "cnbc.com", "reuters.com", "yahoo.com", "morningstar.in",
    ]

    // MARK: The key

    static let account = "key"

    public enum KeyError: Error, LocalizedError {
        case notAKey
        public var errorDescription: String? { "That doesn't look like a Firecrawl key: it starts with fc- and has no spaces." }
    }

    /// Whether a key is saved. The real keychain is asked without reading the key, as for the Claude key.
    public static func hasKey(_ secrets: SecretStore) -> Bool {
        if let k = secrets as? Keychain { return k.exists(service: SecretService.firecrawlKey) }
        return key(secrets) != nil
    }

    /// Saves the key in the keychain. Only a Firecrawl key is taken, so another service's key typed here by mistake is
    /// never sent to Firecrawl.
    public static func saveKey(_ typed: String, _ secrets: SecretStore) throws {
        let key = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.range(of: #"^fc-[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { throw KeyError.notAKey }
        try secrets.write(service: SecretService.firecrawlKey, account: account, value: key)
    }

    public static func removeKey(_ secrets: SecretStore) throws {
        try secrets.delete(service: SecretService.firecrawlKey, account: account)
    }

    /// What Harsh is told when there is no key to search with: either none is saved, or the Mac didn't hand it over.
    static func noKeyNote(saved: Bool) -> String {
        saved ? "The wider web wasn't searched: the Mac's keychain didn't give TSP the saved Firecrawl key. Harsh can try again and press Allow if the Mac asks."
            : "The wider web wasn't searched: it isn't set up yet. Harsh can add a Firecrawl key in Settings, under Wider web search."
    }

    /// Read for each look-up and never kept.
    static func key(_ secrets: SecretStore) -> String? {
        secrets.read(service: SecretService.firecrawlKey, account: account).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: The search

    /// One search for each name. It never throws: whatever goes wrong here, the trusted sites' answer still comes, with a
    /// note saying the wider web wasn't searched. It stops at the first failure and keeps what came in before it.
    func search(_ names: [String], topic: ResearchRoom.Topic) async -> Outcome {
        guard let key = Self.key(secrets) else {
            return Outcome(items: [], note: Self.noKeyNote(saved: Self.hasKey(secrets)))
        }
        var items: [Item] = []
        var seen = Set<String>()
        for (i, name) in names.enumerated() {
            do {
                for item in try await searchOne(name, topic: topic, key: key) where seen.insert(item.url).inserted { items.append(item) }
            } catch {
                let why = (error as? WiderError ?? .unavailable).why
                return Outcome(items: items, note: (i == 0 ? "The wider web search didn't run: " : "The wider web was searched for only some of the names: ") + why)
            }
        }
        return Outcome(items: items, note: nil)
    }

    private func searchOne(_ name: String, topic: ResearchRoom.Topic, key: String) async throws -> [Item] {
        let month = Spending.monthKey(now(), calendar)
        guard try await reserve(month) else { throw WiderError.monthUsed }
        let answer: JSONValue
        do {
            answer = try await call.send(Self.body(name, topic: topic), key: key)
        } catch {
            // Refused before it searched: nothing was charged. With no answer at all it may have been, so that one counts.
            if let refused = error as? WiderError, refused != .unavailable { await adjust(month, by: -Self.creditsPerSearch) }
            throw error
        }
        if let used = answer["creditsUsed"]?.double, used >= 0, used < 1000 { await adjust(month, by: Int(used.rounded(.up)) - Self.creditsPerSearch) }
        return try Self.news(answer).compactMap(Self.item)
    }

    /// The results in an answer. A search that worked and found nothing may come back with no news list at all.
    static func news(_ answer: JSONValue) throws -> [JSONValue] {
        guard answer["success"] != .bool(false) else { throw WiderError.unavailable }
        let list = answer["data"]?["news"]
        if let found = list?.array { return found }
        guard answer["success"] == .bool(true), list == nil || list == .null, answer["data"]?.array == nil else { throw WiderError.unavailable }
        return []
    }

    /// The whole request. `name` has already met the outgoing check.
    static func body(_ name: String, topic: ResearchRoom.Topic) -> JSONValue {
        ["query": .string("\(name) \(topic.searchWords)"), "limit": .number(Double(results)), "sources": ["news"],
         "country": "IN", "tbs": "qdr:m", "enrichment": false]
    }

    /// Whether a site is one of these, or an address under one of them.
    static func under(_ site: String, _ sites: [String]) -> Bool { sites.contains { site == $0 || site.hasSuffix("." + $0) } }

    /// Whether an address hides the site its story is from: a link through Google (in any country) or an AMP copy, or one
    /// that carries a dropped site's address inside it.
    static func hides(_ link: String, site: String) -> Bool {
        if under(site, ["ampproject.org"]) || site.range(of: #"(^|\.)google\.(com?\.)?[a-z]{2,3}$"#, options: .regularExpression) != nil { return true }
        let once = link.removingPercentEncoding ?? link
        let plain = (once.removingPercentEncoding ?? once).lowercased()
        return droppedSites.contains {
            plain.range(of: #"(?<![a-z0-9-])"# + NSRegularExpression.escapedPattern(for: $0) + #"(?![a-z0-9-]|\.[a-z])"#, options: .regularExpression) != nil
        }
    }

    /// A result worth passing on: a web page on a site that can be told and isn't one of the dropped ones.
    static func item(_ r: JSONValue) -> Item? {
        guard let link = r["url"]?.string, link.count <= 500, let url = DailyNews.webURL(link), var site = url.host?.lowercased(),
              let title = r["title"]?.string.map({ tidy($0, 200) }), !title.isEmpty else { return nil }
        while site.hasSuffix(".") { site.removeLast() }
        guard !under(site, droppedSites), !hides(link, site: site) else { return nil }
        return Item(title: title, url: url.absoluteString, site: site.hasPrefix("www.") ? String(site.dropFirst(4)) : site,
                    date: tidy(r["date"]?.string ?? "", 40), excerpt: tidy(r["snippet"]?.string ?? "", 400))
    }

    /// One line of at most `most` letters.
    static func tidy(_ s: String, _ most: Int) -> String {
        String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(most))
    }

    // MARK: The monthly count

    /// The credits TSP has used this month, for Settings.
    public func creditsUsed() async throws -> Int {
        Int(try await db.scalarText("select value from meta where key = $1", [.text(Self.countKey(Spending.monthKey(now(), calendar)))]) ?? "") ?? 0
    }

    static func countKey(_ month: String) -> String { "setting.wider_search.credits.\(month)" }

    /// Counts a search before it is sent, in one step inside the database, so two look-ups at once can't pass the limit
    /// together. False when the month's credits are used up.
    private func reserve(_ month: String) async throws -> Bool {
        let added = try await db.jsonText("""
        with added as (
          insert into meta(key, value) values ($1, $2::int::text) on conflict (key)
          do update set value = (coalesce(nullif(meta.value, '')::int, 0) + $2::int)::text
          where coalesce(nullif(meta.value, '')::int, 0) + $2::int <= $3::int
          returning 1 as one)
        select coalesce(json_agg(added), '[]'::json)::text from added
        """, [.text(Self.countKey(month)), .int(Self.creditsPerSearch), .int(Self.monthlyCredits)])
        return JSONValue.parse(added)?.array?.isEmpty == false
    }

    /// Puts the count right once Firecrawl has said what the search used. Apart from the question's task, so a stopped
    /// question still counts what it used.
    private func adjust(_ month: String, by credits: Int) async {
        guard credits != 0 else { return }
        let db = self.db
        _ = await Task.detached {
            try? await db.execute("update meta set value = greatest(value::int + $2::int, 0)::text where key = $1", [.text(Self.countKey(month)), .int(credits)])
        }.value
    }
}

/// Why a wider search didn't run. Never the key, nor Firecrawl's own words.
enum WiderError: Error, Equatable {
    case badKey, noCredits, busy, unavailable, monthUsed

    var why: String {
        switch self {
        case .badKey: return "Firecrawl didn't accept the key. Harsh can replace it in Settings, under Wider web search."
        case .noCredits: return "the Firecrawl account has no credits left."
        case .busy: return "Firecrawl is too busy just now. Try again in a minute."
        case .unavailable: return "Firecrawl couldn't be reached, or its answer couldn't be read."
        case .monthUsed: return "this month's 1,000 free Firecrawl credits are used up. TSP's count starts again on the 1st."
        }
    }
}

/// One search, answered whole.
protocol WiderCall: Sendable {
    func send(_ body: JSONValue, key: String) async throws -> JSONValue
}

/// The real request, to api.firecrawl.dev only: nothing cached, no cookies, redirects refused, so the key goes nowhere else.
struct FirecrawlCall: WiderCall {
    static let endpoint = URL(string: "https://api.firecrawl.dev/v2/search")!
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 40
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }()

    static func request(_ body: JSONValue, key: String) -> URLRequest {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        req.httpBody = Data(body.encodedString().utf8)
        return req
    }

    func send(_ body: JSONValue, key: String) async throws -> JSONValue {
        let data: Data, response: URLResponse
        do { (data, response) = try await Self.session.data(for: Self.request(body, key: key)) } catch { throw WiderError.unavailable }
        if let refused = Self.refusal((response as? HTTPURLResponse)?.statusCode ?? 0) { throw refused }
        guard let answer = JSONValue.parse(String(decoding: data, as: UTF8.self)) else { throw WiderError.unavailable }
        return answer
    }

    static func refusal(_ status: Int) -> WiderError? {
        switch status {
        case 200: return nil
        case 401, 403: return .badKey
        case 402: return .noCredits
        case 429: return .busy
        default: return .unavailable
        }
    }
}
