import SwiftUI
import TSPCore

/// Overview of everything owned, grouped by kind.
struct HoldingsView: View {
    @EnvironmentObject var app: AppState
    @State private var snap: PortfolioSnapshot?

    static let screenFor: [String: Screen] = ["stock_in": .stocks, "stock_us": .stocks, "mutual_fund": .funds, "bank": .banks,
                                              "fd": .deposits, "ppf": .ppf, "metal": .metals, "insurance": .insurance, "property": .properties]
    static let iconFor: [String: String] = ["stock_in": "chartUp", "stock_us": "globe", "mutual_fund": "funds", "bank": "bank", "fd": "fd",
                                            "ppf": "ppf", "metal": "gold", "insurance": "shield", "property": "prop"]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Holdings") { EmptyView() }
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("You own").font(.small)
                    Text(Money.full(snap?.assets ?? 0)).font(.tileNumber).kerning(-0.6)
                }.tile(.navy).foregroundStyle(Color.paper)
                VStack(alignment: .leading, spacing: 4) {
                    Text("You owe").font(.small)
                    Text(Money.full(snap?.loans ?? 0)).font(.tileNumber).kerning(-0.6)
                }.tile(.coral).hoverable(.tile).onTapGesture { app.screen = .loans }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Net worth").font(.small)
                    Text(Money.full(snap?.net ?? 0)).font(.tileNumber).kerning(-0.6)
                }.tile(.lime)
            }
            VStack(alignment: .leading, spacing: 0) {
                ColumnHeader(titles: [("", 36, .leading), ("Kind", nil, .leading), ("Items", 60, .trailing), ("Paid", 130, .trailing),
                                      ("Worth now", 140, .trailing), ("Gain", 130, .trailing), ("As of", 90, .trailing)])
                ForEach(snap?.lines ?? []) { line in
                    ListRow {
                        IconBox(name: Self.iconFor[line.kind] ?? "hold", fill: .paper, size: 36)
                        Text(line.label).font(.bodyStrong).frame(maxWidth: .infinity, alignment: .leading)
                        Text("\(line.count)").font(.tsp(14, 700)).frame(width: 60, alignment: .trailing)
                        Text(line.cost.map { Money.full($0) } ?? "—").font(.tsp(14, 600)).frame(width: 130, alignment: .trailing)
                        Text(Money.full(line.value)).font(.tsp(15, 800)).frame(width: 140, alignment: .trailing)
                        Group { if let g = line.gain { ChangeChip(amount: g) } else { Text("—") } }.frame(width: 130, alignment: .trailing)
                        AsOf(date: line.oldestDate).frame(width: 90, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { if let s = Self.screenFor[line.kind] { app.screen = s } }
                }
                if (snap?.lines ?? []).isEmpty {
                    EmptyState(icon: "hold", title: "Nothing yet", detail: "Upload a statement or add items on each page.")
                }
                if snap?.fx == nil, snap?.lines.contains(where: { $0.kind == "stock_us" }) == true {
                    Text("US holdings are left out of the totals until the dollar rate is fetched.")
                        .font(.small).foregroundStyle(Color.muted).padding(.top, 12)
                }
                if let fx = snap?.fx {
                    Text("US holdings shown in rupees at \(Money.full(fx, paise: true)) a dollar (\(Dates.short(snap?.fxDate))).")
                        .font(.small).foregroundStyle(Color.muted).padding(.top, 12)
                }
            }
            .tile()
        }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            guard let store = app.engine.store, let prices = app.engine.prices else { return }
            snap = try? await Portfolio.snapshot(store: store, prices: prices, person: app.person)
        }
    }
}

/// A table of holdings: name, units, paid, price, worth, gain.
struct HoldingTable: View {
    @EnvironmentObject var app: AppState
    let holdings: [Holding]
    let fx: Double?
    var dollars = false
    let onEdit: (Holding) -> Void

    /// The full table where it fits; in a narrow window (menu open and "Needs you" showing) a shorter one with only
    /// what matters most, so the page never grows wider than the window.
    @State private var width: CGFloat = 1000

    /// Below this width the full table would be wider than the space it has (about 150 for the name, the five number
    /// columns, gaps and padding).
    static let fullWidth: CGFloat = 780

    var body: some View {
        table(compact: width < Self.fullWidth)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    func table(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ColumnHeader(titles: compact ? [("Name", nil, .leading), ("Worth now", 118, .trailing), ("Gain", 112, .trailing)]
                                         : [("Name", nil, .leading), ("Units", 84, .trailing), ("Paid", 106, .trailing),
                                            ("Price", 106, .trailing), ("Worth now", 118, .trailing), ("Gain", 112, .trailing)])
            ForEach(holdings) { h in
                ListRow {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            if h.notSure { NotSureBadge() }
                            Text(h.name).font(.bodyStrong).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 6) {
                            if let s = h.symbol { Chip(text: s, size: 11) }
                            if let p = h.plan { Chip(text: p == "direct" ? "Direct" : "Regular", fill: p == "direct" ? .lime : .paper, size: 11) }
                            if let m = h.metal { Chip(text: m == "gold" ? "Gold" : "Silver", fill: .ink, textColor: .paper, size: 11) }
                            OwnerLabel(personId: h.personId)
                        }
                    }
                    .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                    if !compact {
                        Text(Money.units(h.units)).font(.tsp(14, 600)).frame(width: 84, alignment: .trailing)
                        // A buying price of 0 is not known, as in the totals above.
                        Text(amount(h.cost.flatMap { $0 > 0 ? $0 : nil }, h)).font(.tsp(14, 600)).frame(width: 106, alignment: .trailing)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(h.lastPrice.map { dollars ? Money.dollars($0) : Money.full($0, paise: true) } ?? "—").font(.tsp(14, 600))
                            AsOf(date: h.valueDate)
                        }.frame(width: 106, alignment: .trailing)
                    }
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(amount(h.value, h)).font(.tsp(15, 800))
                        if dollars, let v = Portfolio.rupees(h, fx: fx) { Text(Money.full(v)).font(.tsp(11.5, 700)).foregroundStyle(Color.muted) }
                    }.frame(width: 118, alignment: .trailing)
                    Group {
                        if let v = h.value, let c = h.cost, c > 0 {
                            VStack(alignment: .trailing, spacing: 4) { ChangeChip(amount: v - c); PercentChip(value: (v - c) / c * 100) }
                        } else { Text("—") }
                    }.frame(width: 112, alignment: .trailing)
                }
                .contentShape(Rectangle())
                .hoverable().onTapGesture { onEdit(h) }
            }
        }
    }

    func amount(_ v: Double?, _ h: Holding) -> String {
        guard let v else { return "—" }
        return h.currency == "USD" ? Money.dollars(v) : Money.full(v)
    }
}

/// Totals strip for a list of holdings. The gain counts only holdings with a buying price (`Portfolio.sums`).
struct HoldingTotals: View {
    let holdings: [Holding]
    let fx: Double?
    var body: some View {
        let sums = Portfolio.sums(holdings, fx: fx)
        HStack(spacing: 20) {
            Stat(label: "Worth now", value: Money.full(sums.worth), big: true).tile(.lime)
            // "Paid" and "Gain" cover the same holdings. "Not known" when there are holdings but none can be counted;
            // an empty list is simply ₹0.
            Stat(label: "Paid", value: sums.counted > 0 || sums.total == 0 ? Money.full(sums.paid) : "Not known", big: true).tile()
            VStack(alignment: .leading, spacing: 6) {
                Text("Gain").font(.small).foregroundStyle(Color.muted)
                if let gain = sums.gain {
                    HStack { ChangeChip(amount: gain, short: false); if let p = sums.gainPercent { PercentChip(value: p) } }
                } else {
                    Text(sums.total > 0 ? "Not known" : "—").font(.cardNumber)
                }
                if sums.counted < sums.total {
                    Text(sums.counted > 0 ? "Paid and gain count \(sums.counted) of \(sums.total). The rest have no buying price or no price yet."
                         : sums.withBuyingPrice == 0 ? "Add what you paid to see the gain."
                         : "None has both a buying price and a price yet.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
            }.tile()
        }
    }
}

struct StocksView: View {
    @EnvironmentObject var app: AppState
    @State private var market = "in"
    @State private var holdings: [Holding] = []
    @State private var fx: Double?
    @State private var editing: EditTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Stocks") {
                HStack(spacing: 0) {
                    marketButton("in", "India")
                    marketButton("us", "US")
                }
                .padding(3).overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                Button { editing = EditTarget(recordId: nil, values: ["kind": market == "us" ? "stock_us" : "stock_in", "currency": market == "us" ? "USD" : "INR",
                                                                "person_id": app.person.map(String.init) ?? ""]) } label: {
                    HStack { Icon(name: "plus", size: 16); Text("Add") }
                }.buttonStyle(.plainButton)
            }
            let list = holdings.filter { market == "us" ? $0.kind == "stock_us" : $0.kind != "stock_us" }
            HoldingTotals(holdings: list, fx: fx)
            if !list.isEmpty { pictureAndWords(list) }
            VStack(alignment: .leading) {
                if list.isEmpty {
                    EmptyState(icon: market == "us" ? "globe" : "chartUp", title: market == "us" ? "No US stocks yet" : "No Indian stocks yet",
                               detail: "They come in from your CAS or broker statement, or add them by hand.")
                } else {
                    HoldingTable(holdings: list, fx: fx, dollars: market == "us") { h in editing = EditTarget(recordId: h.id, values: EditValues.from(h)) }
                }
            }.tile()
            if !list.isEmpty {
                EachPersonTile(empty: market == "us" ? "No US stocks" : "No Indian stocks") { pid in
                    let mine = list.filter { $0.personId == pid }
                    return mine.isEmpty ? nil : Money.full(mine.compactMap { Portfolio.rupees($0, fx: fx) }.reduce(0, +))
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.holding(kind: "stock_in"), id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            holdings = (try? await app.store.holdings(kinds: ["stock_in", "stock_us", "gold_bond", "bond"], person: app.person)) ?? []
            fx = await app.engine.prices.latestFX()?.rate
        }
    }

    /// Where the money is, and what it means (the PPF page's layout).
    func pictureAndWords(_ list: [Holding]) -> some View {
        // The largest first, and only holdings whose worth is known.
        let worth = list.compactMap { h in Portfolio.rupees(h, fx: fx).map { (h, $0) } }.sorted { $0.1 > $1.1 }
        let total = worth.map(\.1).reduce(0, +)
        let top = worth.first
        let companies = worth.filter { ["stock_in", "stock_us"].contains($0.0.kind) }.count
        return HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                TileHeader(icon: "chartUp", title: "Where the money is")
                AmountBars(items: worth.prefix(8).map { h, v in
                    AmountBars.Item(id: h.id, label: h.symbol ?? h.name, personId: h.personId, amount: v, fill: .navy)
                })
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
            VStack(alignment: .leading, spacing: 14) {
                TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                PlainLine(icon: "chartUp", text: "\(Money.full(total)) in "
                    + (companies == worth.count ? "\(companies) compan\(companies == 1 ? "y" : "ies")" : "\(worth.count) holdings")
                    + ((top.map { total > 0 && worth.count > 1 ? ". The largest, \($0.0.name), is \(Int(($0.1 / total * 100).rounded()))% of it." : "." }) ?? "."))
                PlainLine(icon: "clock", text: market == "us"
                    ? "Prices are the last closing prices, shown in rupees at today's exchange rate."
                    : "Prices are the last closing prices, fetched once a day.")
                // Checked 2026-11-13 (incometaxindia.gov.in, Sale of shares): Indian listed shares are long-term after 12
                // months; other assets, US shares included, after 24 months, taxed at 12.5%; short-term at the slab.
                PlainLine(icon: "plus", text: market == "us"
                    ? "US shares held more than two years count as long-term, taxed at 12.5%; sold sooner, the gain is taxed at your slab."
                    : "Shares sold after more than a year count as a long-term gain, which is taxed less than a sale within a year.")
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    func marketButton(_ id: String, _ label: String) -> some View {
        Button { market = id } label: {
            Text(label).font(.tsp(13, 700)).foregroundStyle(market == id ? Color.paper : Color.ink)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Capsule().fill(market == id ? Color.navy : .clear))
                .hoverable(.item, enabled: market != id)
        }.buttonStyle(.plain)
    }
}

struct FundsView: View {
    @EnvironmentObject var app: AppState
    @State private var holdings: [Holding] = []
    @State private var editing: EditTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Mutual funds") {
                Button { editing = EditTarget(recordId: nil, values: ["kind": "mutual_fund", "currency": "INR", "person_id": app.person.map(String.init) ?? ""]) } label: {
                    HStack { Icon(name: "plus", size: 16); Text("Add") }
                }.buttonStyle(.plainButton)
            }
            HoldingTotals(holdings: holdings, fx: nil)
            VStack(alignment: .leading) {
                if holdings.isEmpty {
                    EmptyState(icon: "funds", title: "No funds yet", detail: "Your monthly CAS brings in every fund, including 1% Club ones.")
                } else {
                    HoldingTable(holdings: holdings, fx: nil) { h in editing = EditTarget(recordId: h.id, values: EditValues.from(h)) }
                    Text("Prices are AMFI's daily NAVs.").font(.small).foregroundStyle(Color.muted).padding(.top, 10)
                }
            }.tile()
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.holding(kind: "mutual_fund"), id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            holdings = (try? await app.store.holdings(kinds: ["mutual_fund", "etf", "other"], person: app.person)) ?? []
        }
    }
}

/// Which record a form is open for (nil recordId means a new one).
struct EditTarget: Identifiable {
    let id = UUID()
    var recordId: Int?
    var values: [String: String]
}
