import Foundation

/// Sorts bank transactions into simple categories on the Mac. Harsh's own corrections become rules
/// and win over the built-in words.
public struct Categorizer: Sendable {
    public static let spendingCategories = ["Groceries", "Food", "Shopping", "Bills", "Phone and internet", "Fuel", "Travel",
                                            "Rent", "Health", "Education", "Insurance", "Investments", "Loan payments", "Cash",
                                            "Fees and charges", "Gifts and family", "Entertainment", "Home", "Taxes", "Card bills", "Other"]
    public static let incomeCategories = ["Pension", "Salary", "Rent received", "Family business", "Interest", "Dividends",
                                          "Refunds", "Investments sold", "Gifts and family", "Other income"]

    /// Money moved into or out of one of the family's own fixed deposits: neither spending nor income, so it counts on
    /// neither page, and it shows as "Fixed deposit opened" or "Fixed deposit matured" (Harsh, 14 December 2026, on
    /// issue #143: "Can't we just label a transaction like this as an FD, just to be transparent about it? Because it is
    /// not a spending, first of all. And when an FD matures, it is not an income. Opening an FD is a kind of an
    /// investment.").
    public static let fixedDeposit = "Fixed deposit"

    /// The family's own money moving: a family transfer or a fixed deposit. These rows carry the transfer mark, which
    /// keeps them out of every spending and income sum.
    public static func ownMoneyMoving(_ category: String?) -> Bool {
        category == "Transfer" || category == fixedDeposit
    }

    /// A category as the app shows it: a family transfer in Harsh's words, a fixed deposit by which way the money went
    /// ("Fixed deposit" when that isn't known, as for a change to several rows), any other as it is.
    public static func shown(_ category: String?, direction: String? = nil) -> String? {
        guard category == fixedDeposit, let direction else { return FamilyTransfers.shown(category) }
        return direction == "in" ? "Fixed deposit matured" : "Fixed deposit opened"
    }

    public let rules: [CategoryRule]

    public init(rules: [CategoryRule]) { self.rules = rules }

    static let builtIn: [(words: [String], category: String, direction: String?)] = [
        (["PENSION", "PCDA", "SPARSH", "DPDC"], "Pension", "in"),
        (["SALARY", "SAL CR", "PAYROLL"], "Salary", "in"),
        (["RENT RECEIVED", "=RENT"], "Rent received", "in"),
        (["INT.PD", "INT PD", "INTEREST CREDIT", "INT CREDIT", "SB INT", "INTEREST PAID", "CREDIT INTEREST", "FD INT", "INT ON FD",
          "INTEREST ON FD", "INT ON FIXED", "INTEREST ON FIXED", "INT ON TERM", "INTEREST ON TERM", "DEPOSIT INT"], "Interest", "in"),
        // After interest, so the interest a deposit pays stays income; before the rest, so a deposit's closing isn't
        // taken for an investment sold or a refund. Never "DEP" or a bare "FD": SBI prints "DEP TFR" on money in from
        // anyone, and payment codes hold the letters FD (the family's statements, counted on the Mac, 14 December 2026).
        // Nor "MATURITY" alone: an insurance policy's or a recurring deposit's maturity is income.
        (["FUNDING OF FD", "FD FUNDING", "TRF TO FD", "TRANSFER TO FD", "FD BOOKING", "FIXED DEPOSIT", "TERM DEPOSIT", "=STDR",
          "FD CLOSURE", "FD CLOSED", "FD PREMAT", "FD MATUR", "FD LIQUIDATION", "FD REDEMPTION", "FD PROCEEDS", "TRF FROM FD",
          "TRANSFER FROM FD"], fixedDeposit, nil),
        (["DIVIDEND", "DIV ", "ACH CR"], "Dividends", "in"),
        (["REFUND", "REVERSAL", "CASHBACK"], "Refunds", "in"),
        (["REDEMPTION", "REDEEM"], "Investments sold", "in"),
        (["BIGBASKET", "BLINKIT", "ZEPTO", "DMART", "GROFERS", "INSTAMART", "JIOMART", "MORE RETAIL", "SPENCER", "GROCERY", "GROCERIES", "KIRANA", "NATURES BASKET",
          "RELIANCE FRESH", "RELIANCE SMART", "DAIRY", "=MILK", "SUPERMARKET"], "Groceries", "out"),
        (["SWIGGY", "ZOMATO", "DOMINOS", "MCDONALD", "KFC", "STARBUCKS", "RESTAURANT", "CAFE", "PIZZA", "EATSURE", "BURGER"], "Food", "out"),
        (["AMAZON", "FLIPKART", "MYNTRA", "AJIO", "NYKAA", "MEESHO", "CROMA", "RELIANCE DIGITAL", "DECATHLON", "IKEA"], "Shopping", "out"),
        (["AIRTEL", "JIO", "VODAFONE", "VI POSTPAID", "BSNL", "ACT FIBERNET", "BROADBAND", "HATHWAY", "TATA PLAY", "DTH"], "Phone and internet", "out"),
        (["ELECTRICITY", "BESCOM", "MSEDCL", "TATA POWER", "ADANI ELEC", "BSES", "KSEB", "UHBVN", "DHBVN", "WATER BILL", "GAS BILL", "MAHANAGAR GAS", "INDANE", "BHARATGAS", "HP GAS", "BILLDESK", "BBPS"], "Bills", "out"),
        (["PETROL", "FUEL", "HPCL", "IOCL", "BPCL", "INDIAN OIL", "SHELL", "HP PAY"], "Fuel", "out"),
        (["UBER", "OLA", "RAPIDO", "IRCTC", "INDIGO", "AIR INDIA", "VISTARA", "MAKEMYTRIP", "GOIBIBO", "REDBUS", "FASTAG", "METRO", "CLEARTRIP", "AKASA"], "Travel", "out"),
        (["=RENT"], "Rent", "out"),
        (["CREDIT CARD", "CC BILL", "CC PAYMENT", "CARD BILL", "CRED CLUB"], "Card bills", "out"),
        (["HOSPITAL", "PHARMACY", "APOLLO", "MEDPLUS", "1MG", "PHARMEASY", "NETMEDS", "CLINIC", "DIAGNOSTIC", "PRACTO", "MEDICAL"], "Health", "out"),
        (["SCHOOL", "COLLEGE", "UNIVERSITY", "TUITION", "COURSERA", "UDEMY", "BYJU", "FEES"], "Education", "out"),
        (["LIC ", "LICI", "INSURANCE", "PREMIUM", "STAR HEALTH", "HDFC LIFE", "ICICI PRU", "MAX LIFE", "BAJAJ ALLIANZ", "NIVA BUPA", "ACKO", "POLICYBAZAAR"], "Insurance", "out"),
        (["MUTUAL FUND", "SIP", "=PPF", "RD INSTAL", "ZERODHA", "GROWW", "KOTAK SEC", "CAMS", "KFIN", "BSE STAR", "NSE CLEARING", "ICCL", "INDIAN CLEARING", "ONE CENTURION", "CASHFREE*ONE"], "Investments", "out"),
        (["EMI", "LOAN", "ECS LOAN", "NACH"], "Loan payments", "out"),
        (["ATM", "CASH WDL", "CASH WITHDRAWAL", "ATW", "NWD"], "Cash", "out"),
        (["CHARGES", "CHRG", "FEE", "GST", "SMS ALERT", "AMC CHARGES", "PENALTY", "MIN BAL"], "Fees and charges", "out"),
        (["NETFLIX", "SPOTIFY", "HOTSTAR", "PRIME VIDEO", "BOOKMYSHOW", "PVR", "INOX", "YOUTUBE", "APPLE.COM", "GOOGLE PLAY"], "Entertainment", "out"),
        (["URBAN COMPANY", "PEPPERFRY", "HOME CENTRE", "HARDWARE", "PAINTS"], "Home", "out"),
        (["INCOME TAX", "TDS", "ADVANCE TAX", "PROPERTY TAX", "MUNICIPAL", "CBDT", "GST PAYMENT"], "Taxes", "out"),
    ]

    /// A stable key for "transactions like this one", the place a row comes from: letters only, no numbers or reference
    /// codes, and never a part made only of words that say how the money moved or through which bank ("NEFT CR", "CHQ DEP",
    /// "TO TRANSFER", "DIRECT DR", "STATE BANK OF INDIA"): banks print those on rows from anyone, so filing one such row
    /// would reach every payer's (review of pull request 142; "DIRECT" for a direct debit and "CAS PRES" for a cheque the
    /// family's statements print). Two more parts are passed over for the same reason (issue #147): the account holder's
    /// own name, which many banks print first on money coming in ("NEFT CR/MEERA TESTKU/MADE UP TENANT" in Meera's account
    /// is from the tenant), and a payment gateway's name printed before the shop's ("UPI/DR/RAZORPAY/MADE UP CAFE" is from
    /// the cafe). Empty when the row names no place of its own: a pick on it then changes that row alone.
    public static func merchantKey(_ description: String, holder: [String] = []) -> String {
        let tails = handleTails(description)
        return keyParts(description).first { !holdersOwn($0, holder, tails: tails) && !gateway($0) } ?? ""
    }

    /// The holder's own name: whole or cut short, as `FamilyTransfers.holderOnly` reads it, or run together into one word
    /// as a UPI handle prints it ("meeratestkumar@okaxis" gives "MEERATESTKUMAR", "meera.t@oksbi" gives "MEERAT"). Banks
    /// print it on rows from anyone, so it never names the place (review of pull request 158, finding 2). `tails`: the
    /// row's handles, as `handleTails` reads them.
    static func holdersOwn(_ part: String, _ holder: [String], tails: [String: String]) -> Bool {
        FamilyTransfers.holderOnly(part, holder) || holdersHandle(part, holder, tails: tails)
    }

    /// One word made only of the holder's name parts run together, two or more of them, the first name whole among them
    /// and the last part perhaps cut short. Cut to four letters or more it is hers, as `FamilyTransfers.cutShort` reads a
    /// name ("MEERATEST"). Cut to fewer, only when the row prints it as a UPI handle with a dot, an underscore or a hyphen
    /// before those letters ("meera.t@oksbi"): run straight on, it is often a payer's own name, as "ANUSHA" (made up) would
    /// be in the account of a holder named Anu Sharma (review of pull request 158, round 2). An initial with the surname
    /// ("MTESTKUMAR") may be anyone in the family, as "M TESTKUMAR" may, so it is not the holder's.
    static func holdersHandle(_ part: String, _ holder: [String], tails: [String: String]) -> Bool {
        guard !part.contains(" "), let first = holder.first, holder.count >= 2, part.contains(first) else { return false }
        func covered(_ rest: Substring, by left: [String], pieces: Int) -> Bool {
            if rest.isEmpty { return pieces >= 2 }
            for (i, name) in left.enumerated() {
                var others = left
                others.remove(at: i)
                if rest.hasPrefix(name), covered(rest.dropFirst(name.count), by: others, pieces: pieces + 1) { return true }
                if pieces >= 1, name.hasPrefix(rest), rest.count >= 4 || tails[part] == String(rest) { return true }
            }
            return false
        }
        return covered(Substring(part), by: holder, pieces: 0)
    }

    /// The UPI handles a row prints, by the letters of the name before "@", each with the letters after the name's last
    /// dot, underscore or hyphen: "meera.t@oksbi" gives "MEERAT" with "T". A handle with none of these is left out.
    static func handleTails(_ description: String) -> [String: String] {
        var tails: [String: String] = [:]
        for before in description.uppercased().components(separatedBy: "@").dropLast() {
            let name = String(before.reversed().prefix { $0.isLetter || $0.isNumber || ".-_".contains($0) }.reversed())
            guard let cut = name.lastIndex(where: { ".-_".contains($0) }) else { continue }
            tails[name.filter(\.isLetter)] = String(name[name.index(after: cut)...].filter(\.isLetter))
        }
        return tails
    }

    /// Whether the row's place comes only after the holder's own name, as many banks print money coming in ("NEFT
    /// CR/MEERA TESTKU/RENT" in Meera's account). The part after the name may be the payer, or only a note the payer
    /// typed: "RENT" there may be any tenant's rent, or Meera's own money moved from another account. So a pick of family
    /// money or a deposit on such a row changes that row alone: it is never remembered, and it never reaches, or is taken
    /// by, another row (review of pull request 158, finding 1, keeping the guard of pull request 142).
    public static func foundPastTheHolder(_ description: String, holder: [String]) -> Bool {
        let tails = handleTails(description)
        for part in keyParts(description) {
            if holdersOwn(part, holder, tails: tails) { return true }
            if !gateway(part) { return false }
        }
        return false
    }

    /// The place a pick of this category remembers for a row, and spreads by: none for family money or a deposit on a
    /// row whose place comes only after the holder's own name (`foundPastTheHolder`).
    public static func pickKey(_ description: String, holder: [String], category: String) -> String {
        ownMoneyMoving(category) && foundPastTheHolder(description, holder: holder) ? "" : merchantKey(description, holder: holder)
    }

    /// The row's parts that can name a place, in the order printed (issue #147):
    /// - A part that ends with the way the money moved (NEFT, IMPS, RTGS or UPI) is the bank's own opening line, whatever
    ///   is printed before it: some statements print the branch's name over "DEP TFR", so the letters come out jumbled
    ///   ("Q DUEMPZ TVFKR NEFT", made up), and such a part would otherwise stand for every payer's money in (the family's
    ///   statements, read on the Mac, 14 December 2026). A part with a name after the way the money moved ("NEFT TO MADE
    ///   UP TENANT") still names its place.
    /// - A UPI handle's bank ("@axisbank", "@ybl") is how the money moved, not who was paid, and a bank's name run into
    ///   one word ("YESBANK") is a bank like the others, so neither is a place.
    static func keyParts(_ description: String) -> [String] {
        let skip: Set<String> = ["UPI", "NEFT", "IMPS", "RTGS", "POS", "ECOM", "PAYMENT", "TRANSFER", "TO", "FROM", "BY", "DR", "CR", "INB",
                                 "MB", "BIL", "INF", "ACH", "NACH", "OKAXIS", "OKHDFCBANK", "OKICICI", "OKSBI", "YBL", "PAYTM", "IBL", "AXL",
                                 "PAID", "SENT", "RECEIVED", "MMT", "REF", "TXN", "DIRECT", "CAS", "PRES"]
        let handlesBankless = description.uppercased().replacingOccurrences(of: "@[A-Z0-9.]+", with: "", options: .regularExpression)
        return handlesBankless.components(separatedBy: CharacterSet(charactersIn: "/|:-*@#"))
            .filter { $0.filter(\.isNumber).count < 3 }  // reference numbers and bank codes are not the merchant
            .map { $0.filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 && !$0.split(separator: " ").allSatisfy { w in
                w.count < 3 || skip.contains(String(w)) || FamilyTransfers.filler.contains(String(w)) || w.hasSuffix("BANK")
            } }
            .filter { part in (part.split(separator: " ").last { $0.count >= 3 }).map { !moneyMoved.contains(String($0)) } ?? true }
    }

    /// The ways the money moved, as a bank's opening line ends with them.
    static let moneyMoved: Set<String> = ["NEFT", "IMPS", "RTGS", "UPI"]

    /// Whether a remembered place is one by the rules above, for a row of this holder's that prints these handles.
    static func stillAPlace(_ pattern: String, holder: [String], tails: [String: String]) -> Bool {
        keyParts(pattern) == [pattern] && !holdersOwn(pattern, holder, tails: tails) && !gateway(pattern)
    }

    /// Payment gateways and apps that collect for many shops, schools and companies, and print their own name before the
    /// one paid. A part made only of such a name and the words of a company's name ("RAZORPAY SOFTWARE PVT LTD") is not
    /// the place (issue #147).
    static let gateways: Set<String> = ["RAZORPAY", "RAZORPAYX", "PAYU", "PAYUMONEY", "CASHFREE", "BILLDESK", "CCAVENUE", "PHONEPE",
                                        "GPAY", "GOOGLEPAY", "BHARATPE", "JUSPAY", "EASEBUZZ", "INSTAMOJO", "PINELABS"]
    static let companyWords: Set<String> = ["PVT", "PRIVATE", "LTD", "LIMITED", "SOFTWARE", "PAYMENTS", "PAYMENT", "SERVICES",
                                            "SOLUTIONS", "TECHNOLOGIES", "INDIA", "GATEWAY"]
    static func gateway(_ part: String) -> Bool {
        let words = part.split(separator: " ").map(String.init)
        return words.contains(where: gateways.contains)
            && words.allSatisfy { gateways.contains($0) || companyWords.contains($0) || $0.count < 3 }
    }

    /// A row that only mentions a deposit is not the deposit moving: the words that say what the money was win over the
    /// deposit words. Going out, tax, a charge or a penalty on a deposit, a loan or an overdraft against one, or interest
    /// on one is money spent ("TDS ON FIXED DEPOSIT INTEREST", "FD PREMAT CLOSURE PENALTY", "LOAN AGAINST FIXED DEPOSIT
    /// EMI"); "TAX" counts only when "SAVER", "SAVING" or "SAVINGS" isn't beside it, because a tax-saver deposit is a
    /// deposit ("TRF TO TAX SAVER FIXED DEPOSIT"). Coming in, a refund of a tax or a charge is a refund
    /// (`refundAroundADeposit`), and the interest a deposit pays is Interest ("INT PAID ON TERM DEPOSIT", "STDR INTEREST"),
    /// unless the deposit's own money is coming back with it (`depositComingBack`). Review of the fixed-deposit pull
    /// request, rounds 1 to 4.
    static let spentOnADeposit: Set<String> = ["TDS", "CHARGE", "CHARGES", "CHRG", "PENALTY", "PENAL", "FEE", "FEES", "GST",
                                               "LOAN", "EMI", "OD", "OVERDRAFT", "INT", "INTT", "INTEREST"]
    static let taxSaver: Set<String> = ["SAVER", "SAVING", "SAVINGS"]
    static let depositInterest: Set<String> = ["INT", "INTT", "INTEREST"]
    /// The deposit's own money coming back: a word that starts with one of `depositClosing`, the word PRIN or PRINCIPAL, or
    /// one of the deposit list's own phrases for money coming back. Such a credit is the deposit matured even when its
    /// interest comes with it ("FD CLOSURE PROCEEDS INCL INTEREST", "TRF FROM FD 0012 PRIN+INT").
    static let depositClosing = ["CLOS", "MATUR", "PREMAT", "PROCEEDS", "LIQUIDAT", "REDEMPTION", "REDEEM"]
    static let depositPrincipal: Set<String> = ["PRIN", "PRINCIPAL"]
    static let depositReturning = ["TRF FROM FD", "TRANSFER FROM FD"]
    /// The interest words that name a deposit only by the letters FD. They file a credit as Interest before the deposit
    /// words are looked at, so a credit that holds one of them and also says the deposit's money is coming back is
    /// checked first ("FD INT AND PRIN 0012" is the deposit matured).
    static let depositInterestPhrases = ["FD INT", "INT ON FD", "INTEREST ON FD"]

    static func depositComingBack(_ words: Set<String>, _ upper: String) -> Bool {
        words.contains { w in depositClosing.contains { w.hasPrefix($0) } } || !words.isDisjoint(with: depositPrincipal)
            || depositReturning.contains { upper.contains($0) }
    }

    /// Money in that holds the deposit words but is the interest the deposit pays.
    static func interestOnADeposit(_ words: Set<String>) -> Bool { !words.isDisjoint(with: depositInterest) }

    /// Money in that holds the deposit words but is a refund of something the family paid: a cashback, or a refund word
    /// beside what counts as money spent on a deposit going out (`spentAroundADeposit`: a tax, a charge, a loan, an
    /// overdraft or interest), such as "TDS REFUND ON FD CLOSURE" or "REVERSAL LOAN AGAINST FIXED DEPOSIT EMI". Any other
    /// reversal is the deposit's own money coming back ("FD BOOKING REVERSAL", "REVERSAL TRF TO TAX SAVER FIXED
    /// DEPOSIT"), as a sweep reversal is the family's own money (Importer). Both directions use the one rule, so a refund
    /// is always of something that counted as spent. Review of the fixed-deposit pull request, rounds 3 and 4.
    static let refundWords = ["REFUND", "REVERSAL"]
    static func refundAroundADeposit(_ words: Set<String>, _ upper: String) -> Bool {
        upper.contains("CASHBACK") || (refundWords.contains { upper.contains($0) } && spentAroundADeposit(words))
    }

    /// Money in on a deposit row whose words point two ways, so TSP asks in Needs you instead of guessing (Harsh, 14
    /// December 2026: "We can just keep using that list so that TSP can send any other doubts or confusions it may
    /// have."). Two kinds, from the fifth review of the fixed-deposit pull request:
    /// - a refund word with interest, a loan or an overdraft beside the deposit's own money coming back: "FD PREMAT
    ///   CLOSURE INT REVERSAL" may be interest given back or the deposit closing;
    /// - a refund of tax, with SAVER, SAVING or SAVINGS anywhere in the row: "TAX REFUND ON TAX SAVER FIXED DEPOSIT" may
    ///   be a tax refund or the deposit, and so may "TAX REFUND ON FIXED DEPOSIT CR TO SAVINGS AC", where TSP can't tell
    ///   a savings account from a tax-saver deposit. "TAX SAVER" alone names the deposit ("REVERSAL TRF TO TAX SAVER
    ///   FIXED DEPOSIT" is the deposit matured).
    /// A refund of a charge (TDS, a penalty, a fee, GST) is still a refund, as Harsh chose in round 3.
    static let chargeOnADeposit: Set<String> = ["TDS", "CHARGE", "CHARGES", "CHRG", "PENALTY", "PENAL", "FEE", "FEES", "GST"]
    static func unclearAroundADeposit(_ words: Set<String>, _ upper: String) -> Bool {
        guard refundWords.contains(where: { upper.contains($0) }), words.isDisjoint(with: chargeOnADeposit) else { return false }
        let list = upper.split(whereSeparator: { !$0.isLetter }).map(String.init)
        let aTax = list.indices.contains { i in list[i] == "TAX" && !(i + 1 < list.count && taxSaver.contains(list[i + 1])) }
        if aTax { return !words.isDisjoint(with: taxSaver) }
        return !words.isDisjoint(with: spentOnADeposit) && depositComingBack(words, upper)
    }

    /// A row that holds the deposit words and also says money was spent: tax, a charge, a loan, an overdraft or interest.
    /// Going out, it is that spending; coming in beside a refund word, it is a refund (`refundAroundADeposit`).
    static func spentAroundADeposit(_ words: Set<String>) -> Bool {
        !words.isDisjoint(with: spentOnADeposit) || (words.contains("TAX") && words.isDisjoint(with: taxSaver))
    }

    /// `holder`: the account holder's name. Banks print it on rows from anyone ("NEFT CR/ROHAN TESTKU/MADE UP TENANT"), so
    /// Harsh's remembered "Transfer" or "Fixed deposit", which take a row out of Spending and Income, is never taken from a
    /// key made only of it (review of pull request 142; the self-check of the fixed-deposit pull request), nor from a key
    /// found only after it (`foundPastTheHolder`, review of pull request 158).
    public func categorize(description: String, direction: String, holder: [String] = []) -> (category: String, by: String) {
        let key = Self.merchantKey(description, holder: holder)
        let upper = description.uppercased()
        if !key.isEmpty, let rule = rules.first(where: { $0.pattern == key && ($0.direction == nil || $0.direction == direction) }),
           !Self.ownMoneyMoving(rule.category) || !Self.foundPastTheHolder(description, holder: holder) {
            return (rule.category, "you")
        }
        // A remembered "Transfer" or "Fixed deposit" counts only for rows from the same place, above. Found inside other
        // words, a first name Harsh filed as family money ("MEERA") would take "MEERAJ TRADERS" out of income too (review of
        // pull request 142).
        // A choice an older version remembered from the holder's own name, a gateway's name or the bank's opening line is
        // not a place either, so it no longer reaches every row that prints those words (issue #147).
        let tails = Self.handleTails(description)
        for rule in rules where !Self.ownMoneyMoving(rule.category) && rule.pattern.count >= 4 && upper.contains(rule.pattern)
            && (rule.direction == nil || rule.direction == direction) && Self.stillAPlace(rule.pattern, holder: holder, tails: tails) {
            return (rule.category, "you")
        }
        // "=WORD" must be a whole word, so "RENT" is not found inside "CURRENT" or "PARENTS".
        let words = Set(upper.split(whereSeparator: { !$0.isLetter }).map(String.init))
        let found: ([String]) -> Bool = { list in list.contains { $0.hasPrefix("=") ? words.contains(String($0.dropFirst())) : upper.contains($0) } }
        // Money in on a deposit row: words that point two ways ask in Needs you, a refund of something spent is a refund,
        // and otherwise the deposit's own money coming back is the deposit matured, before any interest words, because the
        // whole credit is not income.
        if direction == "in",
           Self.builtIn.contains(where: { entry in entry.category == Self.fixedDeposit && found(entry.words) }) || found(Self.depositInterestPhrases) {
            if Self.unclearAroundADeposit(words, upper) { return ("Other income", "guess") }
            if Self.refundAroundADeposit(words, upper) { return ("Refunds", "rule") }
            if Self.depositComingBack(words, upper) { return (Self.fixedDeposit, "rule") }
        }
        for entry in Self.builtIn where entry.direction == nil || entry.direction == direction {
            guard found(entry.words) else { continue }
            if entry.category == Self.fixedDeposit {
                if direction == "in", Self.interestOnADeposit(words) { return ("Interest", "rule") }
                // Money spent around a deposit goes on to the other words below ("LOAN AGAINST FIXED DEPOSIT EMI" is a loan).
                if direction == "out", Self.spentAroundADeposit(words) { continue }
            }
            return (entry.category, "rule")
        }
        return (direction == "in" ? "Other income" : "Other", "guess")
    }
}
