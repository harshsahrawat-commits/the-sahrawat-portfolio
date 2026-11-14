import SwiftUI
import TSPCore

// Parts shared by the pages laid out like PPF (Harsh, 2026-11-12: "utilize all the white space ... with a mix of
// diagrams, icons, and written content"; 2026-11-13: "The frontend changes look good."): headline numbers, one picture
// that explains the page, what it means in plain words, the details, and each person.

/// Each family member's figure, shown on "Everyone" when the family has more than one person.
struct EachPersonTile: View {
    @EnvironmentObject var app: AppState
    /// Shown for a person with nothing on this page, e.g. "No fixed deposit".
    let empty: String
    /// A person's figure, or nil when they have none.
    let value: (Int) -> String?

    var body: some View {
        if app.person == nil && app.people.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                TileHeader(icon: "people", title: "Each person")
                HStack(spacing: 14) {
                    ForEach(app.people) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) { Icon(name: "person", size: 15); Text(p.label).font(.bodyStrong) }
                            // One line, shrinking to fit, so an amount never breaks in the middle when the family is large.
                            if let v = value(p.id) { Text(v).font(.cardNumber).lineLimit(1).minimumScaleFactor(0.6) }
                            else { Text(empty).font(.small).foregroundStyle(Color.muted) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(padding: 14)
                    }
                }
            }.tile()
        }
    }
}

/// A bar from a start date to an end date, filled up to today: how far along a deposit or a loan is.
struct TimeTrack: View {
    let start: String?
    let end: String?
    var fill: Color = .navy

    /// How far along, from 0 to 1, or nil when the dates aren't known.
    static func fraction(_ start: String?, _ end: String?) -> Double? {
        guard let start, let end, let total = Dates.daysBetween(start, end), total > 0,
              let gone = Dates.daysBetween(start, Dates.today()) else { return nil }
        return min(max(Double(gone) / Double(total), 0), 1)
    }

    var body: some View {
        let f = Self.fraction(start, end) ?? 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.paper)
                Capsule().fill(fill).frame(width: f > 0 ? max(16, g.size.width * f) : 0)
                Capsule().strokeBorder(Color.ink, lineWidth: 2)
            }
        }
        .frame(height: 18)
        .help(Self.fraction(start, end).map { "\(Int(($0 * 100).rounded()))% of the way" } ?? "Dates not known")
    }
}

/// Bars whose lengths compare amounts, longest first.
struct AmountBars: View {
    struct Item: Identifiable {
        let id: Int
        let label: String
        let personId: Int?
        let amount: Double
        let fill: Color
    }
    let items: [Item]
    /// The amounts are in dollars.
    var dollars = false

    var body: some View {
        let top = max(items.map(\.amount).max() ?? 1, 1)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(items.sorted { $0.amount > $1.amount }) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(item.label).font(.bodyStrong).lineLimit(1)
                        OwnerLabel(personId: item.personId)
                        Spacer()
                        Text(dollars ? Money.dollars(item.amount, cents: false) : Money.short(item.amount)).font(.tsp(14, 800))
                    }
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 6).fill(item.fill)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.ink, lineWidth: 2))
                            .frame(width: max(18, g.size.width * item.amount / top))
                    }.frame(height: 22)
                }
            }
        }
    }
}

/// The latest dollar rate, small, on every page that shows US amounts (Harsh, 2026-11-14: "show it as dollars only,
/// with a small exchange rate").
struct ExchangeNote: View {
    @EnvironmentObject var app: AppState
    let rate: Double?
    let date: String?

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Icon(name: "globe", size: 14)
            Text(Self.text(rate: rate, date: date, rupees: app.usInRupees)).font(.small).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color.muted)
    }

    static func text(rate: Double?, date: String?, rupees: Bool) -> String {
        guard let rate else {
            return rupees ? "Today's dollar rate isn't known yet, so US amounts can't be shown in rupees." : "Today's dollar rate isn't known yet."
        }
        let r = "1 US dollar = \(Money.full(rate, paise: true))" + (date.map { " (\(Dates.short($0)))" } ?? "")
        return r + (rupees ? ". US amounts are shown in rupees at this rate; Settings can show them in dollars."
                           : ". US amounts are in dollars; Settings can show them in rupees.")
    }
}

/// "in 4 years 4 months", "next month", "this month", "already due", for dates on any page.
func untilText(_ iso: String) -> String { PPFView.until(iso) }

extension String {
    /// This text, or `other` when it is empty.
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}

/// Lays chips out in rows, starting a new row when the next one wouldn't fit, so a card never grows wider than its
/// column (a loan card once spilled past the page's left edge because its chips didn't fit).
struct ChipRows: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map { $0.height }.reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let width = rows.map { $0.width }.max() ?? 0
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let needed = rows[rows.count - 1].items.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width && !rows[rows.count - 1].items.isEmpty {
                rows.append(Row(items: [i], width: size.width, height: size.height))
            } else {
                rows[rows.count - 1].items.append(i)
                rows[rows.count - 1].width = needed
                rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            }
        }
        return rows
    }
}
