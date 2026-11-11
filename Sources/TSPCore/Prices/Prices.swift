import Foundation

/// Daily prices. Mutual funds come from AMFI's official file, downloaded whole so nothing about the
/// family's holdings leaves the Mac. Stocks come from Yahoo Finance's public price feed, where only the
/// ticker or ISIN is sent. The dollar rate comes from the European Central Bank through Frankfurter.
public final class PriceUpdater: @unchecked Sendable {
    /// A generic name: price requests must not say whose holdings they are about.
    public static let userAgent = "PortfolioPrices/0.1"
    static let amfiURL = URL(string: "https://portal.amfiindia.com/spages/NAVAll.txt")!
    static let fxURL = URL(string: "https://api.frankfurter.dev/v1/latest?base=USD&symbols=INR")!

    let db: DB
    let session: URLSession

    public init(db: DB) {
        self.db = db
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        session = URLSession(configuration: config)
    }

    public struct Result: Sendable {
        public var funds = 0
        public var stocks = 0
        public var fx: Double?
        public var problems: [String] = []
    }

    // MARK: - AMFI

    public struct NAV: Equatable { public var nav: Double; public var date: String; public var name: String }

    /// Parses NAVAll.txt. Handles both the older 6-column and the newer 8-column layout.
    public static func parseAMFI(_ text: String) -> [String: NAV] {
        var out: [String: NAV] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 6, Int(f[0]) != nil else { continue }
            let navIndex = f.count >= 8 ? 6 : 4
            guard let nav = Double(f[navIndex]), nav > 0, let date = Dates.normalize(f[navIndex + 1]) else { continue }
            let value = NAV(nav: nav, date: date, name: f[3])
            for isin in [f[1], f[2]] where isin.count == 12 && isin.hasPrefix("IN") { out[isin] = value }
        }
        return out
    }

    // MARK: - Yahoo Finance

    func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DatabaseError.message("\(url.host ?? "server") answered \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }

    func yahooSymbol(forISIN isin: String) async -> String? {
        var c = URLComponents(string: "https://query2.finance.yahoo.com/v1/finance/search")!
        c.queryItems = [.init(name: "q", value: isin), .init(name: "quotesCount", value: "5"), .init(name: "newsCount", value: "0")]
        guard let url = c.url, let data = try? await get(url), let v = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        let symbols = (v["quotes"]?.array ?? []).compactMap { $0["symbol"]?.string }
        return symbols.first { $0.hasSuffix(".NS") } ?? symbols.first { $0.hasSuffix(".BO") }
    }

    func yahooPrice(_ symbol: String) async -> (Double, String)? {
        let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? symbol
        guard let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(escaped)?range=5d&interval=1d"),
              let data = try? await get(url), let v = try? JSONDecoder().decode(JSONValue.self, from: data),
              let meta = v["chart"]?["result"]?.array?.first?["meta"],
              let price = meta["regularMarketPrice"]?.double, let time = meta["regularMarketTime"]?.double else { return nil }
        return (price, Dates.iso(Date(timeIntervalSince1970: time)))
    }

    // MARK: - Update

    public func updateAll() async -> Result {
        var result = Result()
        let holdings = (try? await db.rows(Holding.self, "select h.*, null as institution, null as account_number from holdings h where units > 0")) ?? []

        // Dollar rate
        if let data = try? await get(Self.fxURL), let v = try? JSONDecoder().decode(JSONValue.self, from: data),
           let rate = v["rates"]?["INR"]?.double, let date = v["date"]?.string {
            result.fx = rate
            try? await db.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', $1::date, $2, 'ECB via Frankfurter') on conflict (pair, date) do update set rate = excluded.rate",
                                  [.text(date), .double(rate)])
        } else {
            result.problems.append("The dollar rate could not be fetched.")
        }

        var updates: [(id: Int, price: Double, date: String, source: String, symbol: String?)] = []

        // Mutual funds and ETFs from AMFI
        let fundHoldings = holdings.filter { ["mutual_fund", "etf"].contains($0.kind) && $0.isin != nil }
        if !fundHoldings.isEmpty {
            if let data = try? await get(Self.amfiURL), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) {
                let navs = Self.parseAMFI(text)
                for h in fundHoldings {
                    if let n = navs[h.isin!.uppercased()], (h.lastPriceDate ?? "") <= n.date {
                        updates.append((h.id, n.nav, n.date, "AMFI", nil))
                        result.funds += 1
                    }
                }
            } else {
                result.problems.append("AMFI's daily fund prices could not be fetched.")
            }
        }

        // Shares (India and US) from Yahoo Finance; only the ticker goes out.
        for h in holdings where ["stock_in", "stock_us", "etf", "gold_bond", "bond"].contains(h.kind) && !updates.contains(where: { $0.id == h.id }) {
            var symbol = h.symbol
            if h.kind == "stock_in" || h.kind == "gold_bond" || h.kind == "etf" || h.kind == "bond" {
                if let s = symbol, !s.contains(".") { symbol = s + ".NS" }
                if symbol == nil, let isin = h.isin { symbol = await yahooSymbol(forISIN: isin) }
            }
            guard let symbol else { continue }
            if let (price, date) = await yahooPrice(symbol) {
                updates.append((h.id, price, date, "Yahoo Finance", symbol))
                result.stocks += 1
            }
        }
        if holdings.contains(where: { ["stock_in", "stock_us"].contains($0.kind) }) && result.stocks == 0 {
            result.problems.append("Share prices could not be fetched; the last known prices are shown.")
        }

        guard !updates.isEmpty else { return result }
        try? await db.transaction { tx in
            try await tx.execute("select set_config('tsp.skip_log', 'on', true)")
            for u in updates {
                try await tx.execute("""
                update holdings set last_price = $2, last_price_date = $3::date, price_source = $4,
                       symbol = coalesce(symbol, $5)
                where id = $1
                """, [.int(u.id), .double(u.price), .text(u.date), .text(u.source), .opt(u.symbol.map { $0.replacingOccurrences(of: ".NS", with: "") })])
                let key = try await tx.scalarText("select coalesce(isin, symbol) from holdings where id = $1", [.int(u.id)]) ?? "id\(u.id)"
                let currency = try await tx.scalarText("select currency from holdings where id = $1", [.int(u.id)]) ?? "INR"
                try await tx.execute("insert into prices(key, date, price, currency, source) values ($1, $2::date, $3, $4, $5) on conflict (key, date) do update set price = excluded.price",
                                     [.text(key), .text(u.date), .double(u.price), .text(currency), .text(u.source)])
            }
        }
        try? await db.execute("insert into meta(key, value) values ('prices.updated_at', $1) on conflict (key) do update set value = excluded.value",
                              [.text(ISO8601DateFormatter().string(from: Date()))])
        return result
    }

    /// The latest dollar rate. If none has been fetched yet, it is fetched now (the ECB rate; nothing personal is sent).
    public func latestFX() async -> (rate: Double, date: String)? {
        struct Row: Decodable { let rate: Double; let date: String }
        if let r = try? await db.row(Row.self, "select rate::float8 as rate, date::text as date from fx_rates where pair = 'USDINR' order by date desc limit 1") {
            return (r.rate, r.date)
        }
        guard let data = try? await get(Self.fxURL), let v = try? JSONDecoder().decode(JSONValue.self, from: data),
              let rate = v["rates"]?["INR"]?.double, let date = v["date"]?.string else { return nil }
        try? await db.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', $1::date, $2, 'ECB via Frankfurter') on conflict (pair, date) do update set rate = excluded.rate",
                              [.text(date), .double(rate)])
        return (rate, date)
    }
}
