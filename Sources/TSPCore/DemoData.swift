import Foundation

/// Made-up data for trying the app and for screenshots. Never real names, numbers or amounts.
public enum DemoData {
    public static func seed(_ engine: Engine) async throws {
        let db = engine.db!
        guard (try await db.scalarInt("select count(*) from people") ?? 0) == 0 else { return }
        _ = try await db.batch("Made-up demo data", source: "setup") { tx in
            let me = try await tx.insert("people", ["name": "Aarav Demo", "label": "Me", "sort": 0])
            let mum = try await tx.insert("people", ["name": "Nisha Demo", "label": "Mother", "sort": 1])
            let sis = try await tx.insert("people", ["name": "Tara Demo", "label": "Sister", "sort": 2])
            let today = Dates.today()

            // Banks
            let banks: [(Int, String, String, Double)] = [(me, "Kotak Mahindra Bank", "000011110001", 184_250), (mum, "SBI", "000022220002", 642_900),
                                                          (mum, "Canara Bank", "000033330003", 215_400), (sis, "HDFC Bank", "000044440004", 58_300)]
            var accountIds: [Int] = []
            for (p, inst, num, bal) in banks {
                let a = try await tx.insert("accounts", ["person_id": .from(p), "kind": "bank", "institution": .string(inst), "name": "Savings", "number": .string(num)])
                accountIds.append(a)
                try await tx.insert("balances", ["account_id": .from(a), "as_of": .string(today), "amount": .number(bal)])
            }
            // Six months of made-up transactions
            let c = Dates.calendar
            var n = 0
            for monthBack in 0..<6 {
                guard let monthDate = c.date(byAdding: .month, value: -monthBack, to: Date()) else { continue }
                let mk = Dates.monthKey(monthDate)
                func day(_ d: Int) -> String { mk + String(format: "-%02d", min(d, monthBack == 0 ? max(c.component(.day, from: Date()), 1) : 28)) }
                let rows: [(Int, String, Double, String, String)] = [
                    (accountIds[1], "PENSION CREDIT PCDA NAVY", 58_000 + Double(monthBack * 120), "in", "Pension"),
                    (accountIds[1], "SALARY NAVY CHILDREN SCHOOL", 72_000, "in", "Salary"),
                    (accountIds[2], "NEFT RENT FROM TENANT FLAT", 22_000, "in", "Rent received"),
                    (accountIds[0], "IMPS FAMILY BUSINESS SHARE", monthBack % 2 == 0 ? 40_000 : 0, "in", "Family business"),
                    (accountIds[1], "UPI/BIGBASKET/Groceries", 9_800 + Double(monthBack * 300), "out", "Groceries"),
                    (accountIds[0], "UPI/SWIGGY/Food", 4_200 + Double(monthBack * 150), "out", "Food"),
                    (accountIds[1], "BESCOM ELECTRICITY BILL", 3_100, "out", "Bills"),
                    (accountIds[0], "AMAZON PAY INDIA", 6_500 - Double(monthBack * 200), "out", "Shopping"),
                    (accountIds[1], "LIC PREMIUM", monthBack == 2 ? 24_000 : 0, "out", "Insurance"),
                    (accountIds[0], "SIP ONE CENTURION VENTURES", 15_000, "out", "Investments"),
                    (accountIds[2], "HOME LOAN EMI", 31_500, "out", "Loan payments"),
                    (accountIds[3], "UPI/ZOMATO/Food", 2_400, "out", "Food"),
                ]
                for (i, r) in rows.enumerated() where r.2 > 0 {
                    n += 1
                    try await tx.insert("transactions", ["account_id": .from(r.0), "date": .string(day(2 + i * 2)), "description": .string(r.1),
                                                         "amount": .number(r.2), "direction": .string(r.3), "category": .string(r.4),
                                                         "category_by": "rule", "dedup_key": .string("demo-\(n)")])
                }
            }
            // Investments
            let demat = try await tx.insert("accounts", ["person_id": .from(me), "kind": "demat", "institution": "Kotak Securities", "number": "IN30000000000001"])
            let folio = try await tx.insert("accounts", ["person_id": .from(me), "kind": "folio", "institution": "Test AMC", "number": "1111111/11"])
            let us = try await tx.insert("accounts", ["person_id": .from(me), "kind": "broker_us", "institution": "Groww", "number": "US0001", "currency": "USD"])
            let holdings: [[String: JSONValue]] = [
                ["account_id": .from(folio), "person_id": .from(me), "kind": "mutual_fund", "name": "Demo Momentum Fund - Direct Growth", "plan": "direct", "units": 812.4, "invested": 95_000, "last_price": 132.6, "last_price_date": .string(today)],
                ["account_id": .from(folio), "person_id": .from(me), "kind": "mutual_fund", "name": "Demo Flexi Cap Fund - Direct Growth", "plan": "direct", "units": 1520.1, "invested": 140_000, "last_price": 101.2, "last_price_date": .string(today)],
                ["account_id": .from(folio), "person_id": .from(mum), "kind": "mutual_fund", "name": "Demo Gold Fund - Direct Growth", "plan": "direct", "metal": "gold", "units": 2300, "invested": 48_000, "last_price": 27.9, "last_price_date": .string(today)],
                ["account_id": .from(demat), "person_id": .from(me), "kind": "mutual_fund", "name": "Demo Large Cap Fund - Regular Growth", "plan": "regular", "units": 410, "invested": 30_000, "last_price": 69.4, "last_price_date": .string(today)],
                ["account_id": .from(demat), "person_id": .from(me), "kind": "stock_in", "name": "Demo Industries Ltd", "symbol": "DEMOIND", "units": 40, "avg_cost": 1210, "invested": 48_400, "last_price": 1388.5, "last_price_date": .string(today)],
                ["account_id": .from(demat), "person_id": .from(me), "kind": "stock_in", "name": "Sample Power Ltd", "symbol": "SAMPLEPWR", "units": 150, "avg_cost": 312, "invested": 46_800, "last_price": 288.2, "last_price_date": .string(today)],
                ["account_id": .from(us), "person_id": .from(me), "kind": "stock_us", "name": "Example Corp", "symbol": "EXMPL", "units": 6, "avg_cost": 190, "invested": 1_140, "currency": "USD", "last_price": 212.4, "last_price_date": .string(today)],
            ]
            for var h in holdings {
                if h["currency"] == nil { h["currency"] = "INR" }
                h["as_of"] = .string(today)
                try await tx.insert("holdings", h)
            }
            try await tx.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', current_date, 93.9, 'demo') on conflict do nothing")
            // FDs, PPF, gold, insurance
            try await tx.insert("fixed_deposits", ["person_id": .from(mum), "bank": "SBI", "principal": 300_000, "rate": 7.1,
                                                   "start_date": .string(Dates.addDays(today, -300)!), "maturity_date": .string(Dates.addDays(today, 25)!),
                                                   "maturity_amount": 321_800, "payout": "cumulative"])
            try await tx.insert("fixed_deposits", ["person_id": .from(mum), "bank": "Canara Bank", "principal": 200_000, "rate": 6.85,
                                                   "start_date": .string(Dates.addDays(today, -120)!), "maturity_date": .string(Dates.addDays(today, 610)!),
                                                   "maturity_amount": 229_000, "payout": "cumulative"])
            try await tx.insert("ppf_accounts", ["person_id": .from(mum), "institution": "SBI", "balance": 812_000, "as_of": .string(today),
                                                 "maturity_date": "2031-03-31", "deposited_this_year": 90_000])
            try await tx.insert("metals", ["person_id": .from(mum), "metal": "gold", "form": "jewellery", "description": "Bangles", "grams": 48, "purity": "22K", "value": 552_000, "value_date": .string(today)])
            try await tx.insert("metals", ["person_id": .from(sis), "metal": "silver", "form": "coin", "description": "Coins", "grams": 250, "purity": "999", "value": 31_000, "value_date": .string(today)])
            try await tx.insert("insurance_policies", ["person_id": .from(mum), "insurer": "LIC", "kind": "life", "name": "Demo Endowment", "sum_assured": 1_000_000,
                                                       "premium": 24_000, "frequency": "yearly", "next_due": .string(Dates.addDays(today, 12)!), "end_date": "2034-08-15", "fund_value": 260_000])
            try await tx.insert("insurance_policies", ["person_id": .from(me), "insurer": "Demo Health", "kind": "health", "sum_assured": 1_000_000,
                                                       "premium": 18_500, "frequency": "yearly", "next_due": .string(Dates.addDays(today, 140)!)])
            // Properties and a loan
            let flat = try await tx.insert("properties", ["name": "Flat in Kochi", "kind": "flat", "city": "Kochi", "area": 1250, "area_unit": "sqft",
                                                          "bought_on": "2012-06-01", "cost": 3_800_000, "value": 9_200_000, "value_date": .string(today),
                                                          "rent_monthly": 22_000, "tenant": "Made-up tenant", "property_tax_yearly": 6_400, "tax_due": .string(Dates.addDays(today, 40)!)])
            try await tx.insert("property_owners", ["property_id": .from(flat), "person_id": .from(mum), "share": 100])
            let land = try await tx.insert("properties", ["name": "Plot near Gurugram", "kind": "plot", "city": "Gurugram", "area": 200, "area_unit": "gaj",
                                                          "cost": 2_500_000, "value": 7_800_000, "value_date": .string(today)])
            try await tx.insert("property_owners", ["property_id": .from(land), "person_id": .from(mum), "share": 50])
            try await tx.insert("property_owners", ["property_id": .from(land), "person_id": .from(me), "share": 25])
            try await tx.insert("property_owners", ["property_id": .from(land), "person_id": .from(sis), "share": 25])
            try await tx.insert("loans", ["person_id": .from(mum), "lender": "Canara Bank", "kind": "home", "principal": 2_500_000, "outstanding": 1_380_000,
                                          "as_of": .string(today), "rate": 8.4, "emi": 31_500, "emi_day": 5, "end_date": "2031-05-05", "property_id": .from(flat)])
            try await tx.insert("review_items", ["message": "Closing balance: two different values are printed"])
        }
        // A year of made-up net worth points for the chart, ending at today's figure.
        let now = try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: nil)
        try await db.transaction { tx in
            for i in stride(from: 360, through: 30, by: -30) {
                let f = 0.86 + 0.14 * Double(360 - i) / 360 + sin(Double(i) / 45) * 0.012
                try await tx.execute("insert into networth_daily(date, person_id, assets, liabilities) values (current_date - $1::int, 0, $2, $3) on conflict do nothing",
                                     [.int(i), .double(now.assets * f), .double(now.loans * (1.08 - 0.08 * Double(360 - i) / 360))])
            }
        }
        await engine.recordNetWorth()
    }
}
