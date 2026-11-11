import Foundation

/// The made-up household's files and emails, and what a careful reader would take from each one.
/// Everything is invented: names, numbers, amounts and addresses. Real fund and share names are used only so that
/// public prices can be looked up for them. Dates follow the day the sample is made, so it always looks current.
struct SampleBook {
    enum Person: Int { case me = 0, mother = 1, sister = 2 }

    struct Upload { var number: Int; var fileName: String; var data: Data }
    struct Email { var mailbox: Int; var fileName: String; var data: Data }
    struct Mailbox { var person: Person; var provider: String; var address: String; var account: String; var leaveForHarsh: Bool }

    let today: Date
    private(set) var uploads: [Upload] = []
    private(set) var emails: [Email] = []
    private(set) var answers: [Int: JSONValue] = [:]
    let mailboxes: [Mailbox] = [
        .init(person: .me, provider: "gmail", address: "kabir.sample@example.com", account: "sample-kabir", leaveForHarsh: false),
        .init(person: .mother, provider: "yahoo", address: "lata.sample@example.com", account: "sample-lata", leaveForHarsh: true),
        .init(person: .sister, provider: "gmail", address: "riya.sample@example.com", account: "sample-riya", leaveForHarsh: false),
    ]

    // MARK: Dates

    let cal = Dates.calendar
    let thisMonth: Date
    let start: Date       // first day of the six-month statement period
    let end: Date         // last day of last month
    let bankEnd: Date     // bank statements run up to yesterday, as when downloaded from net banking

    init(today: Date = Date()) throws {
        self.today = today
        thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: today))!
        start = cal.date(byAdding: .month, value: -6, to: thisMonth)!
        end = cal.date(byAdding: .day, value: -1, to: thisMonth)!
        bankEnd = max(cal.date(byAdding: .day, value: -1, to: today)!, end)
        try build()
    }

    /// Day `d` of month `m` of the statement period (0 = oldest), kept inside the month.
    func day(_ m: Int, _ d: Int) -> Date {
        let first = cal.date(byAdding: .month, value: m, to: start)!
        let count = cal.range(of: .day, in: .month, for: first)!.count
        return cal.date(byAdding: .day, value: min(d, count) - 1, to: first)!
    }
    /// Day `d` of this month, but never after today.
    func thisMonthDay(_ d: Int) -> Date { min(cal.date(byAdding: .day, value: d - 1, to: thisMonth)!, today) }
    func add(_ days: Int, to date: Date) -> Date { cal.date(byAdding: .day, value: days, to: date)! }
    func addYears(_ y: Int, to date: Date) -> Date { cal.date(byAdding: .year, value: y, to: date)! }

    static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = Dates.india; d.dateFormat = f; return d
    }
    func fmt(_ date: Date, _ f: String) -> String { Self.formatter(f).string(from: date) }
    func iso(_ date: Date) -> String { Dates.iso(date) }

    // MARK: Numbers

    func inr(_ v: Double) -> String { Money.full(v, symbol: "", paise: true) }
    func plain(_ v: Double) -> String { String(format: "%.2f", v) }
    func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count) }
    func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }

    struct Dice {
        var s: UInt64
        mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
        mutating func amount(_ lo: Double, _ hi: Double) -> Double { (lo + (hi - lo) * next()).rounded() }
    }

    // MARK: Bank ledgers

    struct Txn { var date: Date; var description: String; var amount: Double; var direction: String; var ref: String = "" }
    struct Ledger { var opening: Double; var rows: [(txn: Txn, balance: Double)]; var closing: Double }

    func ledger(_ opening: Double, _ txns: [Txn]) -> Ledger {
        let sorted = txns.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }.map(\.element)
        var balance = opening
        var rows: [(Txn, Double)] = []
        for t in sorted {
            balance = r2(balance + (t.direction == "in" ? t.amount : -t.amount))
            rows.append((t, balance))
        }
        return Ledger(opening: opening, rows: rows, closing: balance)
    }

    static func empty(_ docType: String) -> [String: JSONValue] {
        ["doc_type": .string(docType), "institution": "", "holder": "", "statement_date": "", "period_start": "", "period_end": "",
         "statement_total": "", "accounts": [], "holdings": [], "transactions": [], "investment_transactions": [], "fixed_deposits": [],
         "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": []]
    }

    func answer(_ docType: String, _ fields: [String: JSONValue]) -> JSONValue {
        var o = Self.empty(docType)
        for (k, v) in fields { o[k] = v }
        return .object(o)
    }

    func bankAnswer(institution: String, holder: String, ref: String, ledger l: Ledger, from: Date, to: Date) -> JSONValue {
        let account: JSONValue = ["ref": .string(ref), "kind": "bank", "institution": .string(institution), "name": "Savings",
                                  "holder": .string(holder), "opening_balance": .number(l.opening), "closing_balance": .number(l.closing), "currency": "INR"]
        let txns: [JSONValue] = l.rows.map { row in
            ["account_ref": .string(ref), "date": .string(iso(row.txn.date)), "description": .string(row.txn.description),
             "amount": .number(row.txn.amount), "direction": .string(row.txn.direction), "balance_after": .number(row.balance),
             "ref": .string(row.txn.ref)]
        }
        return answer("bank_statement", ["institution": .string(institution), "holder": .string(holder), "statement_date": .string(iso(to)),
                                         "period_start": .string(iso(from)), "period_end": .string(iso(to)),
                                         "accounts": [account], "transactions": .array(txns)])
    }

    func footer(_ n: Int, _ what: String = "statement") -> String {
        "This is a made-up sample \(what) (sample \(String(format: "%02d", n))). It is not a real account."
    }

    mutating func addUpload(_ n: Int, _ name: String, _ data: Data, _ answer: JSONValue) {
        uploads.append(.init(number: n, fileName: name, data: data))
        answers[n] = answer
    }

    mutating func addEmail(_ box: Int, _ name: String, _ data: Data) { emails.append(.init(mailbox: box, fileName: name, data: data)) }

    // MARK: - The household

    static let kabir = "KABIR SAMPLE", lata = "LATA SAMPLE", riya = "RIYA SAMPLE"
    static let kabirAddress = ["FLAT 702, PALM RESIDENCY, SECTOR 57", "GURUGRAM, HARYANA 122003"]
    static let lataAddress = ["HOUSE NO 12, SECTOR 4", "ROHTAK, HARYANA 124001"]
    static let riyaAddress = ["B-14, GREEN PARK EXTENSION", "NEW DELHI 110016"]

    /// Prices on the statement date. Close to real public prices, so live price updates don't jump.
    struct Security { var isin: String; var name: String; var symbol: String; var price: Double }
    static let infy = Security(isin: "INE009A01021", name: "INFOSYS LIMITED", symbol: "INFY", price: 1148.40)
    static let hdfcBank = Security(isin: "INE040A01034", name: "HDFC BANK LIMITED", symbol: "HDFCBANK", price: 798.10)
    static let reliance = Security(isin: "INE002A01018", name: "RELIANCE INDUSTRIES LIMITED", symbol: "RELIANCE", price: 1321.70)
    static let itc = Security(isin: "INE154A01025", name: "ITC LIMITED", symbol: "ITC", price: 281.35)
    static let goldBees = Security(isin: "INF204KB17I5", name: "NIPPON INDIA ETF GOLD BEES", symbol: "GOLDBEES", price: 113.42)

    mutating func build() throws {
        try kotakStatement()
        sbiStatement()
        hdfcStatement()
        cdslCAS()
        usStocks()
        canaraFDScan()
        ppfPassbook()
        licNotice()
        homeLoan()
        healthPolicy()
        canaraSavingsLocked()
        kabirMail()
        riyaMail()
        lataMail()
    }

    // Kotak savings, Me, Excel (sample 01)
    var kotakLedger: Ledger {
        var dice = Dice(s: 11)
        var t: [Txn] = []
        for m in 0..<7 {
            let r = { (k: Int) in "41230\(m)\(k)5678\(m)" }
            t.append(Txn(date: day(m, 1), description: "NEFT-NWTP0012345-NORTHWIND TECHNOLOGIES PVT LTD-SALARY", amount: 148_500, direction: "in", ref: "N\(r(1))"))
            t.append(Txn(date: day(m, 2), description: "UPI/CR/\(r(2))/AMIT VERMA/ICIC/amitv@okicici/Flat rent", amount: 24_000, direction: "in"))
            t.append(Txn(date: day(m, 5), description: "ACH D- PPFAS MUTUAL FUND-SIP", amount: 15_000, direction: "out"))
            t.append(Txn(date: day(m, 5), description: "ACH D- MIRAE ASSET MF-SIP", amount: 10_000, direction: "out"))
            t.append(Txn(date: day(m, 6), description: "IMPS/P2A/\(r(3))/LATA SAMPLE/SBIN/Household", amount: 20_000, direction: "out"))
            t.append(Txn(date: day(m, 8), description: "UPI/DR/\(r(4))/BLINKIT/YESB/blinkit@yesbank/Groceries", amount: dice.amount(1_800, 3_200), direction: "out"))
            t.append(Txn(date: day(m, 10), description: "AIRTEL POSTPAID BILL BBPS", amount: 1_199, direction: "out"))
            t.append(Txn(date: day(m, 12), description: "UPI/DR/\(r(5))/SWIGGY/YESB/swiggy@ybl/Food", amount: dice.amount(600, 1_400), direction: "out"))
            t.append(Txn(date: day(m, 14), description: "UPI/DR/\(r(6))/INDIAN OIL/ICIC/iocl@icici/Fuel", amount: dice.amount(2_500, 3_500), direction: "out"))
            t.append(Txn(date: day(m, 16), description: "AMAZON PAY INDIA PVT LTD", amount: dice.amount(1_500, 5_000), direction: "out"))
            t.append(Txn(date: day(m, 18), description: "ATM WDL KOTAK ATM SECTOR 57 GURUGRAM", amount: 5_000, direction: "out"))
            t.append(Txn(date: day(m, 20), description: "UPI/DR/\(r(7))/BLINKIT/YESB/blinkit@yesbank/Groceries", amount: dice.amount(1_200, 2_600), direction: "out"))
            t.append(Txn(date: day(m, 22), description: "NETFLIX.COM SUBSCRIPTION", amount: 649, direction: "out"))
            t.append(Txn(date: day(m, 24), description: "UPI/DR/\(r(8))/SWIGGY/YESB/swiggy@ybl/Food", amount: dice.amount(500, 1_200), direction: "out"))
            t.append(Txn(date: day(m, 26), description: "CRED CLUB CREDIT CARD BILL HDFC", amount: dice.amount(8_000, 18_000), direction: "out"))
            t.append(Txn(date: day(m, 28), description: "UPI/DR/\(r(9))/ZOMATO/HDFC/zomato@hdfcbank/Dinner", amount: dice.amount(450, 1_100), direction: "out"))
            if m == 2 || m == 5 { t.append(Txn(date: day(m, 30), description: "INT.PD:SAVINGS INTEREST", amount: dice.amount(900, 1_300), direction: "in")) }
            if m == 3 { t.append(Txn(date: day(m, 17), description: "ACH C- ITC LIMITED-DIVIDEND", amount: 1_125, direction: "in")) }
        }
        return ledger(2_12_450.75, t.filter { $0.date <= bankEnd })
    }

    mutating func kotakStatement() throws {
        let l = kotakLedger
        let ref = "4512309876"
        var rows: [[String]] = [
            ["Kotak Mahindra Bank"], ["Account Statement"],
            ["Account Holder", Self.kabir], ["Address", (Self.kabirAddress).joined(separator: ", ")],
            ["Account No.", ref], ["CRN", "112233445"], ["IFSC", "KKBK0004261"], ["Mobile", "98110 23456"],
            ["Period", "\(fmt(start, "dd-MM-yyyy")) to \(fmt(bankEnd, "dd-MM-yyyy"))"], ["Opening Balance", plain(l.opening)], [],
            ["Sl. No.", "Date", "Description", "Chq / Ref No.", "Withdrawal (Dr)", "Deposit (Cr)", "Balance"],
        ]
        for (i, row) in l.rows.enumerated() {
            rows.append([String(i + 1), fmt(row.txn.date, "dd-MM-yyyy"), row.txn.description, row.txn.ref,
                         row.txn.direction == "out" ? plain(row.txn.amount) : "", row.txn.direction == "in" ? plain(row.txn.amount) : "", plain(row.balance)])
        }
        rows += [[], ["Closing Balance", plain(l.closing)], [footer(1)]]
        addUpload(1, "Kotak_Account_Statement_\(fmt(bankEnd, "dd_MMM_yyyy")).xlsx", try SampleFiles.xlsx(sheet: "Statement", rows: rows),
                  bankAnswer(institution: "Kotak Mahindra Bank", holder: Self.kabir, ref: ref, ledger: l, from: start, to: bankEnd))
    }

    // SBI savings, Mother, locked PDF (sample 02)
    var sbiLedger: Ledger {
        var dice = Dice(s: 22)
        var t: [Txn] = []
        for m in 0..<7 {
            let r = { (k: Int) in "41231\(m)\(k)5678\(m)" }
            let month = fmt(day(m, 1), "MMM yyyy").uppercased()
            t.append(Txn(date: day(m, 1), description: "BY TRANSFER-NEFT*CPAO PENSION \(month)", amount: 58_400, direction: "in"))
            t.append(Txn(date: day(m, 5), description: "TO TRANSFER-INB EMI CANARA BANK HOME LOAN", amount: 31_500, direction: "out"))
            t.append(Txn(date: day(m, 6), description: "BY TRANSFER-IMPS/\(r(3))/KABIR SAMPLE/KKBK/Household", amount: 20_000, direction: "in"))
            t.append(Txn(date: day(m, 9), description: "TO TRANSFER-UPI/DR/\(r(4))/MOTHER DAIRY/YESB/Milk", amount: dice.amount(1_800, 2_400), direction: "out"))
            t.append(Txn(date: day(m, 11), description: "TO TRANSFER-UPI/DR/\(r(5))/APOLLO PHARMACY/HDFC/Medicines", amount: dice.amount(900, 2_600), direction: "out"))
            t.append(Txn(date: day(m, 15), description: "TO TRANSFER-UHBVN ELECTRICITY BILL BBPS", amount: dice.amount(1_500, 3_800), direction: "out"))
            t.append(Txn(date: day(m, 19), description: "ATM WDL SBI ATM ROHTAK MAIN", amount: 4_000, direction: "out"))
            t.append(Txn(date: day(m, 21), description: "TO TRANSFER-UPI/DR/\(r(6))/RELIANCE FRESH/ICIC/Groceries", amount: dice.amount(1_600, 2_900), direction: "out", ref: r(6)))
            t.append(Txn(date: day(m, 25), description: "TO TRANSFER-UPI/DR/\(r(7))/SHARMA KIRANA STORE/PUNB/Groceries", amount: dice.amount(700, 1_500), direction: "out"))
            if m == 4 { t.append(Txn(date: day(m, 14), description: "TO TRANSFER-UPI/DR/\(r(8))/RIYA SAMPLE/HDFC/Diwali gift", amount: 10_000, direction: "out")) }
            if m == 2 || m == 5 { t.append(Txn(date: day(m, 30), description: "CREDIT INTEREST", amount: dice.amount(1_900, 2_600), direction: "in")) }
        }
        return ledger(1_85_240.50, t.filter { $0.date <= bankEnd })
    }

    mutating func sbiStatement() {
        let l = sbiLedger
        var lines = [
            "STATE BANK OF INDIA", "Account Statement", "",
            "Account Name        : MRS \(Self.lata)",
            "Address             : \(Self.lataAddress[0])",
            "                      \(Self.lataAddress[1])",
            "Account Number      : 00000031234567890",
            "Account Description : SAVINGS BANK - GENERAL",
            "Branch              : ROHTAK MAIN",
            "IFS Code            : SBIN0000734",
            "CIF No.             : 85012345678",
            "Mobile              : 98120 45678",
            "Email               : lata.sample@example.com",
            "Nominee             : \(Self.riya)",
            "Balance as on \(fmt(start, "dd MMM yyyy")) : \(inr(l.opening))",
            "Account Statement from \(fmt(start, "dd MMM yyyy")) to \(fmt(bankEnd, "dd MMM yyyy"))", "",
            pad("Txn Date", 13) + pad("Value Date", 13) + pad("Description", 58) + lpad("Debit", 12) + lpad("Credit", 12) + lpad("Balance", 14),
        ]
        for row in l.rows {
            let d = fmt(row.txn.date, "dd MMM yyyy")
            lines.append(pad(d, 13) + pad(d, 13) + pad(row.txn.description, 58)
                         + lpad(row.txn.direction == "out" ? inr(row.txn.amount) : "", 12)
                         + lpad(row.txn.direction == "in" ? inr(row.txn.amount) : "", 12) + lpad(inr(row.balance), 14))
        }
        lines += ["", "Closing balance as on \(fmt(bankEnd, "dd MMM yyyy")) : \(inr(l.closing))", "", footer(2)]
        addUpload(2, "SBI_Account_Statement_\(fmt(bankEnd, "dd_MMM_yyyy")).pdf",
                  SampleFiles.pdf(lines, password: SampleHousehold.savedPasswords[0].secret, fontSize: 6.9),
                  bankAnswer(institution: "State Bank of India", holder: "MRS " + Self.lata, ref: "00000031234567890", ledger: l, from: start, to: bankEnd))
    }

    // HDFC savings, Sister, CSV (sample 03)
    var hdfcLedger: Ledger {
        var dice = Dice(s: 33)
        var t: [Txn] = []
        for m in 0..<7 {
            let r = { (k: Int) in "41232\(m)\(k)5678\(m)" }
            let month = fmt(day(m, 1), "MMM").uppercased()
            t.append(Txn(date: day(m, 1), description: "NEFT CR-YESB0000001-BLUEPEAK DESIGN STUDIO LLP-SALARY \(month)", amount: 86_000, direction: "in", ref: "YESBN\(r(1))"))
            t.append(Txn(date: day(m, 3), description: "UPI-MANOJ KUMAR-manojk@okaxis-UTIB0000123-\(r(2))-FLAT RENT", amount: 22_000, direction: "out", ref: r(2)))
            t.append(Txn(date: day(m, 7), description: "ACH D- AXIS MUTUAL FUND-SIP", amount: 5_000, direction: "out"))
            t.append(Txn(date: day(m, 7), description: "ACH D- NIPPON INDIA MF-SIP", amount: 5_000, direction: "out"))
            t.append(Txn(date: day(m, 9), description: "UPI-ZEPTO-zepto@ybl-YESB0YESUPI-\(r(3))-GROCERIES", amount: dice.amount(1_200, 2_200), direction: "out", ref: r(3)))
            t.append(Txn(date: day(m, 11), description: "UPI-ZOMATO-zomato@hdfcbank-HDFC0MERUPI-\(r(4))-FOOD", amount: dice.amount(400, 900), direction: "out", ref: r(4)))
            t.append(Txn(date: day(m, 13), description: "UPI-UBER INDIA-uber@icici-ICIC0DC0099-\(r(5))-RIDE", amount: dice.amount(300, 700), direction: "out", ref: r(5)))
            t.append(Txn(date: day(m, 17), description: "POS 416021XXXXXX1234 NYKAA FASHION", amount: dice.amount(1_500, 3_500), direction: "out"))
            t.append(Txn(date: day(m, 20), description: "UPI-ZEPTO-zepto@ybl-YESB0YESUPI-\(r(6))-GROCERIES", amount: dice.amount(900, 1_900), direction: "out", ref: r(6)))
            t.append(Txn(date: day(m, 23), description: "UPI-ZOMATO-zomato@hdfcbank-HDFC0MERUPI-\(r(7))-FOOD", amount: dice.amount(350, 800), direction: "out", ref: r(7)))
            t.append(Txn(date: day(m, 26), description: "JIO PREPAID RECHARGE", amount: 349, direction: "out"))
            if m == 4 {
                t.append(Txn(date: day(m, 14), description: "UPI-LATA SAMPLE-lata.sample@oksbi-SBIN0000734-41231\(m)85678\(m)-DIWALI GIFT", amount: 10_000, direction: "in", ref: "41231\(m)85678\(m)"))
            }
        }
        // The fixed deposit booked by email this month (sample 24) is paid from this account.
        t.append(Txn(date: thisMonthDay(3), description: "TRF TO FIXED DEPOSIT XXXXXXXX4521", amount: 100_000, direction: "out"))
        return ledger(64_210.40, t.filter { $0.date <= bankEnd })
    }

    mutating func hdfcStatement() {
        let l = hdfcLedger
        var rows: [[String]] = [
            ["HDFC BANK Ltd."], ["Statement of account"], ["Name", Self.riya], ["Address", Self.riyaAddress.joined(separator: ", ")],
            ["Account No", "50100234567891"], ["Cust ID", "91234567"], ["Phone", "99100 67890"],
            ["Statement From", fmt(start, "dd/MM/yy"), "To", fmt(bankEnd, "dd/MM/yy")], ["Opening Balance", plain(l.opening)], [],
            ["Date", "Narration", "Chq./Ref.No.", "Value Dt", "Withdrawal Amt.", "Deposit Amt.", "Closing Balance"],
        ]
        for row in l.rows {
            let d = fmt(row.txn.date, "dd/MM/yy")
            rows.append([d, row.txn.description, row.txn.ref, d, row.txn.direction == "out" ? plain(row.txn.amount) : "",
                         row.txn.direction == "in" ? plain(row.txn.amount) : "", plain(row.balance)])
        }
        rows += [[], ["Closing Balance", plain(l.closing)], [footer(3)]]
        addUpload(3, "HDFC_Bank_Statement_\(fmt(bankEnd, "ddMMMyyyy")).csv", SampleFiles.csv(rows),
                  bankAnswer(institution: "HDFC Bank", holder: Self.riya, ref: "50100234567891", ledger: l, from: start, to: bankEnd))
    }

    // CDSL CAS, Me (sample 04)
    struct FundLine { var folio: String; var amc: String; var isin: String; var name: String; var units: Double; var nav: Double; var invested: Double }
    static let kabirFunds = [
        FundLine(folio: "12345678/90", amc: "PPFAS Mutual Fund", isin: "INF879O01027", name: "Parag Parikh Flexi Cap Fund - Direct Plan - Growth",
                 units: 2_412.381, nav: 92.8115, invested: 2_05_000),
        FundLine(folio: "79912345678", amc: "Mirae Asset Mutual Fund", isin: "INF769K01AX2", name: "Mirae Asset Large Cap Fund - Direct Plan - Growth",
                 units: 1_105.226, nav: 131.912, invested: 1_30_000),
    ]
    static let kabirShares: [(Security, Double)] = [(infy, 25), (hdfcBank, 60), (reliance, 30), (itc, 150), (goldBees, 400)]

    mutating func cdslCAS() {
        let casStart = cal.date(byAdding: .month, value: -1, to: thisMonth)!
        let bo = "1208160012345678"
        let shareValue = Self.kabirShares.map { r2($0.0.price * $0.1) }.reduce(0, +)
        let fundValues = Self.kabirFunds.map { r2($0.units * $0.nav) }
        let total = r2(shareValue + fundValues.reduce(0, +))
        var lines = [
            "Central Depository Services (India) Limited", "CONSOLIDATED ACCOUNT STATEMENT",
            "Statement for the period from \(fmt(casStart, "dd-MM-yyyy")) to \(fmt(end, "dd-MM-yyyy"))", "",
            Self.kabir, Self.kabirAddress[0], Self.kabirAddress[1],
            "PAN: ABCPS1234K     Mobile: 98110 23456     Email: kabir.sample@example.com", "",
            "SUMMARY OF VALUE OF HOLDINGS AS ON \(fmt(end, "dd-MM-yyyy"))",
            pad("Account Type", 26) + pad("Account Details", 52) + lpad("Value (Rs.)", 16),
            pad("CDSL Demat Account", 26) + pad("ZERODHA BROKING LIMITED  BO ID: \(bo)", 52) + lpad(inr(shareValue), 16),
            pad("Mutual Fund Folios", 26) + pad("\(Self.kabirFunds.count) folios", 52) + lpad(inr(fundValues.reduce(0, +)), 16),
            pad("Total Portfolio Value", 78) + lpad(inr(total), 16), "",
            "CDSL DEMAT ACCOUNT: ZERODHA BROKING LIMITED   BO ID: \(bo)",
            pad("ISIN", 14) + pad("Security", 34) + lpad("Current Bal", 13) + lpad("Market Price", 14) + lpad("Value (Rs.)", 16),
        ]
        for (s, units) in Self.kabirShares {
            lines.append(pad(s.isin, 14) + pad(s.name, 34) + lpad(String(format: "%.3f", units), 13) + lpad(inr(s.price), 14) + lpad(inr(r2(s.price * units)), 16))
        }
        lines += ["", "MUTUAL FUND UNITS HELD AS ON \(fmt(end, "dd-MM-yyyy"))"]
        var invTxns: [JSONValue] = []
        for (f, v) in zip(Self.kabirFunds, fundValues) {
            let sipDate = day(5, 5)
            let sipNav = r2(f.nav * 0.992 * 10_000) / 10_000
            let sipAmount: Double = f.amc.hasPrefix("PPFAS") ? 15_000 : 10_000
            let sipUnits = (sipAmount / sipNav * 1000).rounded() / 1000
            lines += [
                "Folio No: \(f.folio)   \(f.amc)",
                "\(f.isin)  \(f.name)",
                "   Closing Units: \(String(format: "%.3f", f.units))   NAV: \(String(format: "%.4f", f.nav))   Value: \(inr(v))   Invested: \(inr(f.invested))",
                "   \(fmt(sipDate, "dd-MM-yyyy"))  SIP Purchase   Amount: \(inr(sipAmount))   NAV: \(String(format: "%.4f", sipNav))   Units: \(String(format: "%.3f", sipUnits))",
            ]
            invTxns.append(["account_ref": .string(f.folio), "date": .string(iso(sipDate)), "type": "sip", "name": .string(f.name), "isin": .string(f.isin),
                            "symbol": "", "kind": "mutual_fund", "units": .number(sipUnits), "price": .number(sipNav), "amount": .number(sipAmount), "ref": ""])
        }
        lines += ["", footer(4)]
        var accounts: [JSONValue] = [["ref": .string(bo), "kind": "demat", "institution": "Zerodha Broking Limited", "name": "", "holder": .string(Self.kabir),
                                      "opening_balance": "", "closing_balance": "", "currency": "INR"]]
        for f in Self.kabirFunds {
            accounts.append(["ref": .string(f.folio), "kind": "folio", "institution": .string(f.amc), "name": "", "holder": .string(Self.kabir),
                             "opening_balance": "", "closing_balance": "", "currency": "INR"])
        }
        var holdings: [JSONValue] = Self.kabirShares.map { s, units in
            ["account_ref": .string(bo), "kind": s.symbol == "GOLDBEES" ? "etf" : "stock_in", "name": .string(s.name), "isin": .string(s.isin),
             "symbol": "", "plan": "", "metal": s.symbol == "GOLDBEES" ? "gold" : "", "units": .number(units), "price": .number(s.price),
             "value": .number(r2(s.price * units)), "invested": "", "avg_cost": "", "currency": "INR", "as_of": .string(iso(end))]
        }
        for (f, v) in zip(Self.kabirFunds, fundValues) {
            holdings.append(["account_ref": .string(f.folio), "kind": "mutual_fund", "name": .string(f.name), "isin": .string(f.isin), "symbol": "",
                             "plan": "direct", "metal": "", "units": .number(f.units), "price": .number(f.nav), "value": .number(v),
                             "invested": .number(f.invested), "avg_cost": "", "currency": "INR", "as_of": .string(iso(end))])
        }
        addUpload(4, "CDSL_CAS_\(fmt(end, "MMM_yyyy")).pdf", SampleFiles.pdf(lines, fontSize: 7.4),
                  answer("cas", ["institution": "CDSL", "holder": .string(Self.kabir), "statement_date": .string(iso(end)),
                                 "period_start": .string(iso(casStart)), "period_end": .string(iso(end)), "statement_total": .number(total),
                                 "accounts": .array(accounts), "holdings": .array(holdings), "investment_transactions": .array(invTxns)]))
    }

    // US shares, Me (sample 05)
    mutating func usStocks() {
        let rows: [(String, String, Double, Double, Double)] = [("AAPL", "Apple Inc", 8, 212.40, 351.20), ("MSFT", "Microsoft Corp", 5, 398.10, 515.70),
                                                                ("VOO", "Vanguard S&P 500 ETF", 3, 512.00, 692.30)]
        let casStart = cal.date(byAdding: .month, value: -1, to: thisMonth)!
        var lines = [
            "INDmoney US Stocks - Monthly Statement", "",
            "Account holder : \(Self.kabir)", "Account ID     : 7781234567", "Email          : kabir.sample@example.com",
            "Statement period: \(fmt(casStart, "dd MMM yyyy")) - \(fmt(end, "dd MMM yyyy"))", "",
            "HOLDINGS AS OF \(fmt(end, "dd MMM yyyy").uppercased()) (USD)",
            pad("Symbol", 8) + pad("Name", 28) + lpad("Quantity", 10) + lpad("Avg cost", 11) + lpad("Close", 10) + lpad("Market value", 14),
        ]
        var holdings: [JSONValue] = []
        var total = 0.0
        for (sym, name, q, avg, close) in rows {
            let v = r2(q * close)
            total += v
            lines.append(pad(sym, 8) + pad(name, 28) + lpad(String(format: "%.4f", q), 10) + lpad(String(format: "%.2f", avg), 11)
                         + lpad(String(format: "%.2f", close), 10) + lpad(String(format: "%.2f", v), 14))
            holdings.append(["account_ref": "7781234567", "kind": "stock_us", "name": .string(name), "isin": "", "symbol": .string(sym), "plan": "", "metal": "",
                             "units": .number(q), "price": .number(close), "value": .number(v), "invested": .number(r2(q * avg)), "avg_cost": .number(avg),
                             "currency": "USD", "as_of": .string(iso(end))])
        }
        lines += ["", "Total market value: USD \(String(format: "%.2f", total))", "", footer(5)]
        addUpload(5, "INDmoney_US_Statement_\(fmt(end, "MMM_yyyy")).pdf", SampleFiles.pdf(lines),
                  answer("us_stocks", ["institution": "INDmoney", "holder": .string(Self.kabir), "statement_date": .string(iso(end)),
                                       "period_start": .string(iso(casStart)), "period_end": .string(iso(end)),
                                       "accounts": [["ref": "7781234567", "kind": "broker_us", "institution": "INDmoney", "name": "US Stocks",
                                                     "holder": .string(Self.kabir), "opening_balance": "", "closing_balance": "", "currency": "USD"]],
                                       "holdings": .array(holdings)]))
    }

    // Canara FD receipt, Mother, scanned (sample 06)
    mutating func canaraFDScan() {
        let opened = add(-300, to: today), matures = add(25, to: today)
        let lines = [
            "CANARA BANK", "FIXED DEPOSIT RECEIPT", "Branch: Rohtak Civil Lines", "",
            "Depositor: MRS \(Self.lata)", "Deposit No: 1726601004512", "Amount: Rs. 3,00,000.00", "Rate of interest: 7.10% p.a.",
            "Date of deposit: \(fmt(opened, "dd-MM-yyyy"))", "Date of maturity: \(fmt(matures, "dd-MM-yyyy"))",
            "Maturity value: Rs. 3,1#,#20.##", "Interest: Cumulative (reinvested quarterly)", "Nominee: \(Self.riya)", "",
            "This is a made-up sample document (sample 06).",
        ]
        addUpload(6, "Canara_FD_receipt_scan.pdf", SampleFiles.scannedPDF(lines),
                  answer("fd", ["institution": "Canara Bank", "holder": .string("MRS " + Self.lata),
                                "fixed_deposits": [["bank": "Canara Bank", "number_ref": "1726601004512", "principal": 300_000, "rate": 7.1,
                                                    "start_date": .string(iso(opened)), "maturity_date": .string(iso(matures)), "maturity_amount": "",
                                                    "payout": "cumulative"]],
                                "unsure": [["what": "Maturity value", "why": "it is smudged on the scan"]]]))
    }

    // PPF passbook, Mother (sample 07)
    mutating func ppfPassbook() {
        let fy = Dates.financialYear(today)
        let fyStart = Dates.parseISO(fy.start)!
        var balance = 7_64_310.0
        var deposited = 0.0
        var lines = [
            "STATE BANK OF INDIA", "PUBLIC PROVIDENT FUND ACCOUNT - PASSBOOK", "",
            "Account holder : MRS \(Self.lata)", "PPF Account No : 32123456789", "Date of opening: 15-03-2016", "Date of maturity: 31-03-2031", "",
            pad("Date", 12) + pad("Particulars", 30) + lpad("Deposit", 14) + lpad("Withdrawal", 12) + lpad("Balance", 14),
            pad(fmt(fyStart, "dd-MM-yyyy"), 12) + pad("Opening balance", 30) + lpad("", 14) + lpad("", 12) + lpad(inr(balance), 14),
        ]
        for (offset, amount, what) in [(9, 50_000.0, "BY CASH DEPOSIT"), (126, 40_000.0, "BY TRANSFER")] {
            let d = add(offset, to: fyStart)
            guard d <= end else { continue }
            balance += amount; deposited += amount
            lines.append(pad(fmt(d, "dd-MM-yyyy"), 12) + pad(what, 30) + lpad(inr(amount), 14) + lpad("", 12) + lpad(inr(balance), 14))
        }
        lines += ["", "Balance as on \(fmt(end, "dd-MM-yyyy")): \(inr(balance))   Deposits this financial year: \(inr(deposited))", "", footer(7, "passbook")]
        addUpload(7, "SBI_PPF_Passbook.pdf", SampleFiles.pdf(lines),
                  answer("ppf", ["institution": "State Bank of India", "holder": .string("MRS " + Self.lata), "statement_date": .string(iso(end)),
                                 "ppf_accounts": [["institution": "State Bank of India", "number_ref": "32123456789", "balance": .number(balance),
                                                   "as_of": .string(iso(end)), "opened_on": "2016-03-15", "maturity_date": "2031-03-31",
                                                   "deposited_this_year": .number(deposited)]]]))
    }

    // LIC premium notice, Mother (sample 08)
    mutating func licNotice() {
        let due = add(20, to: today)
        let lines = [
            "LIFE INSURANCE CORPORATION OF INDIA", "PREMIUM DUE NOTICE", "",
            "Policy holder : MRS \(Self.lata)", "Address       : \(Self.lataAddress.joined(separator: ", "))", "Policy No     : 512345678",
            "Plan          : Jeevan Anand (Table 915)", "Sum assured   : Rs. 5,00,000", "Commencement  : 28-03-2012     Term: 25 years",
            "Maturity date : 28-03-2037", "Premium mode  : Yearly", "Premium due   : Rs. 24,120.00 on \(fmt(due, "dd-MM-yyyy"))",
            "Surrender value as on date: Rs. 2,05,400.00", "", footer(8, "notice"),
        ]
        addUpload(8, "LIC_Premium_Due_Notice.pdf", SampleFiles.pdf(lines, fontSize: 9),
                  answer("insurance", ["institution": "LIC", "holder": .string("MRS " + Self.lata),
                                       "insurance_policies": [["insurer": "LIC", "kind": "life", "name": "Jeevan Anand", "number_ref": "512345678",
                                                               "sum_assured": 500_000, "premium": 24_120, "frequency": "yearly", "next_due": .string(iso(due)),
                                                               "start_date": "2012-03-28", "end_date": "2037-03-28", "fund_value": 205_400]]]))
    }

    // Home loan, Mother (sample 09). The balance follows a real repayment schedule.
    var loanSchedule: (rows: [(date: Date, interest: Double, principal: Double, outstanding: Double)], endDate: Date) {
        let rate = 0.084 / 12, emi = 31_500.0
        var outstanding = 25_00_000.0
        var date = Dates.parseISO("2019-08-05")!
        var rows: [(Date, Double, Double, Double)] = []
        while outstanding > 0 {
            let interest = r2(outstanding * rate)
            let principal = min(emi - interest, outstanding)
            outstanding = r2(outstanding - principal)
            rows.append((date, interest, principal, outstanding))
            date = cal.date(byAdding: .month, value: 1, to: date)!
        }
        return (rows, rows.last!.0)
    }

    mutating func homeLoan() {
        let s = loanSchedule
        let past = s.rows.filter { $0.date <= end }
        let recent = past.suffix(6)
        let outstanding = past.last?.outstanding ?? 25_00_000
        var lines = [
            "CANARA BANK", "HOME LOAN ACCOUNT STATEMENT", "",
            "Borrower        : MRS \(Self.lata)", "Co-borrower     : \(Self.kabir)", "Loan Account No : 1726678001234",
            "Sanctioned      : Rs. 25,00,000.00      Disbursed on 12-07-2019", "Rate of interest: 8.40% p.a. (floating, linked to RLLR)",
            "EMI             : Rs. 31,500.00 due on the 5th of every month", "Last EMI due    : \(fmt(s.endDate, "dd-MM-yyyy"))", "",
            pad("EMI date", 14) + lpad("EMI", 12) + lpad("Interest", 12) + lpad("Principal", 12) + lpad("Outstanding", 16),
        ]
        for r in recent {
            lines.append(pad(fmt(r.date, "dd-MM-yyyy"), 14) + lpad(inr(31_500), 12) + lpad(inr(r.interest), 12) + lpad(inr(r.principal), 12) + lpad(inr(r.outstanding), 16))
        }
        lines += ["", "Principal outstanding as on \(fmt(end, "dd-MM-yyyy")): Rs. \(inr(outstanding))", "", footer(9)]
        addUpload(9, "Canara_Home_Loan_Statement.pdf", SampleFiles.pdf(lines),
                  answer("loan", ["institution": "Canara Bank", "holder": .string("MRS " + Self.lata), "statement_date": .string(iso(end)),
                                  "loans": [["lender": "Canara Bank", "kind": "home", "number_ref": "1726678001234", "principal": 2_500_000,
                                             "outstanding": .number(outstanding), "as_of": .string(iso(end)), "rate": 8.4, "emi": 31_500,
                                             "start_date": "2019-07-12", "end_date": .string(iso(s.endDate))]]]))
    }

    // Family health cover, Me (sample 10)
    mutating func healthPolicy() {
        let from = add(-320, to: today)
        let to = add(-1, to: addYears(1, to: from))
        let renew = add(1, to: to)
        let lines = [
            "STAR HEALTH AND ALLIED INSURANCE CO. LTD.", "POLICY SCHEDULE - FAMILY HEALTH OPTIMA", "",
            "Proposer        : \(Self.kabir)", "Address         : \(Self.kabirAddress.joined(separator: ", "))", "Policy No       : P/161114/01/2026/003456",
            "Period          : \(fmt(from, "dd/MM/yyyy")) to \(fmt(to, "dd/MM/yyyy"))",
            "Insured persons : \(Self.kabir) (Self), \(Self.lata) (Mother), \(Self.riya) (Sister)",
            "Sum insured     : Rs. 10,00,000 (family floater)", "Premium         : Rs. 38,940.00 (including GST), yearly", "", footer(10, "policy"),
        ]
        addUpload(10, "Star_Health_Policy_Schedule.pdf", SampleFiles.pdf(lines, fontSize: 8.6),
                  answer("insurance", ["institution": "Star Health", "holder": .string(Self.kabir),
                                       "insurance_policies": [["insurer": "Star Health", "kind": "health", "name": "Family Health Optima",
                                                               "number_ref": "P/161114/01/2026/003456", "sum_assured": 1_000_000, "premium": 38_940,
                                                               "frequency": "yearly", "next_due": .string(iso(renew)), "start_date": .string(iso(from)),
                                                               "end_date": .string(iso(to)), "fund_value": ""]]]))
    }

    // Canara savings, Mother, locked with a password that is NOT saved (sample 11)
    mutating func canaraSavingsLocked() {
        let t = [
            Txn(date: day(0, 12), description: "BY NEFT HARYANA GOVT DA ARREARS", amount: 18_000, direction: "in"),
            Txn(date: day(1, 3), description: "TO UPI/DR/412340356781/INDANE GAS/Cylinder", amount: 1_103, direction: "out"),
            Txn(date: day(2, 30), description: "SB INTEREST", amount: 540, direction: "in"),
            Txn(date: day(3, 8), description: "TO ATM WDL CANARA ATM CIVIL LINES", amount: 5_000, direction: "out"),
            Txn(date: day(4, 4), description: "TO UPI/DR/412344356781/INDANE GAS/Cylinder", amount: 1_103, direction: "out"),
            Txn(date: day(5, 30), description: "SB INTEREST", amount: 561, direction: "in"),
        ]
        let l = ledger(72_350, t)
        var lines = [
            "CANARA BANK", "STATEMENT OF ACCOUNT", "", "Name           : MRS \(Self.lata)", "Account Number : 0512101012345",
            "Period         : \(fmt(start, "dd-MM-yyyy")) to \(fmt(end, "dd-MM-yyyy"))", "Opening balance: \(inr(l.opening))", "",
            pad("Date", 12) + pad("Particulars", 44) + lpad("Withdrawal", 12) + lpad("Deposit", 12) + lpad("Balance", 14),
        ]
        for row in l.rows {
            lines.append(pad(fmt(row.txn.date, "dd-MM-yyyy"), 12) + pad(row.txn.description, 44) + lpad(row.txn.direction == "out" ? inr(row.txn.amount) : "", 12)
                         + lpad(row.txn.direction == "in" ? inr(row.txn.amount) : "", 12) + lpad(inr(row.balance), 14))
        }
        lines += ["", "Closing balance: \(inr(l.closing))", "", footer(11)]
        addUpload(11, "Canara_Bank_Statement_\(fmt(end, "MMM_yyyy")).pdf", SampleFiles.pdf(lines, password: SampleHousehold.lockedFilePassword),
                  bankAnswer(institution: "Canara Bank", holder: "MRS " + Self.lata, ref: "0512101012345", ledger: l, from: start, to: end))
    }

    // MARK: - Mail

    func mail(_ n: Int?, from: String, to: Int, subject: String, date: Date, body: String, attachments: [SampleFiles.Attachment] = []) -> Data {
        let marked = n.map { body + "\n\nThis is a made-up sample email (sample \(String(format: "%02d", $0)))." } ?? body
        return SampleFiles.email(from: from, to: mailboxes[to].address, subject: subject, date: date, body: marked, attachments: attachments)
    }

    /// An email whose body only says "see the attachment": a careful reader finds nothing in it.
    mutating func cover(_ n: Int) { answers[n] = answer("other", [:]) }

    mutating func kabirMail() {
        // SIP instalment confirmation (sample 21), after the CAS date, so the units go up.
        let fund = Self.kabirFunds[0]
        let sipDate = thisMonthDay(5)
        let nav = 93.412, amount = 15_000.0
        let units = (amount / nav * 1000).rounded() / 1000
        addEmail(0, "01.eml", mail(21, from: "CAMS <donotreply@camsonline.com>", to: 0, subject: "SIP instalment processed - \(fund.amc)", date: add(0, to: sipDate), body: """
        Dear \(Self.kabir),

        Your SIP instalment has been processed.

        Scheme: \(fund.name)
        Folio No: \(fund.folio)
        Date: \(fmt(sipDate, "dd-MM-yyyy"))
        Amount: Rs. \(inr(amount))
        NAV: \(String(format: "%.4f", nav))
        Units allotted: \(String(format: "%.3f", units))
        Balance units: \(String(format: "%.3f", fund.units + units))
        """))
        answers[21] = answer("fund_confirmation", ["institution": "PPFAS Mutual Fund", "holder": .string(Self.kabir),
                                                   "accounts": [["ref": .string(fund.folio), "kind": "folio", "institution": "PPFAS Mutual Fund", "name": "",
                                                                 "holder": .string(Self.kabir), "opening_balance": "", "closing_balance": "", "currency": "INR"]],
                                                   "investment_transactions": [["account_ref": .string(fund.folio), "date": .string(iso(sipDate)), "type": "sip",
                                                                                "name": .string(fund.name), "isin": .string(fund.isin), "symbol": "", "kind": "mutual_fund",
                                                                                "units": .number(units), "price": .number(nav), "amount": .number(amount), "ref": ""]]])

        // Contract note for a share purchase (sample 22, cover 32).
        let tradeDate = thisMonthDay(4)
        let price = 1_152.30, qty = 10.0
        let net = r2(price * qty + 11.52 + 3.45 + 0.62 + 0.01 + 1.73)
        let note = SampleFiles.pdf([
            "ZERODHA BROKING LIMITED", "CONTRACT NOTE CUM TAX INVOICE", "",
            "Client name : \(Self.kabir)     Client code: ZK4821     PAN: ABCPS1234K",
            "Trade date  : \(fmt(tradeDate, "dd-MM-yyyy"))     Contract note no: CNT-26/27-1234567", "",
            pad("Order time", 12) + pad("Security", 30) + pad("Buy/Sell", 10) + lpad("Quantity", 10) + lpad("Gross rate", 12) + lpad("Net total", 14),
            pad("10:14:22", 12) + pad("INFY-EQ (INE009A01021)", 30) + pad("Buy", 10) + lpad("10", 10) + lpad(inr(price), 12) + lpad(inr(price * qty), 14),
            "", "STT 11.52   Exchange charges 3.45   GST 0.62   SEBI fee 0.01   Stamp duty 1.73   Brokerage 0.00",
            "Net amount payable by client: Rs. \(inr(net))", "", footer(22, "contract note"),
        ])
        addEmail(0, "02.eml", mail(32, from: "Zerodha Broking Ltd <no-reply-contract-notes@reportsmailer.zerodha.net>", to: 0,
                                   subject: "Combined Contract Note for \(fmt(tradeDate, "dd-MM-yyyy"))", date: tradeDate,
                                   body: "Dear \(Self.kabir),\n\nPlease find attached the contract note for trades executed on \(fmt(tradeDate, "dd-MM-yyyy")).",
                                   attachments: [.init(fileName: "CN_\(fmt(tradeDate, "yyyyMMdd")).pdf", mimeType: "application/pdf", data: note)]))
        answers[22] = answer("contract_note", ["institution": "Zerodha", "holder": .string(Self.kabir), "statement_date": .string(iso(tradeDate)),
                                               "accounts": [["ref": "ZK4821", "kind": "demat", "institution": "Zerodha", "name": "", "holder": .string(Self.kabir),
                                                             "opening_balance": "", "closing_balance": "", "currency": "INR"]],
                                               "investment_transactions": [["account_ref": "ZK4821", "date": .string(iso(tradeDate)), "type": "buy",
                                                                            "name": "INFY", "isin": "INE009A01021", "symbol": "INFY", "kind": "stock_in",
                                                                            "units": .number(qty), "price": .number(price), "amount": .number(net),
                                                                            "ref": "CNT-26/27-1234567"]]])
        cover(32)

        // Term cover premium receipt (sample 23, cover 33).
        let paid = thisMonthDay(2)
        let receipt = SampleFiles.pdf([
            "HDFC LIFE INSURANCE COMPANY LIMITED", "PREMIUM RECEIPT", "",
            "Policy holder : \(Self.kabir)", "Policy number : 21345678", "Plan          : HDFC Life Click 2 Protect Super (term plan)",
            "Sum assured   : Rs. 1,00,00,000", "Premium paid  : Rs. 14,160.00 on \(fmt(paid, "dd-MM-yyyy"))   Mode: Yearly",
            "Next premium due: \(fmt(addYears(1, to: paid), "dd-MM-yyyy"))", "Policy term   : 02-11-2023 to 02-11-2058", "", footer(23, "receipt"),
        ], fontSize: 9)
        addEmail(0, "03.eml", mail(33, from: "HDFC Life <service@hdfclife.com>", to: 0, subject: "Premium received - thank you",
                                   date: paid, body: "Dear \(Self.kabir),\n\nThank you. Your premium has been received. The receipt is attached.",
                                   attachments: [.init(fileName: "Premium_Receipt.pdf", mimeType: "application/pdf", data: receipt)]))
        answers[23] = answer("insurance", ["institution": "HDFC Life", "holder": .string(Self.kabir),
                                           "insurance_policies": [["insurer": "HDFC Life", "kind": "term", "name": "Click 2 Protect Super", "number_ref": "21345678",
                                                                   "sum_assured": 10_000_000, "premium": 14_160, "frequency": "yearly",
                                                                   "next_due": .string(iso(addYears(1, to: paid))), "start_date": "2023-11-02",
                                                                   "end_date": "2058-11-02", "fund_value": ""]]])
        cover(33)

        // Mail that isn't about money: these senders are left unticked.
        addEmail(0, "04.eml", mail(nil, from: "Weekend Trips <news@weekendtrips.example>", to: 0, subject: "Ten weekend trips from Delhi",
                                   date: add(-3, to: today), body: "Hills, lakes and forts within five hours of Delhi."))
        addEmail(0, "05.eml", mail(nil, from: "Rohan <rohan.friend@example.com>", to: 0, subject: "Dinner on Saturday?",
                                   date: add(-2, to: today), body: "Are you free on Saturday evening?"))
        addEmail(0, "06.eml", mail(nil, from: "Kotak Mahindra Bank <noreply@kotak.com>", to: 0, subject: "OTP for your net banking login",
                                   date: add(-1, to: today), body: "Your one time password is 481920. Do not share it with anyone."))
    }

    mutating func riyaMail() {
        // A fixed deposit booked by email (sample 24).
        let booked = thisMonthDay(3)
        let maturity = addYears(1, to: booked)
        addEmail(2, "01.eml", mail(24, from: "HDFC Bank <fixeddeposits@hdfcbank.net>", to: 2, subject: "Your Fixed Deposit has been booked", date: booked, body: """
        Dear \(Self.riya),

        Your Fixed Deposit has been booked successfully.

        Deposit account number: XXXXXXXX4521
        Principal: Rs. 1,00,000.00
        Rate of interest: 7.25% p.a.
        Start date: \(fmt(booked, "dd-MM-yyyy"))
        Maturity date: \(fmt(maturity, "dd-MM-yyyy"))
        Maturity amount: Rs. 1,07,450.00
        Interest payout: Reinvest (cumulative)
        """))
        answers[24] = answer("fd", ["institution": "HDFC Bank", "holder": .string(Self.riya),
                                    "fixed_deposits": [["bank": "HDFC Bank", "number_ref": "XXXXXXXX4521", "principal": 100_000, "rate": 7.25,
                                                        "start_date": .string(iso(booked)), "maturity_date": .string(iso(maturity)),
                                                        "maturity_amount": 107_450, "payout": "cumulative"]]])

        // A fund statement attached to an email (sample 25, cover 35).
        let funds = [
            FundLine(folio: "910101234567", amc: "Axis Mutual Fund", isin: "INF846K01EH3", name: "Axis Midcap Fund - Direct Plan - Growth",
                     units: 612.448, nav: 142.88, invested: 72_000),
            FundLine(folio: "477712345678", amc: "Nippon India Mutual Fund", isin: "INF204K01K15", name: "Nippon India Small Cap Fund - Direct Plan - Growth",
                     units: 301.902, nav: 201.99, invested: 54_000),
        ]
        let (lines, total, accounts, holdings) = fundStatement(funds, holder: Self.riya, pan: "BNMPS9012R", address: Self.riyaAddress,
                                                                title: ["KFIN TECHNOLOGIES LIMITED", "ACCOUNT STATEMENT"], n: 25)
        addEmail(2, "02.eml", mail(35, from: "KFintech <statements@kfintech.com>", to: 2, subject: "Your mutual fund account statement",
                                   date: thisMonthDay(2), body: "Dear Investor,\n\nPlease find attached your account statement for the period ended \(fmt(end, "dd-MM-yyyy")).",
                                   attachments: [.init(fileName: "KFintech_Account_Statement.pdf", mimeType: "application/pdf", data: SampleFiles.pdf(lines, fontSize: 7.6))]))
        answers[25] = answer("cas", ["institution": "KFintech", "holder": .string(Self.riya), "statement_date": .string(iso(end)), "period_end": .string(iso(end)),
                                     "statement_total": .number(total), "accounts": .array(accounts), "holdings": .array(holdings)])
        cover(35)

        addEmail(2, "03.eml", mail(nil, from: "Zomato <noreply@zomato.com>", to: 2, subject: "Your Zomato order from Burger Point",
                                   date: add(-1, to: today), body: "Your order is on its way."))
    }

    mutating func lataMail() {
        // A bank alert for a payment that is also in the statement (sample 26), and one after it (sample 27).
        let l = sbiLedger
        if let row = l.rows.last(where: { $0.txn.description.contains("RELIANCE FRESH") }) {
            addEmail(1, "01.eml", mail(26, from: "SBI Alerts <cbssbi.cas@alerts.sbi.co.in>", to: 1, subject: "Transaction alert for your SBI account",
                                       date: row.txn.date, body: """
            Dear Customer,

            Your A/C XXXXX67890 has been debited by Rs. \(inr(row.txn.amount)) on \(fmt(row.txn.date, "dd-MM-yy")) for UPI transfer to RELIANCE FRESH.
            UPI Ref No \(row.txn.ref). If not done by you, call 1800 1234 (toll free). -SBI
            """))
            answers[26] = answer("bank_statement", ["institution": "SBI", "holder": "",
                                                    "accounts": [["ref": "XXXXX67890", "kind": "bank", "institution": "SBI", "name": "", "holder": "",
                                                                  "opening_balance": "", "closing_balance": "", "currency": "INR"]],
                                                    "transactions": [["account_ref": "XXXXX67890", "date": .string(iso(row.txn.date)),
                                                                      "description": "UPI transfer to RELIANCE FRESH", "amount": .number(row.txn.amount),
                                                                      "direction": "out", "balance_after": "", "ref": .string(row.txn.ref)]]])
        }
        let billDate = today
        addEmail(1, "02.eml", mail(27, from: "SBI Alerts <cbssbi.cas@alerts.sbi.co.in>", to: 1, subject: "Transaction alert for your SBI account",
                                   date: billDate, body: """
        Dear Customer,

        Your A/C XXXXX67890 has been debited by Rs. 2,310.00 on \(fmt(billDate, "dd-MM-yy")) for UHBVN electricity bill payment. -SBI
        """))
        answers[27] = answer("bank_statement", ["institution": "SBI", "holder": "",
                                                "accounts": [["ref": "XXXXX67890", "kind": "bank", "institution": "SBI", "name": "", "holder": "",
                                                              "opening_balance": "", "closing_balance": "", "currency": "INR"]],
                                                "transactions": [["account_ref": "XXXXX67890", "date": .string(iso(billDate)),
                                                                  "description": "UHBVN electricity bill payment", "amount": 2_310, "direction": "out",
                                                                  "balance_after": "", "ref": ""]]])

        // A locked fund statement attached to an email; its password is saved (sample 28, cover 38).
        let funds = [
            FundLine(folio: "21345678", amc: "SBI Mutual Fund", isin: "INF200K01QX4", name: "SBI Large Cap Fund - Direct Plan - Growth",
                     units: 1_850.214, nav: 107.051, invested: 1_60_000),
            FundLine(folio: "12345678/12", amc: "HDFC Mutual Fund", isin: "INF179K01WA6", name: "HDFC Balanced Advantage Fund - Direct Plan - Growth",
                     units: 412.66, nav: 575.23, invested: 2_00_000),
            FundLine(folio: "9876543/21", amc: "ICICI Prudential Mutual Fund", isin: "INF109K01BL4", name: "ICICI Prudential Large Cap Fund - Regular Plan - Growth",
                     units: 1_320.5, nav: 111.02, invested: 1_20_000),
        ]
        let (lines, total, accounts, holdings) = fundStatement(funds, holder: Self.lata, pan: "AQWPS5678L", address: Self.lataAddress,
                                                                title: ["CONSOLIDATED ACCOUNT STATEMENT", "CAMS and KFintech"], n: 28)
        addEmail(1, "03.eml", mail(38, from: "CAMS <donotreply@camsonline.com>", to: 1, subject: "Consolidated Account Statement",
                                   date: thisMonthDay(6), body: "Dear Investor,\n\nYour Consolidated Account Statement is attached. Open it with the password you set.",
                                   attachments: [.init(fileName: "CAS_\(fmt(end, "MMMyyyy")).pdf", mimeType: "application/pdf",
                                                       data: SampleFiles.pdf(lines, password: SampleHousehold.savedPasswords[1].secret, fontSize: 7.4))]))
        answers[28] = answer("cas", ["institution": "CAMS", "holder": .string(Self.lata), "statement_date": .string(iso(end)), "period_end": .string(iso(end)),
                                     "statement_total": .number(total), "accounts": .array(accounts), "holdings": .array(holdings)])
        cover(38)

        addEmail(1, "04.eml", mail(nil, from: "Community Centre <info@communitycentre.example>", to: 1, subject: "Satsang timings this week",
                                   date: add(-2, to: today), body: "Evening satsang is at 6 pm on Thursday and Sunday."))
    }

    func fundStatement(_ funds: [FundLine], holder: String, pan: String, address: [String], title: [String], n: Int)
        -> (lines: [String], total: Double, accounts: [JSONValue], holdings: [JSONValue]) {
        var lines = title + ["Statement as on \(fmt(end, "dd-MM-yyyy"))", "", "Investor : \(holder)", "PAN      : \(pan)",
                             "Address  : \(address.joined(separator: ", "))", ""]
        var total = 0.0
        var accounts: [JSONValue] = []
        var holdings: [JSONValue] = []
        for f in funds {
            let v = r2(f.units * f.nav)
            total += v
            lines += ["Folio No: \(f.folio)   \(f.amc)", "\(f.isin)  \(f.name)",
                      "   Closing Units: \(String(format: "%.3f", f.units))   NAV: \(String(format: "%.4f", f.nav))   Market value: \(inr(v))   Cost: \(inr(f.invested))", ""]
            accounts.append(["ref": .string(f.folio), "kind": "folio", "institution": .string(f.amc), "name": "", "holder": .string(holder),
                             "opening_balance": "", "closing_balance": "", "currency": "INR"])
            holdings.append(["account_ref": .string(f.folio), "kind": "mutual_fund", "name": .string(f.name), "isin": .string(f.isin), "symbol": "",
                             "plan": f.name.contains("Regular") ? "regular" : "direct", "metal": "", "units": .number(f.units), "price": .number(f.nav),
                             "value": .number(v), "invested": .number(f.invested), "avg_cost": "", "currency": "INR", "as_of": .string(iso(end))])
        }
        total = r2(total)
        lines += ["Total market value: \(inr(total))", "", footer(n)]
        return (lines, total, accounts, holdings)
    }

    // MARK: - Typed in by hand

    struct Typed {
        var properties: [(values: [String: JSONValue], owners: [(Person, Double)])]
        var metals: [(Person, [String: JSONValue])]
    }

    var typed: Typed {
        let today = iso(self.today)
        return Typed(
            properties: [
                (["name": "Family house in Rohtak", "kind": "house", "city": "Rohtak", "area": 220, "area_unit": "gaj", "bought_on": "1998-04-10",
                  "cost": 1_800_000, "value": 13_500_000, "value_date": .string(today), "property_tax_yearly": 4_200,
                  "tax_due": .string(iso(add(40, to: self.today))), "note": "Made-up sample"], [(.mother, 100)]),
                (["name": "Flat in Noida", "kind": "flat", "city": "Noida", "area": 1_150, "area_unit": "sqft", "bought_on": "2019-07-12",
                  "cost": 6_200_000, "value": 8_800_000, "value_date": .string(today), "rent_monthly": 24_000, "tenant": "Amit Verma (made-up)",
                  "property_tax_yearly": 7_800, "tax_due": .string(iso(add(75, to: self.today))), "note": "Made-up sample"], [(.mother, 50), (.me, 50)]),
                (["name": "Plot near Sonipat", "kind": "plot", "city": "Sonipat", "area": 300, "area_unit": "gaj", "bought_on": "2011-02-01",
                  "cost": 900_000, "value": 4_800_000, "value_date": .string(today), "note": "Made-up sample"], [(.mother, 50), (.me, 25), (.sister, 25)]),
            ],
            metals: [
                (.mother, ["metal": "gold", "form": "jewellery", "description": "Bangles and necklace", "grams": 140, "purity": "22K",
                           "cost": 640_000, "value": 1_736_000, "value_date": .string(today)]),
                (.mother, ["metal": "silver", "form": "other", "description": "Puja utensils", "grams": 1_000, "purity": "925",
                           "cost": 62_000, "value": 150_000, "value_date": .string(today)]),
                (.sister, ["metal": "gold", "form": "coin", "description": "Gold coins", "grams": 20, "purity": "24K",
                           "cost": 128_000, "value": 270_000, "value_date": .string(today)]),
            ])
    }
}
