import Foundation

/// Every item the family owns or owes has an owner, so Everyone's figures are always Harsh's, his mother's and his
/// sister's added together (issue #27; Harsh, 13 December 2026, choosing option A: "I'll go with all your
/// recommendations, which is option A for all three questions"). Option A: when an item is added, TSP asks whose it is;
/// a shared one is split between its owners; any item without an owner waits in Needs you as "Who owns this?" until
/// Harsh answers.
///
/// A property can be shared: its owners and their shares are in property_owners. Every other item has one owner, the
/// person it is in the name of (for a joint account or deposit, the first holder).
public enum Ownership {
    /// The tables whose rows belong to one person, with the words for one row.
    public static let tables: [String: String] = [
        "accounts": "account", "holdings": "holding", "fixed_deposits": "fixed deposit", "ppf_accounts": "PPF account",
        "metals": "gold or silver item", "insurance_policies": "insurance policy", "loans": "loan",
    ]

    /// Refuses an item typed in by hand with no owner, and an edit that would take its owner away. An edit that doesn't
    /// name the owner (such as marking a deposit closed) leaves it as it is.
    public static func check(_ table: String, _ values: [String: JSONValue], adding: Bool) throws {
        guard let words = tables[table] else { return }
        let owner = values["person_id"]
        let missing = adding ? (owner ?? .null).isNull : owner?.isNull == true
        if missing { throw OwnerError.missing(words) }
    }

    /// One item that has no owner yet: what it is, in a few plain words, for its "Who owns this?" card.
    public struct Unowned: Codable, Hashable, Sendable {
        public var table: String
        public var id: Int
        public var kind: String?
        public var name: String
        public var number: String?
        public var amount: Double?
        /// For an account: its holdings that have no owner either. They are asked about with the account and take its
        /// answer, as they are held in its name.
        public var holdings: Int

        /// "Fixed deposit at Test Bank, ₹1,00,000". An account shows only its last four characters, and nothing else
        /// shows a number, as these words also go to the assistant when it reads Needs you.
        public var words: String {
            let money = amount.map { Money.full($0) }
            switch table {
            case "accounts":
                let what = (ChangeTools.accountWords[kind ?? ""] ?? "account").capitalizedFirst
                let masked = Account.mask(number)
                let inIt = holdings == 0 ? "" : ", and the \(holdings) holding\(holdings == 1 ? "" : "s") in it"
                return "\(what) at \(name)\(masked.isEmpty ? "" : " \(masked)")\(inIt)"
            case "holdings": return name
            case "fixed_deposits": return ["Fixed deposit at \(name)", money].compactMap { $0 }.joined(separator: ", ")
            case "ppf_accounts": return ["PPF at \(name)", money].compactMap { $0 }.joined(separator: ", ")
            case "metals":
                // "Gold coin", or "Mom's bangles, gold": the metal said once.
                let metal = kind == "silver" ? "silver" : "gold"
                let what = name.lowercased().contains(metal) ? name.capitalizedFirst : "\(name.capitalizedFirst), \(metal)"
                return [what, money.map { "worth \($0)" }].compactMap { $0 }.joined(separator: ", ")
            case "insurance_policies": return "\((ChangeTools.policyWords[kind ?? ""] ?? "insurance policy").capitalizedFirst) from \(name)"
            case "loans":
                return ["\((ChangeTools.loanWords[kind ?? ""] ?? "loan").capitalizedFirst) from \(name)", money.map { "\($0) still to pay" }]
                    .compactMap { $0 }.joined(separator: ", ")
            default: return [name, money.map { "worth \($0)" }].compactMap { $0 }.joined(separator: ", ")
            }
        }
    }

    /// Everything without an owner that still counts: open accounts, holdings with units, open deposits, PPF, gold and
    /// silver, policies, loans with something still to pay, and properties with no owner's share. A closed or emptied
    /// one counts nowhere, so it isn't asked about. A holding inside an account that has no owner is asked about with
    /// that account.
    public static func unowned(_ db: SQLRunner) async throws -> [Unowned] {
        try await db.rows(Unowned.self, """
        select 'accounts' as "table", a.id, a.kind, a.institution as name, a.number, null::float8 as amount,
               (select count(*)::int from holdings h where h.account_id = a.id and h.person_id is null and h.units > 0) as holdings, 1 as sort
        from accounts a where a.person_id is null and not a.closed
        union all
        select 'holdings', h.id, h.kind, h.name, null, null, 0, 2 from holdings h
        where h.person_id is null and h.units > 0
          and not exists (select 1 from accounts a where a.id = h.account_id and a.person_id is null and not a.closed)
        union all
        select 'fixed_deposits', id, null, bank, null, principal::float8, 0, 3 from fixed_deposits where person_id is null and not closed
        union all
        select 'ppf_accounts', id, null, institution, null, balance::float8, 0, 4 from ppf_accounts where person_id is null
        union all
        select 'metals', id, metal, coalesce(description, form), null, coalesce(value, cost)::float8, 0, 5 from metals where person_id is null
        union all
        select 'insurance_policies', id, kind, insurer, null, null, 0, 6 from insurance_policies where person_id is null
        union all
        select 'loans', id, kind, lender, null, outstanding::float8, 0, 7 from loans where person_id is null and outstanding > 0
        union all
        select 'properties', p.id, p.kind, p.name, null, coalesce(p.value, p.cost)::float8, 0, 8 from properties p
        where not exists (select 1 from property_owners o where o.property_id = p.id and o.share > 0)
        order by sort, id
        """)
    }
}

/// Why an item can't be saved without an owner.
public enum OwnerError: Error, LocalizedError, Equatable {
    case missing(String)
    case notOwnable(String)

    public var errorDescription: String? {
        switch self {
        case .missing(let what): return "Choose whose this \(what) is."
        case .notOwnable(let table): return "\(table) has no owner to set."
        }
    }
}

extension Store {
    /// Adds an item typed in by hand: one that belongs to someone needs its owner (`Ownership.check`).
    @discardableResult
    public func addByHand(_ table: String, _ values: [String: JSONValue], label: String) async throws -> Int {
        try Ownership.check(table, values, adding: true)
        return try await add(table, values, label: label)
    }

    /// Saves a hand edit; it can't take an item's owner away. An account's owner also goes to its holdings that have no
    /// owner of their own, as they are held in its name, the same as answering its "Who owns this?" card.
    public func editByHand(_ table: String, id: Int, _ values: [String: JSONValue], label: String) async throws {
        try Ownership.check(table, values, adding: false)
        guard table == "accounts", let person = values["person_id"]?.double.map(Int.init) else {
            return try await edit(table, id: id, values, label: label)
        }
        _ = try await db.batch(label, source: "manual") { (tx: Tx) -> Void in
            try await tx.update("accounts", id: id, values)
            try await tx.execute("update holdings set person_id = $1 where account_id = $2 and person_id is null", [.int(person), .int(id)])
        }
    }

    /// Adds a property with its owners, as one change: at least one person must own a share, and the shares are
    /// checked by the "Who owns" boxes (`PropertyOwner.owners`).
    @discardableResult
    public func addProperty(_ values: [String: JSONValue], owners: [PropertyOwner], label: String) async throws -> Int {
        guard owners.contains(where: { $0.share > 0 }) else { throw OwnerBoxError.noOwner }
        return try await db.batch(label, source: "manual") { tx in
            let id = try await tx.insert("properties", values)
            for o in owners where o.share > 0 {
                try await tx.insert("property_owners", ["property_id": .from(id), "person_id": .from(o.personId), "share": .number(o.share)])
            }
            return id
        }.0
    }

    /// Answers "Who owns this?": one person owns the item in full. An account's holdings with no owner of their own
    /// go to the same person, as they are held in its name. One change in History, undone with one Undo. An item that
    /// has an owner by now (a card answered twice) is left as it is.
    public func setOwner(_ table: String, id: Int, person: Int, words: String? = nil) async throws {
        guard table == "properties" || Ownership.tables[table] != nil else { throw OwnerError.notOwnable(table) }
        try DB.checkIdentifier(table)
        _ = try await db.batch("Owner chosen: \(words ?? Ownership.tables[table] ?? "property")", source: "manual") { (tx: Tx) -> Void in
            if table == "properties" {
                let owned = try await tx.scalarInt("select count(*)::int from property_owners where property_id = $1 and share > 0", [.int(id)]) ?? 0
                guard owned == 0 else { return }
                try await tx.execute("delete from property_owners where property_id = $1", [.int(id)])
                try await tx.insert("property_owners", ["property_id": .from(id), "person_id": .from(person), "share": 100])
                return
            }
            guard try await tx.scalarInt("select count(*)::int from \(table) where id = $1 and person_id is null", [.int(id)]) == 1 else { return }
            try await tx.update(table, id: id, ["person_id": .from(person)])
            if table == "accounts" {
                try await tx.execute("update holdings set person_id = $1 where account_id = $2 and person_id is null", [.int(person), .int(id)])
            }
        }
    }
}

extension String {
    /// The first letter in capitals: "bank account" reads "Bank account".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
