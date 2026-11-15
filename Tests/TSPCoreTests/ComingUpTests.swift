import XCTest
@testable import TSPCore

/// Home's "Coming up" list. Made-up values only; "today" is fixed so the dates never drift.
final class ComingUpTests: XCTestCase {
    let today = "2026-11-14"

    func policy(_ id: Int, due: String?, ends: String?) -> InsurancePolicy {
        InsurancePolicy(id: id, personId: nil, insurer: "Test Insurer \(id)", kind: "life", name: nil, number: nil, sumAssured: 100_000,
                        premium: 1_000, frequency: "yearly", nextDue: due, startDate: "2020-01-01", endDate: ends, fundValue: nil, note: nil)
    }

    func loan(_ id: Int, owed: Double, emiDay: Int? = 5, ends: String? = nil) -> Loan {
        Loan(id: id, personId: nil, lender: "Test Lender \(id)", kind: "home", number: nil, principal: 500_000, outstanding: owed,
             asOf: nil, rate: 8, emi: 10_000, emiDay: emiDay, startDate: "2020-01-01", endDate: ends, propertyId: nil, note: nil)
    }

    func items(policies: [InsurancePolicy] = [], loans: [Loan] = [], unread: Set<Int> = []) -> [ComingUpItem] {
        ComingUp.items(today: today, deposits: [], policies: policies, loans: loans, unreadLoans: unread, properties: [], person: nil)
    }

    /// A policy that has ended asks for no more premiums.
    func testNoPremiumAfterAPolicyEnds() {
        let list = items(policies: [
            policy(1, due: "2026-12-01", ends: "2037-03-28"),   // still running
            policy(2, due: "2026-12-01", ends: "2026-11-01"),   // ended before today
            policy(3, due: "2026-12-01", ends: "2026-11-30"),   // ends before the premium falls due
        ])
        XCTAssertEqual(list.map(\.id), ["in1"])
    }

    /// No EMI after a loan has ended, nor once it is paid off.
    func testNoEMIAfterALoanEndsOrIsPaidOff() {
        let list = items(loans: [
            loan(1, owed: 200_000),                              // running: EMI on 5 Dec
            loan(2, owed: 200_000, ends: "2026-10-05"),          // ended
            loan(3, owed: 0),                                    // paid off
            loan(4, owed: 200_000, ends: "2026-11-30"),          // ends before the next EMI
        ])
        XCTAssertEqual(list.map(\.id), ["ln1"])
        XCTAssertEqual(list.first?.date, "2026-12-05")
    }

    /// 0 owed that couldn't be read yet is not paid off: the EMI still shows, as on the Loans page.
    func testAnUnreadAmountOwedIsNotPaidOff() {
        XCTAssertEqual(items(loans: [loan(7, owed: 0)], unread: [7]).map(\.id), ["ln7"])
        XCTAssertTrue(items(loans: [loan(7, owed: 0)], unread: []).isEmpty)
    }

    func testNextEMIDate() {
        XCTAssertEqual(ComingUp.nextEMI(day: 20, today: today), "2026-11-20")   // later this month
        XCTAssertEqual(ComingUp.nextEMI(day: 14, today: today), "2026-11-14")   // today
        XCTAssertEqual(ComingUp.nextEMI(day: 5, today: today), "2026-12-05")    // already passed: next month
        XCTAssertEqual(ComingUp.nextEMI(day: 31, today: "2026-12-30"), "2027-01-28") // after the 28th: the 28th
    }

    /// "Today", never "In 0 days".
    func testDayWording() {
        XCTAssertEqual(ComingUp.when(daysAway: 0, date: today), "Today")
        XCTAssertEqual(ComingUp.when(daysAway: 1, date: "2026-11-15"), "Tomorrow")
        XCTAssertEqual(ComingUp.when(daysAway: 3, date: "2026-11-17"), "In 3 days")
        XCTAssertEqual(ComingUp.when(daysAway: 10, date: "2026-11-24"), Dates.short("2026-11-24"))
    }

    /// For one person, a property's tax is their share, as on the Properties page (it once gave the whole bill).
    func testPropertyTaxIsThePersonsShare() {
        let flat = Property(id: 9, name: "Made Up Flat", kind: "flat", city: nil, address: nil, area: nil, areaUnit: nil, boughtOn: nil,
                            cost: nil, value: nil, valueDate: nil, rentMonthly: nil, tenant: nil, propertyTaxYearly: 20_000, taxDue: "2026-12-01",
                            note: nil, owners: [PropertyOwner(personId: 1, share: 50), PropertyOwner(personId: 2, share: 50)])
        func tax(_ person: Int?) -> Double? {
            ComingUp.items(today: today, deposits: [], policies: [], loans: [], unreadLoans: [], properties: [flat], person: person).first?.amount
        }
        XCTAssertEqual(tax(nil), 20_000)
        XCTAssertEqual(tax(1), 10_000)
        XCTAssertNil(tax(3), "not theirs, not on their list")
    }

    func testOnlyTheNextSixtyDaysInDateOrder() {
        let list = items(policies: [policy(1, due: "2027-01-13", ends: nil), policy(2, due: "2027-01-14", ends: nil),
                                    policy(3, due: "2026-11-13", ends: nil)],
                         loans: [loan(4, owed: 1_000, emiDay: 20)])
        XCTAssertEqual(list.map(\.id), ["ln4", "in1"])   // 20 Nov, then 13 Jan; 14 Jan is day 61, 13 Nov has passed
    }
}
