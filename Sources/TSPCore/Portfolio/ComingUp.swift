import Foundation

/// One date on Home's "Coming up" list.
public struct ComingUpItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var icon: String
    public var title: String
    public var date: String
    public var amount: Double?
}

/// What Home lists under "Coming up": deposits maturing, premiums, EMIs and property tax in the next 60 days. The
/// rules live here, not in the screen, so they can be tested.
public enum ComingUp {
    public static let days = 60

    /// - Parameters:
    ///   - deposits: open deposits (the store leaves out closed ones).
    ///   - unreadLoans: loans with an open "couldn't be read" note: their 0 owed means not read yet, not paid off, as
    ///     the Loans page shows it.
    ///   - person: whose list, or nil for everyone (decides which properties count).
    public static func items(today: String, deposits: [FixedDeposit], policies: [InsurancePolicy], loans: [Loan],
                             unreadLoans: Set<Int>, properties: [Property], person: Int?) -> [ComingUpItem] {
        let limit = Dates.addDays(today, days) ?? today
        func soon(_ d: String) -> Bool { d >= today && d <= limit }
        var items: [ComingUpItem] = []
        for f in deposits {
            if let d = f.maturityDate, soon(d) {
                items.append(.init(id: "fd\(f.id)", icon: "fd", title: "\(f.bank) FD matures", date: d, amount: f.maturityAmount ?? f.principal))
            }
        }
        for p in policies {
            // A policy that has ended asks for no more premiums: none due after its end date.
            if let d = p.nextDue, soon(d), p.endDate.map({ d <= $0 }) ?? true {
                items.append(.init(id: "in\(p.id)", icon: "shield", title: "\(p.insurer) premium", date: d, amount: p.premium))
            }
        }
        for l in loans {
            // A loan that is paid off has no more EMIs; 0 owed that wasn't read yet is not paid off.
            if l.outstanding <= 0 && !unreadLoans.contains(l.id) { continue }
            // As with premiums: none due after the loan's end date.
            if let day = l.emiDay, let emi = l.emi, let d = nextEMI(day: day, today: today), l.endDate.map({ d <= $0 }) ?? true {
                items.append(.init(id: "ln\(l.id)", icon: "loan", title: "\(l.lender) EMI", date: d, amount: emi))
            }
        }
        for pr in properties where pr.share(for: person) > 0 {
            if let d = pr.taxDue, soon(d) {
                // For one person, their share of the tax, as on the Properties page.
                items.append(.init(id: "pt\(pr.id)", icon: "prop", title: "\(pr.name) property tax", date: d,
                                   amount: pr.propertyTaxYearly.map { $0 * pr.share(for: person) }))
            }
        }
        return items.sorted { $0.date < $1.date }
    }

    /// The next EMI date on or after today, for an EMI paid on `day` of the month (days after the 28th are paid on the 28th).
    public static func nextEMI(day: Int, today: String) -> String? {
        let c = Dates.calendar
        guard let now = Dates.parseISO(today) else { return nil }
        var comps = c.dateComponents([.year, .month], from: now)
        comps.day = min(max(day, 1), 28)
        guard var d = c.date(from: comps) else { return nil }
        if Dates.iso(d) < today { d = c.date(byAdding: .month, value: 1, to: d) ?? d }
        return Dates.iso(d)
    }

    /// "Today", "Tomorrow", "In 3 days" within a week; the date after that.
    public static func when(daysAway: Int, date: String) -> String {
        switch daysAway {
        case ...0: "Today"
        case 1: "Tomorrow"
        case 2...7: "In \(daysAway) days"
        default: Dates.short(date)
        }
    }
}
