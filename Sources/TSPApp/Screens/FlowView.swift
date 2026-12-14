import SwiftUI
import TSPCore

/// Income (money in) or Spending (money out): by month, by category, and the transactions behind each number.
struct FlowView: View {
    @EnvironmentObject var app: AppState
    let direction: String
    @State private var months: [Store.MonthTotal] = []
    @State private var selected: Int = 11
    @State private var categories: [Store.CategoryTotal] = []
    @State private var labels: [Store.LabelTotal] = []
    @State private var category: String?
    @State private var txns: [BankTransaction] = []

    var isIncome: Bool { direction == "in" }

    var body: some View {
        let month = months.indices.contains(selected) ? months[selected].month : Dates.monthKey(Date())
        let total = categories.map(\.total).reduce(0, +)
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: isIncome ? "Income" : "Spending") { Chip(text: Dates.monthYearLabel(month), icon: "cal") }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Icon(name: isIncome ? "moneyIn" : "moneyOut", size: 18, weight: 2.4).frame(width: 34, height: 34)
                            .background(Circle().fill(Color.paper)).overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                        Text(isIncome ? "Money in" : "Money out").font(.tsp(15, 800))
                        Spacer()
                        // The big number is the month picked below, so the label names that month.
                        Text(months.indices.contains(selected) ? Dates.monthYearLabel(months[selected].month) : "").font(.small)
                    }
                    Text(Money.full(months.indices.contains(selected) ? months[selected].total : 0)).font(.hero).kerning(-1.2)
                    MonthBars(values: months.map(\.total), labels: months.map { String(Dates.monthLabel($0.month).prefix(3)) }, height: 90,
                              selected: selected) { i in selected = i; category = nil }
                }
                .tile(isIncome ? .lime : .coral, padding: 20)
                VStack(alignment: .leading, spacing: 10) {
                    TileHeader(icon: "pie", title: "By kind")
                    if categories.isEmpty { Text("Nothing this month.").font(.small).foregroundStyle(Color.muted) }
                    ForEach(categories, id: \.category) { c in
                        Button { category = category == c.category ? nil : c.category } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(c.category).font(.tsp(13.5, category == c.category ? 800 : 650))
                                    Spacer()
                                    Text(Money.full(c.total)).font(.tsp(13.5, 800))
                                }
                                ShareBar(fraction: total > 0 ? c.total / total : 0, fill: category == c.category ? .lime : .navy)
                                // Harsh's labels in Everyone's view, each with its total under its category (Harsh, 14
                                // December 2026, "A"). Part of the category's total above, not added to it.
                                ForEach(labels.filter { $0.category == c.category }, id: \.label) { l in
                                    HStack(spacing: 6) {
                                        Icon(name: "tag", size: 12, weight: 2.4)
                                        Text(l.label).font(.tsp(12.5, 650)).lineLimit(1)
                                        Spacer()
                                        Text(Money.full(l.total)).font(.tsp(12.5, 750))
                                    }
                                    .padding(.leading, 14)
                                }
                            }
                            .contentShape(Rectangle())
                            .hoverable()
                        }.buttonStyle(.plain)
                    }
                }
                .tile()
                .frame(width: 360)
            }
            VStack(alignment: .leading, spacing: 6) {
                TileHeader(icon: "flow", title: category ?? "All transactions") {
                    if category != nil { Button("Show all") { category = nil }.buttonStyle(.smallPlain) }
                }.padding(.bottom, 6)
                Text("Tap a kind to change it. The app remembers your choice for similar ones.").font(.small).foregroundStyle(Color.muted).padding(.bottom, 4)
                TransactionList(transactions: txns.filter { category == nil || ($0.category ?? (isIncome ? "Other income" : "Other")) == category })
            }.tile()
        }
        .task(id: "\(app.refresh)-\(app.person ?? 0)-\(selected)-\(direction)") {
            months = (try? await app.store.monthlyTotals(direction: direction, months: 12, person: app.person)) ?? []
            let m = months.indices.contains(selected) ? months[selected].month : Dates.monthKey(Date())
            categories = (try? await app.store.categoryTotals(direction: direction, month: m, person: app.person)) ?? []
            labels = app.person == nil ? ((try? await app.store.labelTotals(direction: direction, month: m, person: nil)) ?? []) : []
            txns = ((try? await app.store.transactions(direction: direction, month: m, person: app.person)) ?? []).filter { !$0.isTransfer }
        }
    }
}
