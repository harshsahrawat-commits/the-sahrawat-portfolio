import Foundation

/// Money moved between the family's own bank accounts is "Transferred money between family members": it is neither
/// spending nor income, so the family's figures count it once, where it first came in from outside (Harsh, 13 December
/// 2026: "Any money that is moved between any of the family accounts (whether it be the mother's account, my account, or
/// my sister's account), if we are just transferring money between accounts, should be labeled as "transferred money
/// between family members."").
///
/// A row is recognised from its own words, as the bank printed them, never by finding the same amount on the same day in
/// another account (Harsh: "they always show some detail about where it is going. We don't always have to guess based on
/// that X amount entered on this account and then, on the same day, X amount left"). It names another family member (a
/// first name and one more part of the name, which a bank may cut short: a first name alone could be anyone, such as a
/// helper who shares Mom's name), shows another family account's number (masked, such as XXXX1234, or in full), or says
/// the money went to the owner's own account ("SELF TRANSFER", "OWN A/C", a sweep). Money that comes in from outside, such
/// as Mom's salary, stays income where it first lands; only what she then sends on to Harsh or his sister is a transfer.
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

    /// A family bank account, by its number's digits.
    public struct Account: Sendable, Equatable {
        public var id: Int
        public var personId: Int?
        public var digits: String

        public init(id: Int, personId: Int?, number: String?) {
            self.id = id
            self.personId = personId
            digits = (number ?? "").filter(\.isNumber)
        }
    }

    /// Everyone in the family and their bank accounts, cash and wallets: the places a transfer moves money between. A
    /// card, demat account or folio is not one, so paying a card bill or buying a fund stays spending.
    public struct Family: Sendable {
        public var members: [Member]
        public var accounts: [Account]

        public init(members: [Member], accounts: [Account]) {
            self.members = members
            self.accounts = accounts
        }

        public static func load(_ db: SQLRunner) async throws -> Family {
            struct P: Decodable { let id: Int; let name: String }
            struct A: Decodable { let id: Int; let personId: Int?; let number: String? }
            let people = try await db.rows(P.self, "select id, name from people order by id")
            let accounts = try await db.rows(A.self, "select id, person_id, number from accounts where kind in ('bank', 'cash', 'wallet') order by id")
            return Family(members: people.map { Member(personId: $0.id, name: $0.name) },
                          accounts: accounts.map { Account(id: $0.id, personId: $0.personId, number: $0.number) })
        }
    }

    /// Whether a row in the family account `accountId` moves money to or from another family account, by its own words.
    public static func isFamilyTransfer(_ description: String, accountId: Int, family: Family) -> Bool {
        guard family.accounts.contains(where: { $0.id == accountId }) else { return false }
        if Importer.looksLikeTransfer(description) { return true }
        let said = words(description)
        // Another family member by name. The account's own owner's name is left out: banks print it on ordinary
        // payments too, such as a salary credited to the holder by name. An account with no owner yet has no name to
        // leave out, so names aren't looked for there.
        if let owner = family.accounts.first(where: { $0.id == accountId })?.personId {
            for m in family.members where m.personId != owner && m.parts.count >= 2 {
                guard said.contains(m.parts[0]) else { continue }
                if m.parts.dropFirst().contains(where: { part in said.contains { cutShort($0, of: part) } }) { return true }
            }
        }
        // Another family account by its number: masked with its last four digits, or in full.
        for a in family.accounts where a.id != accountId && a.digits.count >= 4 {
            if shows(description, account: a.digits) { return true }
        }
        return false
    }

    /// The description's words, in capitals: letters and digits, split at anything else.
    static func words(_ text: String) -> [String] {
        text.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// "SAHRAWAT", or the bank's cut-short "SAHRAW": the whole part, or its first four letters or more.
    static func cutShort(_ word: String, of part: String) -> Bool {
        word == part || (word.count >= 4 && word.allSatisfy(\.isLetter) && part.hasPrefix(word))
    }

    /// The account's number in the description: as a run of digits and masks (X, x or *) that ends in its last four
    /// digits and has a mask in it ("XXXXXX1234", "**1234"), or the whole number. Four digits alone don't count: they
    /// turn up inside reference numbers and amounts.
    static func shows(_ description: String, account digits: String) -> Bool {
        let last4 = String(digits.suffix(4))
        let runs = description.split(whereSeparator: { !($0.isNumber || $0 == "X" || $0 == "x" || $0 == "*") }).map(String.init)
        return runs.contains { run in
            let masked = run.contains { !$0.isNumber }
            return (masked && run.hasSuffix(last4) && run.contains { $0.isNumber }) || (digits.count >= 8 && run == digits)
        }
    }
}
