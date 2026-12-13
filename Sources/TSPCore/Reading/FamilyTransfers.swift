import Foundation

/// Money moved between the family's own bank accounts is "Transferred money between family members": it is neither
/// spending nor income, so the family's figures count it once, where it first came in from outside (Harsh, 13 December
/// 2026: "Any money that is moved between any of the family accounts (whether it be the mother's account, my account, or
/// my sister's account), if we are just transferring money between accounts, should be labeled as "transferred money
/// between family members."").
///
/// A row is recognised from its own words, as the bank printed them, never by finding the same amount on the same day in
/// another account (Harsh: "they always show some detail about where it is going. We don't always have to guess based on
/// that X amount entered on this account and then, on the same day, X amount left"). It shows another family account's
/// number (masked, such as XXXX1234, or in full), says the money went to the owner's own account ("SELF TRANSFER", "OWN
/// A/C", a sweep), is a card's own "payment received" line, or names someone in the family in full. The names are the
/// family's own, as saved for each person, and nothing else (Harsh, 13 December 2026, naming himself, his mother and his
/// sister in full: "To make sure TSP identifies the right transactions as family transfers: only look out for the
/// following names"): a first name and the surname, which a bank may cut short ("TESTKU" for "TESTKUMAR") or split with a stray
/// space ("TEST KUMAR"), so a first name or an initial
/// alone is not enough. Another member's name counts wherever it is printed; the owner's own name only when the row names
/// nothing else, as on a move between Harsh's own two banks, because banks print the holder's name on a salary too. A name
/// counts only on a row the built-in words didn't file under a shop, bill, school, insurer or other payee, so "LIC
/// PREMIUM/MEERA TESTKUMAR" stays insurance. Money that comes in from outside, such as Mom's salary, stays income where it
/// first lands; only what she then sends on to Harsh or his sister is a transfer.
public enum FamilyTransfers {
    /// The label Harsh gave, shown wherever a transfer's category is. The category is still saved as "Transfer".
    public static let label = "Transferred money between family members"

    /// A category as the app shows it: "Transfer" in Harsh's words, any other as it is.
    public static func shown(_ category: String?) -> String? {
        category == "Transfer" ? label : category
    }

    /// A family member, by the parts of their name.
    public struct Member: Sendable, Equatable {
        public var personId: Int
        public var parts: [String]

        public init(personId: Int, name: String) {
            self.personId = personId
            parts = FamilyTransfers.words(name).filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) }
        }
    }

    /// A family account, by its number's digits, its kind and the words of its bank's name.
    public struct Account: Sendable, Equatable {
        public var id: Int
        public var personId: Int?
        public var digits: String
        public var kind: String
        public var bankWords: [String]

        public init(id: Int, personId: Int?, number: String?, kind: String = "bank", institution: String? = nil) {
            self.id = id
            self.personId = personId
            digits = (number ?? "").filter(\.isNumber)
            self.kind = kind
            bankWords = FamilyTransfers.words(institution ?? "")
        }
    }

    /// Everyone in the family and their bank accounts, cash, wallets and cards: the places a transfer moves money
    /// between. Paying a family card's bill from a family bank account is a move too, because the card's own purchases
    /// are the spending. A demat account or folio is not one, so buying a fund stays spending.
    public struct Family: Sendable {
        public var members: [Member]
        public var accounts: [Account]

        public init(members: [Member], accounts: [Account]) {
            self.members = members
            self.accounts = accounts
        }

        public static func load(_ db: SQLRunner) async throws -> Family {
            struct P: Decodable { let id: Int; let name: String }
            struct A: Decodable { let id: Int; let personId: Int?; let number: String?; let kind: String; let institution: String? }
            let people = try await db.rows(P.self, "select id, name from people order by id")
            let accounts = try await db.rows(A.self, """
            select id, person_id, number, kind, institution from accounts where kind in ('bank', 'cash', 'wallet', 'card') order by id
            """)
            return Family(members: people.map { Member(personId: $0.id, name: $0.name) },
                          accounts: accounts.map { Account(id: $0.id, personId: $0.personId, number: $0.number, kind: $0.kind,
                                                           institution: $0.institution) })
        }
    }

    /// Categories the built-in words give a payment to or from a person, where a family name can mean family money.
    /// Any other category the built-in words gave (a shop, bill, school, insurer, salary) names the payee or payer, so a
    /// family member's name in it is whose policy, fees or salary it was.
    static let personCategories: Set<String> = ["Other", "Other income", "Rent", "Rent received", "Gifts and family"]

    /// Words a bank prints around a name that say nothing about who else is involved: how the money moved (cheques and
    /// their clearing included), bank names and codes, and UPI handles.
    static let filler: Set<String> = [
        "NEFT", "IMPS", "RTGS", "UPI", "TRF", "TFR", "TRANSFER", "TRANSFERRED", "FROM", "FUND", "FUNDS", "INB", "INFT", "NET",
        "CHQ", "CHEQ", "CHEQUE", "CLG", "CLEARING", "CTS", "INWARD", "OUTWARD", "DEP", "DEPOSIT", "DEPOSITED",
        "BANKING", "MOB", "MOBILE", "ONLINE", "REF", "TXN", "PAYMENT", "SENT", "RECEIVED", "PAID", "CREDIT", "CREDITED",
        "DEBIT", "DEBITED", "MMT", "ACH", "BIL", "INF", "P2A", "P2P", "BANK", "LTD", "THE",
        "OKAXIS", "OKHDFCBANK", "OKICICI", "OKSBI", "YBL", "PAYTM", "IBL", "AXL",
        "HDFC", "HDFCBANK", "ICICI", "SBI", "SBIN", "STATE", "INDIA", "KOTAK", "KKBK", "MAHINDRA", "AXIS", "UTIB", "CANARA",
        "CNRB", "PNB", "PUNB", "PUNJAB", "NATIONAL", "BARB", "BARODA", "IDFC", "IDFB", "FIRST", "YES", "YESB", "INDUSIND",
        "INDB", "UNION", "UBIN", "IDBI", "FEDERAL", "FDRL",
    ]

    /// Whether a row in the family account `accountId` moves money to or from another family account, by its own words.
    /// `direction` is "in" or "out", and `category` is the one the built-in words gave the row.
    public static func isFamilyTransfer(_ description: String, accountId: Int, direction: String, category: String?,
                                        family: Family) -> Bool {
        guard let account = family.accounts.first(where: { $0.id == accountId }) else { return false }
        if Importer.looksLikeTransfer(description) { return true }
        let said = words(description)
        // A card's own "payment received" line: the bill paid from a bank account. A refund or cashback is not one.
        if account.kind == "card", direction == "in", said.contains("PAYMENT"),
           !said.contains(where: { ["REFUND", "REVERSAL", "CASHBACK"].contains($0) }) { return true }
        // Another family account by its number: masked with its last four digits, or in full.
        for a in family.accounts where a.id != accountId && a.digits.count >= 4 {
            if shows(description, account: a.digits) { return true }
        }
        // Names, only on a row paid to or from a person.
        guard personCategories.contains(category ?? "Other") else { return false }
        let bankWords = Set(family.accounts.flatMap(\.bankWords))
        // A member's full name: the first name and one more part of the name, which the bank may cut short or split
        // with a stray space.
        for m in family.members where m.parts.count >= 2 {
            let named = joined(said, parts: m.parts)
            guard named.contains(m.parts[0]),
                  m.parts.dropFirst().contains(where: { part in named.contains { cutShort($0, of: part) } }) else { continue }
            // Any member, the owner included, when nothing else in the row names anyone or anything, as on a move
            // between Harsh's own two banks.
            let rest = named.filter { w in
                w.count >= 3 && !w.contains(where: \.isNumber) && !w.allSatisfy({ $0 == "X" }) && !filler.contains(w)
                    && !bankWords.contains(w) && !m.parts.contains(where: { cutShort(w, of: $0) })
            }
            if rest.isEmpty { return true }
            // Another member, whatever else the row says. Not the owner: banks print the holder's name on ordinary
            // payments too, such as a salary credited to them by name. An account with no owner yet has no name to
            // leave out, so this isn't looked for there.
            if let owner = account.personId, m.personId != owner { return true }
        }
        return false
    }

    /// The description's words, in capitals: letters and digits, split at anything else.
    static func words(_ text: String) -> [String] {
        text.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// The words, with two neighbours that together make one part of a name joined back into it, as when a bank
    /// prints "TEST KUMAR" or "TESTK UMAR" for "TESTKUMAR". Neither neighbour may be a whole part of the name itself,
    /// so "MEERA TESTKUMAR" stays two words.
    static func joined(_ words: [String], parts: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < words.count {
            if i + 1 < words.count {
                let a = words[i], b = words[i + 1], pair = a + b
                if a.allSatisfy(\.isLetter), b.allSatisfy(\.isLetter), !parts.contains(a), !parts.contains(b),
                   parts.contains(where: { cutShort(pair, of: $0) }) {
                    out.append(pair)
                    i += 2
                    continue
                }
            }
            out.append(words[i])
            i += 1
        }
        return out
    }

    /// "TESTKUMAR", or the bank's cut-short "TESTKU": the whole part, or its first four letters or more.
    static func cutShort(_ word: String, of part: String) -> Bool {
        word == part || (word.count >= 4 && word.allSatisfy(\.isLetter) && part.hasPrefix(word))
    }

    /// The account's number in the description: as a run of digits and masks (X, x or *) that ends in its last four
    /// digits and has at least two masks in it ("XXXXXX1234", "**1234"), or the whole number. Four digits alone don't
    /// count: they turn up inside reference numbers and amounts, and so does one X, as in "TAX1234".
    static func shows(_ description: String, account digits: String) -> Bool {
        let last4 = String(digits.suffix(4))
        let runs = description.split(whereSeparator: { !($0.isNumber || $0 == "X" || $0 == "x" || $0 == "*") }).map(String.init)
        return runs.contains { run in
            let masks = run.filter { !$0.isNumber }.count
            return (masks >= 2 && run.hasSuffix(last4)) || (digits.count >= 8 && run == digits)
        }
    }
}
