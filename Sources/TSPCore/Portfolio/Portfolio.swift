import Foundation

/// Totals for Home and Holdings. Every figure is computed by plain code from the database.
public struct PortfolioSnapshot: Sendable {
    public struct Line: Identifiable, Sendable, Hashable {
        public var id: String { kind }
        public var kind: String          // stock_in, stock_us, mutual_fund, bank, fd, ppf, metal, insurance, property
        public var label: String
        public var value: Double
        public var cost: Double?
        public var count: Int
        public var oldestDate: String?
        /// US stocks only: the same figures in dollars, as bought and as worth now (Harsh, 2026-11-14: US amounts show
        /// in dollars unless the Settings switch asks for rupees). The rupee `value` above is what the totals use.
        public var usdValue: Double? = nil
        public var usdCost: Double? = nil
        public var gain: Double? { cost.map { value - $0 } }
        public var usdGain: Double? { usdCost.map { (usdValue ?? 0) - $0 } }
    }

    public var lines: [Line]
    public var loans: Double
    public var loanCount: Int
    public var fx: Double?
    public var fxDate: String?

    public var assets: Double { lines.reduce(0) { $0 + $1.value } }
    public var net: Double { assets - loans }

    public func value(_ kind: String) -> Double { lines.first { $0.kind == kind }?.value ?? 0 }

    /// Groups for the "You own" ring on Home.
    public var groups: [(name: String, value: Double, kinds: [String])] {
        let defs: [(String, [String])] = [
            ("Property", ["property"]),
            ("Funds and stocks", ["mutual_fund", "stock_in", "stock_us"]),
            ("Savings", ["bank", "fd", "ppf"]),
            ("Gold and silver", ["metal"]),
            ("Insurance", ["insurance"]),
        ]
        return defs.map { (name, kinds) in (name, kinds.reduce(0) { $0 + value($1) }, kinds) }.filter { $0.value > 0 }
    }
}

/// What `Portfolio.sums` returns for a list of holdings, in rupees or in dollars as asked.
public struct HoldingSums: Equatable, Sendable {
    /// Every holding with a value.
    public var worth = 0.0
    /// What was paid for the holdings in the gain (those with both a value and a buying price).
    public var paid = 0.0
    /// Their worth minus what was paid for them; nil when no holding has both.
    public var gain: Double?
    public var gainPercent: Double?
    /// Holdings in the gain, out of `total`. The rest have no buying price (or one of 0), or no value yet (no price,
    /// or a US holding before the day's dollar rate is known).
    public var counted = 0
    public var total = 0
    /// Holdings with a buying price above 0, whether or not they have a value yet.
    public var withBuyingPrice = 0
    public init() {}
}

public enum Portfolio {
    public static let labels: [String: String] = [
        "stock_in": "Indian stocks", "stock_us": "US stocks", "mutual_fund": "Mutual funds", "bank": "Bank accounts",
        "fd": "Fixed deposits", "ppf": "PPF", "metal": "Gold and silver", "insurance": "Insurance", "property": "Properties",
    ]

    /// Value of a holding in rupees (US holdings converted at the day's rate).
    public static func rupees(_ h: Holding, fx: Double?) -> Double? {
        guard let v = h.value else { return nil }
        if h.currency == "USD" { return fx.map { v * $0 } }
        return v
    }

    /// The currency a page shows holdings in: all in rupees (US ones at the latest rate), all in dollars (rupee ones at
    /// the latest rate), or each in its own (a page of rupee funds with the odd US one).
    public enum Shown: Sendable { case rupees, dollars, own }

    /// An amount of a holding (its value, price or buying price) as a page shows it, and whether that is in dollars;
    /// nil when the amount, or the rate it needs, isn't known. Rows, totals and bars all use this, so they agree.
    public static func shown(_ amount: Double?, _ h: Holding, fx: Double?, as shown: Shown) -> (amount: Double, dollars: Bool)? {
        guard let amount else { return nil }
        switch shown {
        case .dollars: return inDollars(amount, h, fx: fx).map { ($0, true) }
        case .own: return (amount, h.currency == "USD")
        case .rupees:
            if h.currency == "USD" { return fx.map { (amount * $0, false) } }
            return (amount, false)
        }
    }

    /// What a list of holdings is worth in rupees, a US one at the latest rate (left out while that rate isn't known).
    /// Gold and silver's "Through funds" once added a US gold fund's dollars as if they were rupees.
    public static func rupeeWorth(_ holdings: [Holding], fx: Double?) -> Double { sums(holdings, fx: fx).worth }

    /// The kinds of holding Stocks lists, each with its tab ("in" India, "us" US). The one table behind
    /// `stockKinds`, `stocksTab(for:)` and `page(forHolding:)`.
    static let stockTabs: [String: String] = ["stock_in": "in", "gold_bond": "in", "bond": "in", "stock_us": "us"]
    /// The kinds of holding the Stocks page lists.
    public static let stockKinds = stockTabs.keys.sorted()
    /// The kinds of holding the Mutual funds page lists.
    public static let fundKinds = ["mutual_fund", "etf", "other"]

    /// The page a holding is listed on, and for Stocks its tab: one rule for the pages' own lists, the Holdings totals
    /// and every row elsewhere that opens a page (a gold fund filed as "other" once opened Stocks, which doesn't list
    /// it). Nil for a kind neither page lists, so no row opens a page that doesn't show it.
    public enum HoldingPage: Equatable, Sendable { case stocks(tab: String), funds }

    public static func page(forHolding kind: String) -> HoldingPage? {
        if let tab = stocksTab(for: kind) { return .stocks(tab: tab) }
        return fundKinds.contains(kind) ? .funds : nil
    }

    /// The Stocks tab a kind of holding is on, or nil for kinds Stocks doesn't list.
    public static func stocksTab(for kind: String) -> String? { stockTabs[kind] }

    /// An amount of a holding (its value or buying price) in dollars: as it is for a US holding, at the latest rate for
    /// a rupee one; nil when that rate isn't known.
    public static func inDollars(_ amount: Double?, _ h: Holding, fx: Double?) -> Double? {
        guard let amount else { return nil }
        if h.currency == "USD" { return amount }
        return fx.flatMap { $0 > 0 ? amount / $0 : nil }
    }

    public static func rupeeCost(_ h: Holding, fx: Double?) -> Double? {
        guard let c = h.cost else { return nil }
        if h.currency == "USD" { return fx.map { c * $0 } }
        return c
    }

    /// Totals for a list of holdings, as the Stocks and Mutual funds pages show them. The gain counts only holdings
    /// with both a value and a buying price: a holding with no buying price once showed its whole worth as gain.
    /// - Parameter dollars: total in dollars: a US holding as it is, a rupee one at the latest rate (`fx`). Otherwise in
    ///   rupees, a US holding at the latest rate. Either way buying price and value use the same rate, so the gain
    ///   leaves currency movement out (Harsh, 2026-11-14).
    public static func sums(_ holdings: [Holding], fx: Double?, dollars: Bool = false) -> HoldingSums {
        var out = HoldingSums()
        out.total = holdings.count
        var gainWorth = 0.0
        for h in holdings {
            let value = shown(h.value, h, fx: fx, as: dollars ? .dollars : .rupees)?.amount
            let cost = shown(h.cost, h, fx: fx, as: dollars ? .dollars : .rupees)?.amount
            if let value { out.worth += value }
            if let c = h.cost, c > 0 { out.withBuyingPrice += 1 }
            // A buying price of 0 counts as not known, as in each holding's row.
            if let value, let cost, cost > 0 { gainWorth += value; out.paid += cost; out.counted += 1 }
        }
        if out.counted > 0 {
            out.gain = gainWorth - out.paid
            if out.paid > 0 { out.gainPercent = (gainWorth - out.paid) / out.paid * 100 }
        }
        return out
    }

    public static func snapshot(store: Store, prices: PriceUpdater, person: Int?) async throws -> PortfolioSnapshot {
        let fx = await prices.latestFX()
        var lines: [PortfolioSnapshot.Line] = []

        let holdings = try await store.holdings(person: person)
        func holdingLine(_ kind: String, _ match: (Holding) -> Bool) {
            let hs = holdings.filter(match)
            guard !hs.isEmpty else { return }
            // A cost only when every holding has both a value and a buying price, so the gain never sets a cost
            // against a holding with no value (or a value against no cost).
            let sums = sums(hs, fx: fx?.rate)
            var line = PortfolioSnapshot.Line(kind: kind, label: labels[kind]!, value: sums.worth, cost: sums.counted == hs.count ? sums.paid : nil,
                                              count: hs.count, oldestDate: hs.compactMap(\.valueDate).min())
            if kind == "stock_us" {
                let usd = Portfolio.sums(hs, fx: fx?.rate, dollars: true)
                line.usdValue = usd.worth
                line.usdCost = usd.counted == hs.count ? usd.paid : nil
            }
            lines.append(line)
        }
        // The same split as the pages (Portfolio.page): Indian stocks and bonds, US stocks, then funds.
        holdingLine("stock_in") { page(forHolding: $0.kind) == .stocks(tab: "in") }
        holdingLine("stock_us") { page(forHolding: $0.kind) == .stocks(tab: "us") }
        holdingLine("mutual_fund") { page(forHolding: $0.kind) == .funds }

        let banks = try await store.bankAccounts(person: person)
        if !banks.isEmpty {
            lines.append(.init(kind: "bank", label: labels["bank"]!, value: banks.compactMap(\.balance).reduce(0, +), cost: nil,
                               count: banks.count, oldestDate: banks.compactMap(\.asOf).min()))
        }
        let fds = try await store.fixedDeposits(person: person).filter { $0.counts() }   // the same rule as the FD page
        if !fds.isEmpty {
            lines.append(.init(kind: "fd", label: labels["fd"]!, value: fds.map { $0.valueToday() }.reduce(0, +),
                               cost: fds.map(\.principal).reduce(0, +), count: fds.count, oldestDate: nil))
        }
        let ppf = try await store.ppfAccounts(person: person)
        if !ppf.isEmpty {
            lines.append(.init(kind: "ppf", label: labels["ppf"]!, value: ppf.map(\.balance).reduce(0, +), cost: nil,
                               count: ppf.count, oldestDate: ppf.compactMap(\.asOf).min()))
        }
        let metals = try await store.metals(person: person)
        if !metals.isEmpty {
            let costs = metals.compactMap(\.cost)
            lines.append(.init(kind: "metal", label: labels["metal"]!, value: metals.compactMap { $0.value ?? $0.cost }.reduce(0, +),
                               cost: costs.count == metals.count ? costs.reduce(0, +) : nil, count: metals.count,
                               oldestDate: metals.compactMap(\.valueDate).min()))
        }
        let policies = try await store.insurance(person: person).filter { ($0.fundValue ?? 0) > 0 }
        if !policies.isEmpty {
            lines.append(.init(kind: "insurance", label: labels["insurance"]!, value: policies.compactMap(\.fundValue).reduce(0, +),
                               cost: nil, count: policies.count, oldestDate: nil))
        }
        let properties = try await store.properties()
        let owned = properties.filter { $0.share(for: person) > 0 }
        if !owned.isEmpty {
            let value = owned.map { ($0.value ?? $0.cost ?? 0) * $0.share(for: person) }.reduce(0, +)
            let costs = owned.compactMap { p in p.cost.map { $0 * p.share(for: person) } }
            lines.append(.init(kind: "property", label: labels["property"]!, value: value,
                               cost: costs.count == owned.count ? costs.reduce(0, +) : nil, count: owned.count,
                               oldestDate: owned.compactMap(\.valueDate).min()))
        }
        let loans = try await store.loans(person: person)
        return PortfolioSnapshot(lines: lines, loans: loans.map(\.outstanding).reduce(0, +), loanCount: loans.count,
                                 fx: fx?.rate, fxDate: fx?.date)
    }
}
