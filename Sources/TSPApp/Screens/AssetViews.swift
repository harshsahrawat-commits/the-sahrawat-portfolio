import SwiftUI
import TSPCore

struct AddButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack { Icon(name: "plus", size: 16); Text("Add") } }.buttonStyle(.plainButton)
    }
}

/// Default values for a new record: the person currently shown.
@MainActor func newValues(_ app: AppState, _ extra: [String: String] = [:]) -> [String: String] {
    var v = extra
    if let p = app.person { v["person_id"] = String(p) }
    return v
}

// MARK: - Bank accounts

struct BanksView: View {
    @EnvironmentObject var app: AppState
    @State private var accounts: [BankAccountRow] = []
    @State private var selected: Int?
    @State private var txns: [BankTransaction] = []
    @State private var editing: EditTarget?
    @State private var balanceFor: BankAccountRow?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Bank accounts") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "bank"])) } }
            HStack(spacing: 20) {
                Stat(label: "In all accounts", value: Money.full(accounts.compactMap(\.balance).reduce(0, +)), big: true).tile(.lime)
                Stat(label: "Money in this month", value: Money.full(accounts.compactMap(\.monthIn).reduce(0, +)), big: true).tile()
                Stat(label: "Money out this month", value: Money.full(accounts.compactMap(\.monthOut).reduce(0, +)), big: true).tile()
            }
            if accounts.isEmpty {
                EmptyState(icon: "bank", title: "No bank accounts yet", detail: "Upload a bank statement, or add an account and its balance by hand.").tile()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20)], spacing: 20) {
                ForEach(accounts) { a in accountCard(a) }
            }
            if let sel = selected, let a = accounts.first(where: { $0.id == sel }) {
                VStack(alignment: .leading, spacing: 6) {
                    TileHeader(icon: "flow", title: "\(a.institution) \(a.masked)") { Chip(text: "Latest \(txns.count)", size: 12) }.padding(.bottom, 6)
                    TransactionList(transactions: txns)
                }.tile()
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.bankAccount, id: t.recordId, values: t.values).environmentObject(app) }
        .sheet(item: $balanceFor) { a in
            RecordEditor(spec: RecordSpec(table: "balances", title: "Balance", fields: Specs.balance.fields, fixed: ["account_id": .number(Double(a.id))]),
                         values: ["as_of": EditValues.dmy(Dates.today())]).environmentObject(app)
        }
        .task(id: "\(app.refresh)-\(app.person ?? 0)-\(selected ?? 0)") {
            accounts = (try? await app.store.bankAccounts(person: app.person)) ?? []
            if selected == nil { selected = accounts.first?.id }
            if let s = selected { txns = (try? await app.store.transactions(account: s, person: nil, limit: 100)) ?? [] }
        }
    }

    func accountCard(_ a: BankAccountRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconBox(name: a.kind == "cash" ? "wallet" : "bank", fill: selected == a.id ? .lime : .navy)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.institution).font(.bodyStrong).lineLimit(1)
                    HStack(spacing: 6) {
                        Text([a.name, a.masked].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.small).foregroundStyle(Color.muted)
                        OwnerLabel(personId: a.personId)
                    }
                }
                Spacer()
                Menu {
                    Button("Update balance") { balanceFor = a }
                    Button("Edit account") {
                        Task {
                            if let acc = try? await app.store.accounts().first(where: { $0.id == a.id }) {
                                editing = EditTarget(recordId: a.id, values: EditValues.from(acc))
                            }
                        }
                    }
                } label: { Icon(name: "edit", size: 16) }.menuStyle(.borderlessButton).frame(width: 30)
            }
            Text(a.balance.map { Money.full($0) } ?? "No balance yet").font(.cardNumber)
            HStack {
                AsOf(date: a.asOf)
                Spacer()
                if let i = a.monthIn, i > 0 { Chip(text: "+" + Money.short(i), fill: .lime, size: 11) }
                if let o = a.monthOut, o > 0 { Chip(text: "−" + Money.short(o), fill: .coral, size: 11) }
            }
        }
        .card(selected == a.id ? .paper : .paper, padding: 16)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.ink, lineWidth: selected == a.id ? 3 : 0))
        .contentShape(Rectangle())
        .hoverable(.tile).onTapGesture { selected = a.id }
    }
}

/// Transactions with category and "not sure" marks.
struct TransactionList: View {
    @EnvironmentObject var app: AppState
    let transactions: [BankTransaction]
    var showCategoryMenu = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if transactions.isEmpty { Text("No transactions yet.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 8) }
            ForEach(transactions) { t in
                ListRow {
                    Text(Dates.short(t.date)).font(.tsp(12.5, 700)).frame(width: 70, alignment: .leading)
                    if t.notSure { NotSureBadge() }
                    Text(t.description).font(.tsp(13, 600)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    OwnerLabel(personId: t.personId)
                    if showCategoryMenu { CategoryMenu(transaction: t) } else if let c = t.category { Chip(text: c, size: 11) }
                    Text((t.direction == "in" ? "+" : "−") + Money.full(t.amount, paise: true))
                        .font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(t.direction == "in" ? Color.lime.opacity(0.0) : .clear))
                }
            }
        }
    }
}

/// Lets Harsh fix a category; the app remembers it for similar transactions.
struct CategoryMenu: View {
    @EnvironmentObject var app: AppState
    let transaction: BankTransaction

    var body: some View {
        let options = (transaction.direction == "in" ? Categorizer.incomeCategories : Categorizer.spendingCategories) + ["Transfer"]
        Menu {
            ForEach(options, id: \.self) { c in
                Button(c) {
                    app.perform("Saved. Similar ones changed too.") {
                        _ = try await app.engine.setCategory(transaction: transaction, category: c, rememberSimilar: true)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(transaction.category ?? "Other").font(.tsp(11.5, 800))
                if transaction.categoryBy == "guess" { Text("?").font(.tsp(11.5, 800)) }
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(transaction.categoryBy == "you" ? Color.lime : Color.paper))
            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
            .foregroundStyle(Color.ink)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverable(.tile)
        .fixedSize()
    }
}

// MARK: - Fixed deposits

struct DepositsView: View {
    @EnvironmentObject var app: AppState
    @State private var fds: [FixedDeposit] = []
    @State private var editing: EditTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Fixed deposits") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["payout": "cumulative"])) } }
            HStack(spacing: 20) {
                Stat(label: "Put in", value: Money.full(fds.map(\.principal).reduce(0, +)), big: true).tile()
                Stat(label: "Worth today", value: Money.full(fds.map { $0.valueToday() }.reduce(0, +)), big: true).tile(.lime)
                Stat(label: "At maturity", value: Money.full(fds.map { $0.maturityAmount ?? $0.principal }.reduce(0, +)), big: true).tile()
            }
            VStack(alignment: .leading, spacing: 0) {
                if fds.isEmpty { EmptyState(icon: "fd", title: "No fixed deposits yet", detail: "Add one by hand or upload the FD receipt.") }
                else {
                    ColumnHeader(titles: [("Bank", nil, .leading), ("Put in", 120, .trailing), ("Rate", 70, .trailing), ("Matures", 110, .trailing),
                                          ("At maturity", 130, .trailing), ("Time left", 190, .leading)])
                }
                ForEach(fds) { f in
                    ListRow {
                        HStack(spacing: 8) { IconBox(name: "fd", fill: .paper, size: 32, radius: 9); Text(f.bank).font(.bodyStrong); OwnerLabel(personId: f.personId) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(Money.full(f.principal)).font(.tsp(14, 700)).frame(width: 120, alignment: .trailing)
                        Text(f.rate.map { Money.percent($0, digits: 2) } ?? "—").font(.tsp(14, 600)).frame(width: 70, alignment: .trailing)
                        Text(Dates.short(f.maturityDate)).font(.tsp(14, 600)).frame(width: 110, alignment: .trailing)
                        Text(Money.full(f.maturityAmount ?? f.principal)).font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        timeLeft(f).frame(width: 190, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { editing = EditTarget(recordId: f.id, values: EditValues.from(f)) }
                }
            }.tile()
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.fd, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { fds = (try? await app.store.fixedDeposits(person: app.person)) ?? [] }
    }

    @ViewBuilder func timeLeft(_ f: FixedDeposit) -> some View {
        if let start = f.startDate, let end = f.maturityDate, let total = Dates.daysBetween(start, end), total > 0,
           let left = Dates.daysBetween(Dates.today(), end) {
            HStack(spacing: 8) {
                BlockMeter(fraction: Double(total - max(left, 0)) / Double(total)).frame(width: 110).scaleEffect(y: 0.7)
                Text(left <= 0 ? "Done" : "\(left) d").font(.tsp(12, 800))
            }
        } else { Text("—") }
    }
}

// MARK: - PPF

/// PPF, laid out the way every page will fill the screen (Harsh, 2026-11-12: "utilize all the white space ... with a mix of
/// diagrams, icons, and written content"): headline numbers, one picture that explains the page, what it means in plain
/// words, the details, and each person.
struct PPFView: View {
    @EnvironmentObject var app: AppState
    @State private var accounts: [PPFAccount] = []
    @State private var editing: EditTarget?

    static let yearlyLimit = 150_000.0

    var body: some View {
        let total = accounts.map(\.balance).reduce(0, +)
        let putIn = accounts.compactMap(Self.thisYear).reduce(0, +)
        // The yearly limit is per person, across all their PPF accounts. A person with an account whose deposit this
        // year isn't known is left out of "room left", rather than counted as having put in nothing.
        let owners = Dictionary(grouping: accounts) { $0.personId ?? -1 }
        let known = owners.values.filter { $0.allSatisfy { Self.thisYear($0) != nil } }
        let room = known.map { max(Self.yearlyLimit - $0.compactMap(Self.thisYear).reduce(0, +), 0) }.reduce(0, +)
        let someUnknown = known.count < owners.count
        let soonest = accounts.compactMap(\.maturityDate).min()
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "PPF") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app)) } }
            if accounts.isEmpty {
                EmptyState(icon: "ppf", title: "No PPF accounts yet", detail: "Add one by hand or upload its passbook.").tile()
            } else {
                // 1. Headline numbers.
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "In all PPF accounts", value: Money.full(total), big: true).frame(maxWidth: .infinity, alignment: .leading).tile(.lime)
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "Put in this year", value: Money.full(putIn), big: true)
                        BlockMeter(fraction: min(putIn / (Self.yearlyLimit * Double(max(owners.count, 1))), 1), fill: .navy)
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "First to mature", value: soonest.map { Dates.short($0) } ?? "Not known", big: true)
                        if let soonest { Chip(text: Self.until(soonest), fill: .lime, size: 12) }
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                // 2. The picture and 3. what it means.
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 18) {
                        TileHeader(icon: "cal", title: "Fifteen years, one block a year")
                        ForEach(accounts) { a in YearBlocks(account: a) }
                        HStack(spacing: 14) {
                            Legend(fill: .navy, text: "Done")
                            Legend(fill: .lime, text: "This year")
                            Legend(fill: .paper, text: "To come")
                        }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "plus", text: (known.isEmpty
                            ? "This year's deposits aren't known yet."
                            : room > 0
                                ? "\(Money.full(room)) more can go in before \(Dates.short(Dates.financialYear().end))."
                                : "This year's limit has all gone in.")
                            + " Each person can put in up to \(Money.full(Self.yearlyLimit)) a year, across all their PPF accounts."
                            + (someUnknown && !known.isEmpty ? " People with an account whose deposit this year isn't known are left out." : ""))
                        if let soonest {
                            let due = Self.until(soonest) == "already due"
                            PlainLine(icon: "clock", text: due
                                ? "The first account reached its end date on \(Dates.short(soonest)). Its money can be taken out now, or kept in for five more years at a time."
                                : "The first account matures on \(Dates.short(soonest)), \(Self.until(soonest)). Then the money can be taken out, or kept in for five more years at a time.")
                        }
                        PlainLine(icon: "lock", text: "Before an account matures, its money stays in. Part of it can be taken out from the seventh year.")
                        // Checked 2026-11-12: deductions such as 80C aren't allowed under the new tax regime (incometax.gov.in,
                        // Common ITR Filing FAQs); the interest and the maturity amount stay tax-free under both.
                        PlainLine(icon: "shield", text: "The interest and the money at the end are free of income tax. What you put in lowers your tax only if you file under the old tax regime.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
                // 4. The details.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                    ForEach(accounts) { a in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                IconBox(name: "ppf")
                                Text(a.institution).font(.bodyStrong)
                                OwnerLabel(personId: a.personId)
                                Spacer()
                            }
                            Text(Money.full(a.balance)).font(.cardNumber)
                            HStack { AsOf(date: a.asOf); Spacer(); if let m = a.maturityDate { Chip(text: "Matures \(Dates.short(m))", size: 11) } }
                            if let d = Self.thisYear(a) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Put in this year: \(Money.full(d)) of \(Money.full(Self.yearlyLimit))").font(.small)
                                    BlockMeter(fraction: min(d / Self.yearlyLimit, 1), fill: .navy)
                                }
                            }
                        }
                        .card(padding: 16)
                        .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: a.id, values: EditValues.from(a)) }
                    }
                }
                // 5. Each person.
                if app.person == nil && app.people.count > 1 {
                    VStack(alignment: .leading, spacing: 12) {
                        TileHeader(icon: "people", title: "Each person")
                        HStack(spacing: 14) {
                            ForEach(app.people) { p in
                                let mine = accounts.filter { $0.personId == p.id }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) { Icon(name: "person", size: 15); Text(p.label).font(.bodyStrong) }
                                    if mine.isEmpty {
                                        Text("No PPF account").font(.small).foregroundStyle(Color.muted)
                                    } else {
                                        Text(Money.full(mine.map(\.balance).reduce(0, +))).font(.cardNumber)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .card(padding: 14)
                            }
                        }
                    }.tile()
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.ppf, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { accounts = (try? await app.store.ppfAccounts(person: app.person)) ?? [] }
    }

    /// What an account's last statement says was put in this financial year, but only when that statement is from this
    /// financial year: after 1 April, a passbook last read in March shows last year's deposits.
    static func thisYear(_ a: PPFAccount) -> Double? {
        guard let d = a.depositedThisYear, let asOf = a.asOf, asOf >= Dates.financialYear().start else { return nil }
        return d
    }

    /// "in 4 years 4 months", "in 3 months", "next month", "this month", "already due". Calendar months, so a date early
    /// next month is "next month", not "this month".
    static func until(_ iso: String) -> String {
        guard let end = Dates.parseISO(iso) else { return "" }
        let cal = Dates.calendar, today = cal.startOfDay(for: Date())
        if end < today { return "already due" }
        if cal.isDate(end, equalTo: today, toGranularity: .month) { return "this month" }
        let c = cal.dateComponents([.year, .month], from: today, to: end)
        let y = c.year ?? 0, m = c.month ?? 0
        if y == 0 && m == 0 { return "next month" }
        var parts: [String] = []
        if y > 0 { parts.append("\(y) year\(y == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) month\(m == 1 ? "" : "s")") }
        return "in " + parts.joined(separator: " ")
    }
}

/// One block per year of a PPF account's fifteen years: done, this year, to come.
struct YearBlocks: View {
    @EnvironmentObject var app: AppState
    let account: PPFAccount

    /// A financial year by the calendar year it starts in (April to March).
    static func fyStart(_ d: Date) -> Int {
        let c = Dates.calendar.dateComponents([.year, .month], from: d)
        let y = c.year ?? 0
        return (c.month ?? 4) >= 4 ? y : y - 1
    }

    var body: some View {
        let thisFY = Dates.calendar.component(.year, from: Dates.parseISO(Dates.financialYear().start) ?? Date())
        // The fifteen years run from the year after the one it was opened in; without an opening date, back from maturity.
        let openedFY = account.openedOn.flatMap(Dates.parseISO).map(Self.fyStart)
        let maturityYear = account.maturityDate.flatMap(Dates.parseISO).map { Dates.calendar.component(.year, from: $0) }
            ?? openedFY.map { $0 + 16 }
        let firstFYFromOpening = openedFY.map { $0 + 1 }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(account.institution).font(.bodyStrong)
                OwnerLabel(personId: account.personId)
            }
            if let maturityYear {
                let firstFY = firstFYFromOpening ?? maturityYear - 15
                HStack(spacing: 4) {
                    ForEach(0..<15, id: \.self) { i in
                        let fy = firstFY + i
                        RoundedRectangle(cornerRadius: 5)
                            .fill(fy < thisFY ? Color.navy : (fy == thisFY ? Color.lime : Color.paper))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.ink, lineWidth: 2))
                            .frame(height: 30)
                            .help("\(fy)-\(String(fy + 1).suffix(2))")
                    }
                }
                HStack {
                    Text(String(firstFY)).font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                    Spacer()
                    Text("Matures " + String(maturityYear)).font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                }
            } else {
                Text("Add the opening or maturity date to see its fifteen years.").font(.small).foregroundStyle(Color.muted)
            }
        }
    }
}

/// A small colour key.
struct Legend: View {
    let fill: Color
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 4).fill(fill).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.ink, lineWidth: 2)).frame(width: 16, height: 16)
            Text(text).font(.small)
        }
    }
}

/// One plain-words line with its icon.
struct PlainLine: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(name: icon, size: 16).frame(width: 30, height: 30).outlined(9)
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Gold and silver

struct MetalsView: View {
    @EnvironmentObject var app: AppState
    @State private var items: [MetalItem] = []
    @State private var funds: [Holding] = []
    @State private var editing: EditTarget?

    var body: some View {
        let physical = items.compactMap { $0.value ?? $0.cost }.reduce(0, +)
        let viaFunds = funds.compactMap(\.value).reduce(0, +)
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Gold and silver") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["metal": "gold", "form": "jewellery"])) } }
            HStack(spacing: 20) {
                Stat(label: "All gold and silver", value: Money.full(physical + viaFunds), big: true).tile(.lime)
                Stat(label: "Physical", value: Money.full(physical), big: true).tile()
                Stat(label: "Through funds", value: Money.full(viaFunds), big: true).tile()
            }
            VStack(alignment: .leading, spacing: 0) {
                TileHeader(icon: "gold", title: "Physical", iconFill: .lime).padding(.bottom, 8)
                if items.isEmpty { Text("Nothing added yet. Add jewellery, coins or bars by hand.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 6) }
                ForEach(items) { m in
                    ListRow {
                        Chip(text: m.metal == "gold" ? "Gold" : "Silver", fill: m.metal == "gold" ? .lime : .paper, size: 11)
                        Text(m.description ?? m.form.capitalized).font(.bodyStrong).frame(maxWidth: .infinity, alignment: .leading)
                        OwnerLabel(personId: m.personId)
                        Text(m.grams.map { "\(Money.units($0)) g" } ?? "—").font(.tsp(14, 600)).frame(width: 80, alignment: .trailing)
                        Text(m.purity ?? "").font(.tsp(13, 600)).frame(width: 60, alignment: .trailing)
                        Text(Money.full(m.value ?? m.cost ?? 0)).font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        AsOf(date: m.valueDate).frame(width: 80, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { editing = EditTarget(recordId: m.id, values: EditValues.from(m)) }
                }
            }.tile()
            VStack(alignment: .leading, spacing: 0) {
                TileHeader(icon: "funds", title: "Through funds and bonds").padding(.bottom, 8)
                Text("These live on the Mutual funds and Stocks pages and are counted once in every total.")
                    .font(.small).foregroundStyle(Color.muted).padding(.bottom, 6)
                ForEach(funds) { h in
                    ListRow {
                        Chip(text: h.metal == "gold" ? "Gold" : "Silver", fill: .ink, textColor: .paper, size: 11)
                        Text(h.name).font(.bodyStrong).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        OwnerLabel(personId: h.personId)
                        Text(Money.full(h.value ?? 0)).font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        AsOf(date: h.valueDate).frame(width: 80, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { app.screen = h.kind == "mutual_fund" || h.kind == "etf" ? .funds : .stocks }
                }
            }.tile()
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.metal, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            items = (try? await app.store.metals(person: app.person)) ?? []
            funds = (try? await app.store.metalFunds(person: app.person)) ?? []
        }
    }
}

// MARK: - Insurance

struct InsuranceView: View {
    @EnvironmentObject var app: AppState
    @State private var policies: [InsurancePolicy] = []
    @State private var editing: EditTarget?

    static let icons = ["life": "shield", "term": "shield", "health": "pulse", "vehicle": "right", "home": "home", "other": "doc"]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Insurance") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "health", "frequency": "yearly"])) } }
            HStack(spacing: 20) {
                Stat(label: "Total cover", value: Money.short(policies.compactMap(\.sumAssured).reduce(0, +)), big: true).tile(.lime)
                Stat(label: "Premiums a year", value: Money.full(policies.map(yearlyPremium).reduce(0, +)), big: true).tile()
                Stat(label: "Policies", value: "\(policies.count)", big: true).tile()
            }
            VStack(alignment: .leading, spacing: 0) {
                if policies.isEmpty { EmptyState(icon: "shield", title: "No policies yet", detail: "Add one by hand or upload the policy document.") }
                else {
                    ColumnHeader(titles: [("Policy", nil, .leading), ("Cover", 120, .trailing), ("Premium", 150, .trailing), ("Next due", 130, .trailing), ("Ends", 100, .trailing)])
                }
                ForEach(policies) { p in
                    ListRow {
                        HStack(spacing: 8) {
                            IconBox(name: Self.icons[p.kind] ?? "shield", fill: .paper, size: 32, radius: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.insurer).font(.bodyStrong)
                                HStack(spacing: 6) { Chip(text: p.kind.capitalized, size: 11); OwnerLabel(personId: p.personId) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(p.sumAssured.map { Money.short($0) } ?? "—").font(.tsp(14, 800)).frame(width: 120, alignment: .trailing)
                        Text(p.premium.map { Money.full($0) + " " + freq(p.frequency) } ?? "—").font(.tsp(13, 600)).frame(width: 150, alignment: .trailing)
                        due(p.nextDue).frame(width: 130, alignment: .trailing)
                        Text(Dates.short(p.endDate)).font(.tsp(13, 600)).frame(width: 100, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { editing = EditTarget(recordId: p.id, values: EditValues.from(p)) }
                }
            }.tile()
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.insurance, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { policies = (try? await app.store.insurance(person: app.person)) ?? [] }
    }

    func yearlyPremium(_ p: InsurancePolicy) -> Double {
        guard let premium = p.premium else { return 0 }
        switch p.frequency { case "monthly": return premium * 12; case "quarterly": return premium * 4; case "half_yearly": return premium * 2; case "single": return 0; default: return premium }
    }
    func freq(_ f: String?) -> String {
        switch f { case "monthly": "a month"; case "quarterly": "a quarter"; case "half_yearly": "per 6 months"; case "single": "once"; default: "a year" }
    }
    @ViewBuilder func due(_ d: String?) -> some View {
        if let d, let days = Dates.daysBetween(Dates.today(), d) {
            Chip(text: days < 0 ? "Overdue" : (days <= 30 ? "In \(days) d" : Dates.short(d)), fill: days <= 30 ? .coral : .paper, size: 11)
        } else { Text("—") }
    }
}

// MARK: - Loans

struct LoansView: View {
    @EnvironmentObject var app: AppState
    @State private var loans: [Loan] = []
    @State private var properties: [Property] = []
    @State private var unread: Set<Int> = []   // loans with an open "amount couldn't be read" note
    @State private var editing: EditTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Loans") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "home"])) } }
            HStack(spacing: 20) {
                Stat(label: "Still to pay", value: Money.full(loans.map(\.outstanding).reduce(0, +)), big: true).tile(.coral)
                Stat(label: "Monthly payments", value: Money.full(loans.compactMap(\.emi).reduce(0, +)), big: true).tile()
                Stat(label: "Loans", value: "\(loans.count)", big: true).tile()
            }
            if loans.isEmpty { EmptyState(icon: "loan", title: "No loans", detail: "Add one by hand or upload a loan statement.").tile() }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20)], spacing: 20) {
                ForEach(loans) { l in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            IconBox(name: "loan", fill: .coral)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.lender).font(.bodyStrong)
                                HStack(spacing: 6) { Chip(text: l.kind.capitalized, size: 11); OwnerLabel(personId: l.personId) }
                            }
                            Spacer()
                        }
                        // 0 with an open "couldn't be read" note means the amount wasn't read, not that the loan is repaid.
                        let notRead = l.outstanding == 0 && unread.contains(l.id)
                        if notRead {
                            Text("Amount owed not read").font(.bodyStrong)
                            Text("Tap to fill it in.").font(.small).foregroundStyle(Color.muted)
                        } else {
                            Text(Money.full(l.outstanding)).font(.cardNumber)
                        }
                        if !notRead, let p = l.principal, p > 0 {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Repaid \(Int(((p - l.outstanding) / p * 100).rounded()))% of \(Money.short(p))").font(.small)
                                BlockMeter(fraction: max(0, min(1, (p - l.outstanding) / p)), fill: .navy)
                            }
                        }
                        HStack(spacing: 8) {
                            if let e = l.emi { Chip(text: "\(Money.full(e)) a month", size: 11) }
                            if let r = l.rate { Chip(text: Money.percent(r, digits: 2), size: 11) }
                            if let end = l.endDate { Chip(text: "Ends \(Dates.short(end))", size: 11) }
                            if let pid = l.propertyId, let p = properties.first(where: { $0.id == pid }) { Chip(text: p.name, fill: .navy, textColor: .paper, icon: "prop", size: 11) }
                        }
                        AsOf(date: l.asOf)
                    }
                    .card(padding: 16)
                    .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: l.id, values: EditValues.from(l)) }
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.loan(properties: properties), id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            loans = (try? await app.store.loans(person: app.person)) ?? []
            properties = (try? await app.store.properties()) ?? []
            unread = Set(((try? await app.store.openReviews()) ?? []).filter { $0.entityTable == "loans" }.compactMap(\.entityId))
        }
    }
}
