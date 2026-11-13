import SwiftUI
import TSPCore

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @State private var snap: PortfolioSnapshot?
    @State private var history: [NetWorthPoint] = []
    @State private var moneyIn: [Store.MonthTotal] = []
    @State private var moneyOut: [Store.MonthTotal] = []
    @State private var upcoming: [Upcoming] = []
    @State private var recentDocs: [DocumentRow] = []
    @State private var byPerson: [(Person, Double)] = []
    /// The page's width. With the menu and "Needs you" open, a 1,260-wide window leaves about 560 for Home; side-by-side
    /// tiles then squeezed amounts to one character per line, so narrow widths stack them instead.
    @State private var width: CGFloat = HomeView.lastWidth
    /// Kept between visits, so Home opens in the right layout instead of switching after its first frame.
    @MainActor static var lastWidth: CGFloat = 1_000

    struct Upcoming: Identifiable, Hashable {
        var id: String
        var icon: String
        var title: String
        var date: String
        var amount: Double?
    }

    var greetingName: String {
        app.people.first { $0.label.lowercased() == "me" }?.name.split(separator: " ").first.map(String.init) ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: greetingName.isEmpty ? "Home" : "Hi \(greetingName)") { EmptyView() }

            if let snap, snap.lines.isEmpty && snap.loans == 0 {
                EmptyState(icon: "up", title: "Nothing here yet",
                           detail: "Drop in a statement, connect a mailbox, or add things by hand on each page.",
                           actionTitle: "Upload a file") { app.screen = .upload }
                    .tile()
            }

            let pairs = width < 900, flows = width < 720
            let row = pairs ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
            let side: CGFloat? = pairs ? nil : 380
            row {
                netWorthTile.frame(maxWidth: .infinity)
                ownTile.frame(width: side).frame(maxWidth: pairs ? .infinity : nil)
            }
            (flows ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))) {
                flowTile("Money in", icon: "moneyIn", fill: .lime, values: moneyIn)
                flowTile("Money out", icon: "moneyOut", fill: .coral, values: moneyOut)
                savedTile
            }
            row {
                upcomingTile.frame(maxWidth: .infinity)
                Group {
                    if app.person == nil && app.people.count > 1 { peopleTile } else { filesTile }
                }
                .frame(width: side).frame(maxWidth: pairs ? .infinity : nil)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0; HomeView.lastWidth = $0 }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { await load() }
    }

    func load() async {
        guard let store = app.engine.store, let prices = app.engine.prices else { return }
        snap = try? await Portfolio.snapshot(store: store, prices: prices, person: app.person)
        history = (try? await store.netWorthHistory(person: app.person)) ?? []
        moneyIn = (try? await store.monthlyTotals(direction: "in", months: 6, person: app.person)) ?? []
        moneyOut = (try? await store.monthlyTotals(direction: "out", months: 6, person: app.person)) ?? []
        recentDocs = Array(((try? await store.documents(limit: 5)) ?? []).prefix(5))
        var people: [(Person, Double)] = []
        for p in app.people {
            if let s = try? await Portfolio.snapshot(store: store, prices: prices, person: p.id) { people.append((p, s.net)) }
        }
        byPerson = people
        // Dates coming up in the next 60 days.
        let today = Dates.today(), limit = Dates.addDays(today, 60) ?? today
        var items: [Upcoming] = []
        for f in (try? await store.fixedDeposits(person: app.person)) ?? [] {
            if let d = f.maturityDate, d >= today, d <= limit { items.append(.init(id: "fd\(f.id)", icon: "fd", title: "\(f.bank) FD matures", date: d, amount: f.maturityAmount ?? f.principal)) }
        }
        for p in (try? await store.insurance(person: app.person)) ?? [] {
            // A policy that has ended asks for no more premiums: none due after its end date.
            if let d = p.nextDue, d >= today, d <= limit, p.endDate.map({ d <= $0 }) ?? true {
                items.append(.init(id: "in\(p.id)", icon: "shield", title: "\(p.insurer) premium", date: d, amount: p.premium))
            }
        }
        for l in (try? await store.loans(person: app.person)) ?? [] {
            // A loan that has ended or is paid off has no more EMIs.
            if l.outstanding <= 0 || (l.endDate.map { $0 < today } ?? false) { continue }
            if let day = l.emiDay, let emi = l.emi {
                let c = Dates.calendar
                var comps = c.dateComponents([.year, .month], from: Date()); comps.day = min(day, 28)
                if var d = c.date(from: comps) {
                    if Dates.iso(d) < today { d = c.date(byAdding: .month, value: 1, to: d) ?? d }
                    // As with premiums: none due after the loan's end date.
                    if l.endDate.map({ Dates.iso(d) <= $0 }) ?? true {
                        items.append(.init(id: "ln\(l.id)", icon: "loan", title: "\(l.lender) EMI", date: Dates.iso(d), amount: emi))
                    }
                }
            }
        }
        for pr in (try? await store.properties()) ?? [] where pr.share(for: app.person) > 0 {
            if let d = pr.taxDue, d >= today, d <= limit { items.append(.init(id: "pt\(pr.id)", icon: "prop", title: "\(pr.name) property tax", date: d, amount: pr.propertyTaxYearly)) }
        }
        upcoming = items.sorted { $0.date < $1.date }
    }

    // MARK: Tiles

    var netWorthTile: some View {
        let net = snap?.net ?? 0
        let monthAgo = history.last { $0.date <= (Dates.addDays(Dates.today(), -30) ?? "") }
        let yearAgo = history.first
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                IconBox(name: "wallet", fill: .lime)
                Text("Net worth").font(.tileTitle)
                Spacer()
                Text(history.count > 1 ? "Since \(Dates.short(history.first?.date))" : "Starts today")
                    .font(.tsp(12.5, 700)).padding(.horizontal, 10).padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(Color.paper, lineWidth: 2))
            }
            Text(Money.full(net)).font(.hero).kerning(-1.5).lineLimit(1).minimumScaleFactor(0.5).padding(.top, 4)
            HStack(spacing: 8) {
                if let m = monthAgo { ChangeChip(amount: net - m.net, suffix: " this month") }
                if let y = yearAgo, y.date != monthAgo?.date {
                    let change = net - y.net
                    HStack(spacing: 5) {
                        Triangle(up: change >= 0).fill(Color.paper).frame(width: 9, height: 8)
                        Text(Money.short(abs(change)) + " since start").font(.chip)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .overlay(Capsule().strokeBorder(Color.paper, lineWidth: 2))
                }
            }
            LineChart(values: history.map(\.net).isEmpty ? [net] : history.map(\.net)).frame(height: 130).padding(.top, 10)
            if history.count > 1 {
                HStack {
                    Text(Dates.short(history.first?.date)); Spacer(); Text(Dates.short(history.last?.date))
                }
                .font(.small)
            }
        }
        .foregroundStyle(Color.paper)
        .tile(.navy, padding: 20)
    }

    var ownTile: some View {
        let groups = snap?.groups ?? []
        let colors: [Color] = [.navy, .lime, .coral, .ink, .paper]
        let total = max(groups.map(\.value).reduce(0, +), 1)
        let icons = ["Property": "prop", "Funds and stocks": "chartUp", "Savings": "bank", "Gold and silver": "gold", "Insurance": "shield"]
        return VStack(alignment: .leading, spacing: 14) {
            TileHeader(icon: "pie", title: "You own")
            HStack(spacing: 14) {
                ZStack {
                    Donut(parts: groups.enumerated().map { ($0.element.value, colors[$0.offset % colors.count]) })
                    Text(Money.short(snap?.assets ?? 0)).font(.tsp(16, 800))
                }
                .frame(width: 124, height: 124)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { i, g in
                        HStack(spacing: 8) {
                            IconBox(name: icons[g.name] ?? "hold", fill: colors[i % colors.count], size: 28, radius: 8)
                            Text(g.name).font(.tsp(13, 600)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(Int((g.value / total * 100).rounded()))%").font(.tsp(13, 800))
                        }
                    }
                    if groups.isEmpty { Text("Nothing yet").font(.small).foregroundStyle(Color.muted) }
                }
            }
            HStack(spacing: 10) {
                Icon(name: "minus", size: 20, weight: 2.4)
                Text("You owe").font(.bodyStrong)
                Spacer()
                Text(Money.full(snap?.loans ?? 0)).font(.tsp(16, 800))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .outlined(14, fill: .coral)
            .hoverable(.tile).onTapGesture { app.screen = .loans }
        }
        .tile()
    }

    func flowTile(_ title: String, icon: String, fill: Color, values: [Store.MonthTotal]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Icon(name: icon, size: 18, weight: 2.4).frame(width: 34, height: 34).background(Circle().fill(Color.paper))
                    .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                Text(title).font(.tsp(15, 800))
                Spacer()
                Chip(text: Dates.monthLabel(values.last?.month ?? Dates.monthKey(Date())), size: 12)
            }
            Text(Money.full(values.last?.total ?? 0)).font(.tileNumber).kerning(-0.6).lineLimit(1).minimumScaleFactor(0.6)
            MonthBars(values: values.map(\.total), labels: values.map { Dates.monthLabel($0.month) })
        }
        .tile(fill, padding: 16)
        .hoverable(.tile).onTapGesture { app.screen = title == "Money in" ? .income : .spending }
    }

    var savedTile: some View {
        let inM = moneyIn.last?.total ?? 0, outM = moneyOut.last?.total ?? 0
        let saved = inM - outM
        let share = inM > 0 ? max(0, min(1, saved / inM)) : 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Icon(name: "coins", size: 18).foregroundStyle(Color.paper).frame(width: 34, height: 34)
                    .background(Circle().fill(Color.navy)).overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                Text("Saved").font(.tsp(15, 800))
                Spacer()
                Chip(text: Dates.monthLabel(Dates.monthKey(Date())), size: 12)
            }
            Text(Money.full(saved)).font(.tileNumber).kerning(-0.6).lineLimit(1).minimumScaleFactor(0.6)
            BlockMeter(fraction: share).padding(.top, 10)
            Text("\(Int((share * 100).rounded()))% kept").font(.tsp(12.5, 800))
        }
        .tile(padding: 16)
    }

    var upcomingTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            TileHeader(icon: "cal", title: "Coming up", iconFill: .lime) { Chip(text: "60 days", size: 12) }
                .padding(.bottom, 6)
            if upcoming.isEmpty {
                Text("No dates in the next 60 days.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 8)
            }
            ForEach(upcoming.prefix(6)) { u in
                ListRow {
                    IconBox(name: u.icon, fill: .paper, size: 32, radius: 9)
                    Text(u.title).font(.bodyStrong).lineLimit(1)
                    Spacer(minLength: 4)
                    if let a = u.amount { Text(Money.full(a)).font(.tsp(13, 800)).lineLimit(1).fixedSize() }
                    let days = Dates.daysBetween(Dates.today(), u.date) ?? 0
                    Chip(text: Self.when(days, u.date), fill: days <= 7 ? .coral : .paper, size: 12).fixedSize()
                }
            }
        }
        .tile()
    }

    /// "Today", "Tomorrow", "In 3 days" within a week; the date after that.
    static func when(_ days: Int, _ date: String) -> String {
        switch days {
        case ...0: "Today"
        case 1: "Tomorrow"
        case 2...7: "In \(days) days"
        default: Dates.short(date)
        }
    }

    var peopleTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            TileHeader(icon: "people", title: "Each person").padding(.bottom, 6)
            ForEach(byPerson, id: \.0.id) { p, net in
                ListRow {
                    IconBox(name: "person", fill: .paper, size: 32, radius: 9)
                    Text(p.label).font(.bodyStrong).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Money.short(net)).font(.tsp(14, 800)).lineLimit(1).fixedSize()
                }
                .contentShape(Rectangle())
                .hoverable().onTapGesture { app.person = p.id }
            }
        }
        .tile()
    }

    var filesTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            TileHeader(icon: "doc", title: "Latest files").padding(.bottom, 6)
            if recentDocs.isEmpty { Text("No files yet.").font(.small).foregroundStyle(Color.muted) }
            ForEach(recentDocs) { d in
                ListRow {
                    DocStatusBadge(status: d.status)
                    Text(d.fileName).font(.tsp(13, 600)).lineLimit(1)
                    Spacer()
                    AsOf(date: String(d.addedAt.prefix(10)))
                }
            }
        }
        .tile()
    }
}

struct DocStatusBadge: View {
    let status: String
    var body: some View {
        switch status {
        case "done", "stored": DoneBadge()
        case "not_sure": NotSureBadge()
        case "locked", "failed": AlertBadge()
        default: Icon(name: "clock", size: 16).frame(width: 20, height: 20)
        }
    }
}
