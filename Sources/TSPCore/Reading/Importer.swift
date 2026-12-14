import Foundation

/// What one read added, for the summary shown after an upload.
public struct ImportSummary: Codable, Sendable, Equatable {
    public var docType: String = "other"
    public var institution: String?
    public var accounts = 0
    public var holdings = 0
    public var transactions = 0
    public var investmentTransactions = 0
    public var duplicates = 0
    public var others = 0
    public var notSure = 0

    public var total: Int { accounts + holdings + transactions + investmentTransactions + others }
}

/// Saves what Claude read into the database, inside the caller's change batch. Everything is checked
/// on the Mac: duplicates are skipped and anything that doesn't add up is marked "not sure".
public struct Importer {
    let tx: Tx
    let people: [Person]
    let categorizer: Categorizer
    let documentId: Int?
    let documentPerson: Int?
    let source: String

    public init(tx: Tx, people: [Person], categorizer: Categorizer, documentId: Int?, documentPerson: Int?, source: String) {
        self.tx = tx; self.people = people; self.categorizer = categorizer
        self.documentId = documentId; self.documentPerson = documentPerson; self.source = source
    }

    // MARK: - Helpers

    static func norm(_ s: String?) -> String { Classifier.flat(s ?? "") }

    static func digits(_ s: String?) -> String { (s ?? "").filter(\.isNumber) }

    /// A name for comparing institutions the app doesn't know: without "The", "Ltd" or "Limited", with "Co-op" and
    /// "Co-operative" alike and "&" as "and" (Classifier.tidyName), then letters and digits only.
    static func institutionKey(_ s: String?) -> String { norm(Classifier.tidyName(s)) }

    /// The name a bank, insurer or lender is saved under: the known name when there is one ("State Bank of India" and
    /// "SBI" are both "SBI"), otherwise as written.
    static func institutionName(_ s: String, shortNames: Bool = true) -> String {
        Classifier.canonical(s, shortNames: shortNames) ?? s.trimmingCharacters(in: .whitespaces)
    }

    /// Whether two names are one institution: both known and the same, or both unknown with the same tidied name.
    static func sameInstitution(_ a: String?, _ b: String?, shortNames: Bool = true) -> Bool {
        let ka = Classifier.canonical(a, shortNames: shortNames), kb = Classifier.canonical(b, shortNames: shortNames)
        if let ka, let kb { return ka == kb }
        if ka != nil || kb != nil { return false }   // one known, the other not: different
        let key = institutionKey(a)
        return !key.isEmpty && institutionKey(b) == key
    }

    private struct SavedName: Decodable { let name: String }

    /// Every name already saved in `column` of `table` that is the same institution as `name` (however it was written
    /// then), joined for `string_to_array($n, chr(31))` in a lookup. Includes `name` itself.
    func savedNames(_ table: String, _ column: String, sameAs name: String, shortNames: Bool = true) async throws -> String {
        let saved = try await tx.rows(SavedName.self, "select distinct \(column) as name from \(table) where \(column) is not null")
        let same = saved.map(\.name).filter { Self.sameInstitution($0, name, shortNames: shortNames) }
        return Set(same + [name]).map { $0.lowercased() }.joined(separator: "\u{1F}")
    }

    /// A policy, loan, PPF or FD number compared by letters and digits only, so "P/161114/01/2026/003456" read one month
    /// and "P161114012026003456" the next are one policy. Account references within a file are compared the same way (norm).
    static func numberKey(_ s: String?) -> String? {
        let k = (s ?? "").lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return k.isEmpty ? nil : k
    }

    /// The SQL side of numberKey: a saved number in column `number` equals parameter `p` (a numberKey).
    static func numberIs(_ p: String) -> String { "lower(regexp_replace(coalesce(number, ''), '[^A-Za-z0-9]', '', 'g')) = \(p)" }

    /// Same number, or both without one, against parameter `p` (a numberKey or null).
    static func sameNumber(_ p: String) -> String { "((\(p)::text is null and number is null) or (\(p)::text is not null and \(numberIs(p))))" }

    static func r2(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "-" }

    /// Matches a holder name from the statement to a family member.
    func person(for holder: String?) -> Int? {
        guard let holder, !holder.isEmpty else { return nil }
        let words = Set(holder.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 })
        var best: (Int, Int)? = nil
        for p in people {
            let pw = Set(p.name.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 })
            let score = words.intersection(pw).count
            // A shared surname alone is not enough; the first name must match.
            let firstName = p.name.lowercased().split(separator: " ").first.map(String.init) ?? ""
            guard words.contains(firstName) else { continue }
            if score > (best?.1 ?? 0) { best = (p.id, score) }
        }
        return best?.0
    }

    /// A "couldn't be read" note for one item, only while nothing good is saved for it and no such note is already
    /// open, so a later statement with a smudged amount doesn't fill Needs you with stale notes. True when added.
    func unreadNote(_ message: String, table: String, id: Int, saved: Double?) async throws -> Bool {
        if let saved, saved != 0 { return false }
        let open = try await tx.scalarInt("""
        select count(*)::int from review_items where entity_table = $1 and entity_id = $2 and status = 'open' and message = $3
        """, [.text(table), .int(id), .text(message)]) ?? 0
        guard open == 0 else { return false }
        try await review(message, table: table, id: id)
        return true
    }

    /// A good amount was read for an item: its open "couldn't be read" notes are done.
    func closeUnreadNotes(table: String, id: Int) async throws {
        try await tx.execute("""
        update review_items set status = 'fixed' where entity_table = $1 and entity_id = $2 and status = 'open' and message like '%couldn''t be read%'
        """, [.text(table), .int(id)])
    }

    func review(_ message: String, table: String? = nil, id: Int? = nil) async throws {
        try await tx.insert("review_items", ["document_id": .from(documentId), "entity_table": .from(table),
                                             "entity_id": .from(id), "message": .string(message)])
    }

    // MARK: - Apply

    public func apply(_ x: JSONValue) async throws -> ImportSummary {
        var summary = ImportSummary()
        summary.docType = x["doc_type"]?.string ?? "other"
        summary.institution = x["institution"]?.string
        let statementDate = (x["statement_date"]?.string ?? x["period_end"]?.string).flatMap(Dates.normalize) ?? Dates.today()
        let holderPerson = person(for: x["holder"]?.string) ?? documentPerson
        var reviews = 0

        // Accounts
        var accountIds: [String: Int] = [:]   // by ref, letters and digits only; a ref with neither ("", "-") matches nothing
        var statementAccounts: Set<Int> = []   // every account in this file, for rows that name none
        var accountPeople: [Int: Int?] = [:]
        var accountTotals: [Int: (opening: Double?, closing: Double?)] = [:]
        var accountKinds: [Int: String] = [:]
        // Loans and PPF are saved from their own items below; their rows (EMIs, deposits) are not bank spending.
        var notBankRefs: Set<String> = []
        for a in x["accounts"]?.array ?? [] {
            let ref = a["ref"]?.string ?? ""
            let kind = a["kind"]?.string ?? "other"
            guard !["loan", "ppf"].contains(kind) else { if !Self.norm(ref).isEmpty { notBankRefs.insert(Self.norm(ref)) }; continue }
            let institution = a["institution"]?.string ?? summary.institution ?? "Unknown"
            let owner = person(for: a["holder"]?.string) ?? holderPerson
            let id = try await findOrCreateAccount(ref: ref, kind: kind, institution: institution, name: a["name"]?.string,
                                                   currency: a["currency"]?.string ?? "INR", person: owner, summary: &summary)
            if !Self.norm(ref).isEmpty { accountIds[Self.norm(ref)] = id }
            statementAccounts.insert(id)
            accountPeople[id] = owner
            accountKinds[id] = kind
            // Two entries can be one account (parts of a long statement with no number printed, or a full number in one
            // part and a masked one in the other): keep the first opening balance and the last closing balance.
            let earlier = accountTotals[id]
            accountTotals[id] = (earlier?.opening ?? a["opening_balance"]?.double, a["closing_balance"]?.double ?? earlier?.closing)
            if let closing = a["closing_balance"]?.double, ["bank", "wallet", "card"].contains(kind) {
                try await tx.execute("""
                insert into balances(account_id, as_of, amount, source_doc_id) values ($1, $2::date, $3, $4)
                on conflict (account_id, as_of) do update set amount = excluded.amount, source_doc_id = excluded.source_doc_id
                where balances.amount is distinct from excluded.amount
                """, [.int(id), .text(statementDate), .double(closing), .opt(documentId)])
            }
        }

        func account(for ref: String?, fallbackKind: String) async throws -> Int? {
            let key = Self.norm(ref)
            if !key.isEmpty, let id = accountIds[key] { return id }
            if let ref, !key.isEmpty {
                let id = try await findOrCreateAccount(ref: ref, kind: fallbackKind, institution: summary.institution ?? "Unknown",
                                                       name: nil, currency: "INR", person: holderPerson, summary: &summary)
                accountIds[key] = id
                statementAccounts.insert(id)
                accountPeople[id] = holderPerson
                return id
            }
            return statementAccounts.count == 1 ? statementAccounts.first : nil
        }

        // Bank transactions
        var holders: [Int: [String]] = [:]
        var byAccount: [Int: [(id: Int?, amount: Double, direction: String, balance: Double?)]] = [:]
        for t in x["transactions"]?.array ?? [] {
            let tref = Self.norm(t["account_ref"]?.string)
            if notBankRefs.contains(tref) || (tref.isEmpty && statementAccounts.isEmpty && x["accounts"]?.array?.isEmpty == false) { continue }
            guard let accountId = try await account(for: t["account_ref"]?.string, fallbackKind: "bank"),
                  let date = t["date"]?.string.flatMap(Dates.normalize),
                  let amount = t["amount"]?.double.map(abs), amount > 0 else { continue }
            let direction = t["direction"]?.string == "in" ? "in" : "out"
            let description = t["description"]?.string ?? ""
            let balance = t["balance_after"]?.double
            let ref = t["ref"]?.string
            let tail = balance.map { "b" + Self.r2($0) } ?? ref.map { "r" + Self.norm($0) } ?? "d" + Self.norm(description).prefix(40)
            let key = "\(accountId)|\(date)|\(Self.r2(amount))|\(direction)|\(tail)"
            if let existing = try await samePayment(accountId: accountId, date: date, amount: amount, direction: direction,
                                                     balance: balance, ref: ref, description: description) {
                summary.duplicates += 1
                byAccount[accountId, default: []].append((existing, amount, direction, balance))
                continue
            }
            // The holder is the account's saved owner, as for markTransfers, never this statement's guess at it.
            if holders[accountId] == nil {
                let owner = try await tx.rows(Account.self, "select * from accounts where id = $1", [.int(accountId)]).first?.personId
                holders[accountId] = people.first { $0.id == owner }.map { FamilyTransfers.Member(personId: $0.id, name: $0.name).parts } ?? []
            }
            let cat = categorizer.categorize(description: description, direction: direction, holder: holders[accountId] ?? [])
            // A category Harsh chose for rows like this decides alone, and his "Transfer", remembered only for rows from
            // the same place (Categorizer), marks the row as one too, so it stays out of spending and income (issue #124);
            // otherwise the row's own words decide. Rows naming another family member or account are marked after
            // reading (Engine.markTransfers). A fixed deposit opened or matured is the family's own money moving too, so it
            // carries the mark under its own category (issue #143).
            let transfer = cat.by == "you" ? cat.category == "Transfer" : Self.looksLikeTransfer(description)
            let category = transfer ? "Transfer" : cat.category
            // A label Harsh keeps for a payer ("every one like this") lands on the new row: one of its places is the payer
            // he picked, going the same way, in the same person's accounts; the longest such place first (Engine.setLabel).
            let places = Engine.placesJSON(Categorizer.labelParts(description, holder: holders[accountId] ?? []))
            let text = try await tx.jsonText("""
            with ins as (
              insert into transactions(account_id, date, description, amount, direction, balance_after, ref, category, category_by, is_transfer, dedup_key, source_doc_id, label)
              values ($1, $2::date, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12,
                      (select r.label from label_rules r join accounts a on a.person_id = r.person_id
                       where a.id = $1 and r.pattern in (select jsonb_array_elements_text($13::jsonb)) and r.direction = $5
                       order by char_length(r.pattern) desc, r.id limit 1))
              on conflict (dedup_key) do nothing returning id)
            select to_json((select id from ins))::text
            """, [.int(accountId), .text(date), .text(description), .double(amount), .text(direction), .opt(balance), .opt(ref),
                  .text(category), .text(transfer && cat.by != "you" ? "rule" : cat.by), .bool(Categorizer.ownMoneyMoving(category)), .text(key),
                  .opt(documentId), .text(places)])
            let newId = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
            if newId == nil { summary.duplicates += 1 } else { summary.transactions += 1 }
            byAccount[accountId, default: []].append((newId, amount, direction, balance))
        }

        // Check that each statement adds up, on the Mac.
        for (accountId, rows) in byAccount {
            if let totals = accountTotals[accountId], let opening = totals.opening, let closing = totals.closing {
                // Money owed (cards, loans) goes up with spending: ReadingCheck.signed, the same rule as before saving.
                let net = rows.reduce(0.0) { $0 + ReadingCheck.signed($1.amount, direction: $1.direction, kind: accountKinds[accountId]) }
                let off = (opening + net) - closing
                if abs(off) > 1.0 {
                    try await review("The statement's totals don't add up: off by \(Money.full(abs(off))).", table: "accounts", id: accountId)
                    reviews += 1
                }
            }
            var flagged = 0
            for i in 1..<max(rows.count, 1) where i < rows.count {
                guard let prev = rows[i - 1].balance, let cur = rows[i].balance else { continue }
                let follows = ReadingCheck.followsBalance(prevBalance: prev, balance: cur, amount: rows[i].amount, direction: rows[i].direction,
                                                          prevAmount: rows[i - 1].amount, prevDirection: rows[i - 1].direction, kind: accountKinds[accountId])
                if !follows, let id = rows[i].id {
                    try await tx.execute("update transactions set not_sure = true where id = $1", [.int(id)])
                    flagged += 1
                }
            }
            if flagged > 0 {
                try await review("\(flagged) transaction\(flagged == 1 ? "" : "s") don't match the running balance.", table: "accounts", id: accountId)
                reviews += 1
            }
        }

        // Holdings
        var casTotal = 0.0
        var seenHoldings: [Int: Set<Int>] = [:]
        for h in x["holdings"]?.array ?? [] {
            guard let name = h["name"]?.string, let units = h["units"]?.double else { continue }
            let kind = h["kind"]?.string ?? "other"
            let accountId = try await account(for: h["account_ref"]?.string, fallbackKind: kind == "mutual_fund" ? "folio" : (kind == "stock_us" ? "broker_us" : "demat"))
            let owner = accountId.flatMap { accountPeople[$0] ?? nil } ?? holderPerson
            let asOf = h["as_of"]?.string.flatMap(Dates.normalize) ?? statementDate
            let id = try await upsertHolding(h, name: name, kind: kind, units: units, accountId: accountId, person: owner,
                                             asOf: asOf, summary: &summary, reviews: &reviews)
            if let accountId, let id { seenHoldings[accountId, default: []].insert(id) }
            if let v = h["value"]?.double { casTotal += v }
            if let p = h["price"]?.double, let v = h["value"]?.double, v > 0, abs(p * units - v) / v > 0.02, let id {
                try await tx.execute("update holdings set not_sure = true where id = $1", [.int(id)])
                try await review("\(name): units × price doesn't match the value shown.", table: "holdings", id: id)
                reviews += 1
            }
        }
        if summary.docType == "cas" || summary.docType == "broker_holdings" {
            // Anything the app holds in these accounts that the statement no longer lists.
            for (accountId, ids) in seenHoldings {
                let missing = try await tx.rows(Holding.self, """
                select h.*, null as institution, null as account_number from holdings h
                where h.account_id = $1 and h.units > 0 and (h.as_of is null or h.as_of <= $2::date)
                """, [.int(accountId), .text(statementDate)]).filter { !ids.contains($0.id) }
                for m in missing {
                    try await review("\(m.name) is not in the statement of \(Dates.short(statementDate)). Sold?", table: "holdings", id: m.id)
                    reviews += 1
                }
            }
            if let printed = x["statement_total"]?.double, printed > 0, casTotal > 0, abs(printed - casTotal) / printed > 0.01 {
                try await review("The holdings add up to \(Money.full(casTotal)), but the statement says \(Money.full(printed)).")
                reviews += 1
            }
        }

        // Investment transactions (buys, SIPs, redemptions)
        for t in x["investment_transactions"]?.array ?? [] {
            guard let name = t["name"]?.string, let date = t["date"]?.string.flatMap(Dates.normalize) else { continue }
            if try await applyInvestmentTxn(t, name: name, date: date, holderPerson: holderPerson, accountFor: { ref, kind in
                try await account(for: ref, fallbackKind: kind)
            }) {
                summary.investmentTransactions += 1
            } else {
                summary.duplicates += 1
            }
        }

        // Fixed deposits, policies, loans, PPF
        var depositsThisStatement: [Int] = []   // two entries in one statement are always two deposits
        for f in x["fixed_deposits"]?.array ?? [] {
            // An item whose amount couldn't be read is still saved, at 0, and marked "not sure" rather than left out.
            // A later statement whose amount can't be read never wipes the amount already saved.
            guard let written = f["bank"]?.string else { try await review("A fixed deposit without a bank name was left out."); reviews += 1; continue }
            let bank = Self.institutionName(written)
            let banks = try await savedNames("fixed_deposits", "bank", sameAs: written)
            let read = f["principal"]?.double
            let principal = read ?? 0
            let number = f["number_ref"]?.string.flatMap { Self.numberKey($0) == nil ? nil : $0 }   // "-" or "//" is no number
            // "FD 0012 345" and "0012345" are one deposit: with four or more digits, the digits decide.
            let numberDigits = number.map(Self.digits).flatMap { $0.count >= 4 ? $0 : nil }
            let values: [String: JSONValue] = [
                "person_id": .from(holderPerson), "bank": .string(bank), "number": .from(number), "principal": .number(principal),
                "rate": .from(f["rate"]?.double), "start_date": .from(f["start_date"]?.string.flatMap(Dates.normalize)),
                "maturity_date": .from(f["maturity_date"]?.string.flatMap(Dates.normalize)),
                "maturity_amount": .from(f["maturity_amount"]?.double), "payout": .from(f["payout"]?.string), "source_doc_id": .from(documentId),
            ]
            // The same deposit is: the same number (letters and digits only, or the digits when one side has no letters);
            // or, when one side has no number, the same amount and start date, or a row saved at 0 because its amount
            // couldn't be read; or, with no amount and no number here, the same start date (or the earlier unread row).
            // Never a deposit already saved from this statement, unless by number. A match by number comes first, then
            // a row without a number.
            let existing = try await tx.scalarInt("""
            select id from fixed_deposits where lower(bank) = any(string_to_array($5, chr(31)))
              and (($2::text is not null and \(Self.numberIs("$2")))
                   -- "FD 0012 345" and "0012345": the digits decide when one of the two has no letters, so "FD/2026/0001"
                   -- and "TD/2026/0001" stay two deposits.
                   or ($6::text is not null and regexp_replace(coalesce(number, ''), '[^0-9]', '', 'g') = $6 and ($8 or number !~ '[A-Za-z]'))
                   or (not (id = any(string_to_array($7, ',')::int[])) and (
                          ($9 and principal = $3 and start_date is not distinct from $4::date and (number is null or $2::text is null))
                       or ($9 and principal = 0 and start_date is not distinct from $4::date and (number is null or $2::text is null))
                       or ($2::text is null and not $9 and (($4::date is not null and start_date = $4::date)
                                                            or ($4::date is null and number is null and start_date is null and principal = 0))))))
            order by coalesce($2::text is not null and \(Self.numberIs("$2")), false) desc, (number is null) desc, id
            limit 1
            """, [.text(bank), .opt(Self.numberKey(number)), .double(principal), .opt(values["start_date"]?.string), .text(banks),
                  .opt(numberDigits), .text(depositsThisStatement.map(String.init).joined(separator: ",")),
                  .bool(!(number ?? "").contains { $0.isLetter }), .bool(read != nil)])
            let id: Int
            var saved: Double?
            if let existing {
                saved = try await tx.scalarDouble("select principal from fixed_deposits where id = $1", [.int(existing)])
                try await tx.update("fixed_deposits", id: existing, values.filter { !$0.value.isNull && (read != nil || $0.key != "principal") })
                id = existing
            } else { id = try await tx.insert("fixed_deposits", values) }
            depositsThisStatement.append(id)
            if read == nil {
                if try await unreadNote("\(bank) fixed deposit: the amount couldn't be read.", table: "fixed_deposits", id: id, saved: saved) { reviews += 1 }
            } else if read != 0 { try await closeUnreadNotes(table: "fixed_deposits", id: id) }
            summary.others += 1
        }
        for p in x["insurance_policies"]?.array ?? [] {
            guard let written = p["insurer"]?.string else { try await review("An insurance policy without an insurer's name was left out."); reviews += 1; continue }
            let insurer = Self.institutionName(written, shortNames: false)
            let insurers = try await savedNames("insurance_policies", "insurer", sameAs: written, shortNames: false)
            let number = p["number_ref"]?.string.flatMap { Self.numberKey($0) == nil ? nil : $0 }   // "-" or "//" is no number
            let values: [String: JSONValue] = [
                "person_id": .from(holderPerson), "insurer": .string(insurer), "kind": .string(p["kind"]?.string ?? "other"),
                "name": .from(p["name"]?.string), "number": .from(number), "sum_assured": .from(p["sum_assured"]?.double),
                "premium": .from(p["premium"]?.double), "frequency": .from(p["frequency"]?.string),
                "next_due": .from(p["next_due"]?.string.flatMap(Dates.normalize)), "start_date": .from(p["start_date"]?.string.flatMap(Dates.normalize)),
                "end_date": .from(p["end_date"]?.string.flatMap(Dates.normalize)), "fund_value": .from(p["fund_value"]?.double),
                "source_doc_id": .from(documentId),
            ]
            let existing = try await tx.scalarInt("select id from insurance_policies where lower(insurer) = any(string_to_array($3, chr(31))) and \(Self.sameNumber("$2")) limit 1",
                                                  [.text(insurer), .opt(Self.numberKey(number)), .text(insurers)])
            if let existing { try await tx.update("insurance_policies", id: existing, values.filter { !$0.value.isNull }) } else { try await tx.insert("insurance_policies", values) }
            summary.others += 1
        }
        for l in x["loans"]?.array ?? [] {
            guard let written = l["lender"]?.string else { try await review("A loan without a lender's name was left out."); reviews += 1; continue }
            let lender = Self.institutionName(written)
            let lenders = try await savedNames("loans", "lender", sameAs: written)
            let read = l["outstanding"]?.double
            let outstanding = read ?? 0
            let number = l["number_ref"]?.string.flatMap { Self.numberKey($0) == nil ? nil : $0 }   // "-" or "//" is no number
            let asOf = l["as_of"]?.string.flatMap(Dates.normalize) ?? statementDate
            let values: [String: JSONValue] = [
                "person_id": .from(holderPerson), "lender": .string(lender), "kind": .string(l["kind"]?.string ?? "other"),
                "number": .from(number), "principal": .from(l["principal"]?.double), "outstanding": .number(outstanding),
                "as_of": .string(asOf), "rate": .from(l["rate"]?.double), "emi": .from(l["emi"]?.double),
                "start_date": .from(l["start_date"]?.string.flatMap(Dates.normalize)), "end_date": .from(l["end_date"]?.string.flatMap(Dates.normalize)),
                "source_doc_id": .from(documentId),
            ]
            var id: Int?
            var saved: Double?
            if let existing = try await tx.row(Loan.self, "select * from loans where lower(lender) = any(string_to_array($3, chr(31))) and \(Self.sameNumber("$2")) limit 1",
                                               [.text(lender), .opt(Self.numberKey(number)), .text(lenders)]) {
                saved = existing.outstanding
                // Without a readable amount, the date stays too: the saved amount is still "as of" its own date.
                // An older statement changes nothing, so it has nothing to flag either.
                if (existing.asOf ?? "") <= asOf {
                    try await tx.update("loans", id: existing.id, values.filter { !$0.value.isNull && (read != nil || !["outstanding", "as_of"].contains($0.key)) })
                    id = existing.id
                }
            } else {
                id = try await tx.insert("loans", values)
            }
            if read == nil, let id {
                if try await unreadNote("\(lender) loan: the amount still owed couldn't be read.", table: "loans", id: id, saved: saved) { reviews += 1 }
            } else if let id { try await closeUnreadNotes(table: "loans", id: id) }
            summary.others += 1
        }
        for p in x["ppf_accounts"]?.array ?? [] {
            guard let written = p["institution"]?.string else { try await review("A PPF account without a bank name was left out."); reviews += 1; continue }
            let inst = Self.institutionName(written)
            let insts = try await savedNames("ppf_accounts", "institution", sameAs: written)
            let read = p["balance"]?.double
            let balance = read ?? 0
            let number = p["number_ref"]?.string.flatMap { Self.numberKey($0) == nil ? nil : $0 }   // "-" or "//" is no number
            let asOf = p["as_of"]?.string.flatMap(Dates.normalize) ?? statementDate
            let values: [String: JSONValue] = [
                "person_id": .from(holderPerson), "institution": .string(inst), "number": .from(number), "balance": .number(balance),
                "as_of": .string(asOf), "opened_on": .from(p["opened_on"]?.string.flatMap(Dates.normalize)),
                "maturity_date": .from(p["maturity_date"]?.string.flatMap(Dates.normalize)),
                "deposited_this_year": .from(p["deposited_this_year"]?.double), "source_doc_id": .from(documentId),
            ]
            var id: Int?
            var saved: Double?
            if let existing = try await tx.row(PPFAccount.self, "select * from ppf_accounts where lower(institution) = any(string_to_array($3, chr(31))) and \(Self.sameNumber("$2")) limit 1",
                                               [.text(inst), .opt(Self.numberKey(number)), .text(insts)]) {
                saved = existing.balance
                if (existing.asOf ?? "") <= asOf {
                    try await tx.update("ppf_accounts", id: existing.id, values.filter { !$0.value.isNull && (read != nil || !["balance", "as_of"].contains($0.key)) })
                    id = existing.id
                }
            } else {
                id = try await tx.insert("ppf_accounts", values)
            }
            if read == nil, let id {
                if try await unreadNote("\(inst) PPF: the balance couldn't be read.", table: "ppf_accounts", id: id, saved: saved) { reviews += 1 }
            } else if read != 0, let id { try await closeUnreadNotes(table: "ppf_accounts", id: id) }
            summary.others += 1
        }

        // Things Claude itself was unsure about.
        for u in x["unsure"]?.array ?? [] {
            let what = u["what"]?.string ?? "Something"
            let why = u["why"]?.string ?? "could not be read clearly"
            try await review("\(what): \(why)")
            reviews += 1
        }
        // An item whose holder matched nobody in the family asks "Who owns this?" in Needs you by itself (issue #27).
        summary.notSure = reviews
        return summary
    }

    // MARK: - The same payment from two sources

    /// A bank alert email (with a reference, no balance) and the statement row for the same payment (with a balance)
    /// are one payment. Matches on account, direction, amount and date within a day, and then either the same
    /// reference (or the reference written in the other's description), or one side with a balance and the other
    /// without. The existing row gains whatever the new one adds (balance or reference); returns its id.
    func samePayment(accountId: Int, date: String, amount: Double, direction: String, balance: Double?, ref: String?,
                     description: String) async throws -> Int? {
        struct Candidate: Decodable { let id: Int; let ref: String?; let balanceAfter: Double?; let description: String }
        let allCandidates = try await tx.rows(Candidate.self, """
        select id, ref, balance_after::float8 as balance_after, description from transactions
        where account_id = $1 and direction = $2 and abs(amount - $3) < 0.005 and abs(date - $4::date) <= 1
        order by abs(date - $4::date), id
        """, [.int(accountId), .text(direction), .double(amount), .text(date)])
        // Two statement rows with different running balances are two payments, even when their narrations share a
        // long number (a mandate, a merchant id or the payee's account number).
        let candidates = allCandidates.filter { c in
            guard let b = balance, let cb = c.balanceAfter else { return true }
            return abs(b - cb) < 0.005
        }
        guard !candidates.isEmpty else { return nil }
        // References: the reference field plus any long number written in the description (UPI and bank references).
        func refs(_ r: String?, _ d: String) -> Set<String> {
            var out: Set<String> = []
            if let r { let k = r.filter { $0.isLetter || $0.isNumber }; if k.count >= 6 { out.insert(k) } }
            for run in d.split(whereSeparator: { !$0.isNumber }) where run.count >= 9 { out.insert(String(run)) }
            return out
        }
        let mine = refs(ref, description)
        // Same reference on both sides: the same payment.
        var match = candidates.first { !mine.isDisjoint(with: refs($0.ref, $0.description)) }
        if match == nil {
            // An alert and a statement row: one side has a balance, the other doesn't, and their references don't disagree.
            match = candidates.first { c in
                let theirs = refs(c.ref, c.description)
                let oneHasBalance = (balance == nil) != (c.balanceAfter == nil)
                return oneHasBalance && (mine.isEmpty || theirs.isEmpty)
            }
        }
        guard let m = match else { return nil }
        var patch: [String: JSONValue] = [:]
        if m.balanceAfter == nil, let balance { patch["balance_after"] = .number(balance) }
        if m.ref == nil, let ref { patch["ref"] = .string(ref) }
        if !patch.isEmpty { try await tx.update("transactions", id: m.id, patch) }
        return m.id
    }

    // MARK: - Accounts

    func findOrCreateAccount(ref: String, kind: String, institution: String, name: String?, currency: String, person: Int?,
                             summary: inout ImportSummary) async throws -> Int {
        let digits = Self.digits(ref)
        let last4 = String(digits.suffix(4))
        let candidates = try await tx.rows(Account.self, "select * from accounts where kind = $1", [.text(kind)])
        // Short names ("Kotak", "HDFC") mean the bank only for a bank's own accounts, not a demat account or a folio.
        let shortNames = !["demat", "folio", "broker_us"].contains(kind)
        let instKnown = Classifier.canonical(institution, shortNames: shortNames)
        // "SBI" on an alert and "State Bank of India" on the statement are the same bank; unknown banks must match by
        // their full tidied names, never just their first letters.
        func sameInstitution(_ a: Account) -> Bool { Self.sameInstitution(a.institution, institution, shortNames: shortNames) }
        var match = candidates.first { a in
            let an = Self.digits(a.number)
            if !digits.isEmpty && digits.count >= 6 && an == digits { return true }
            if !last4.isEmpty && last4.count == 4 && an.hasSuffix(last4) && sameInstitution(a) { return true }
            if digits.isEmpty && ref.isEmpty && sameInstitution(a) && (person == nil || a.personId == person) { return true }
            return false
        }
        if match == nil, digits.count < 6, ["demat", "broker_us"].contains(kind), let person {
            // A contract note shows the client code, not the demat number. A person's one account with that broker is it.
            let theirs = candidates.filter { $0.personId == person && sameInstitution($0) }
            if theirs.count == 1 { match = theirs.first }
        }
        if let match {
            if match.personId == nil, let person {
                try await tx.update("accounts", id: match.id, ["person_id": .number(Double(person))])
            }
            return match.id
        }
        summary.accounts += 1
        return try await tx.insert("accounts", [
            "person_id": .from(person), "kind": .string(kind), "institution": .string(instKnown ?? institution),
            "name": .from(name), "number": ref.isEmpty ? .null : .string(ref), "currency": .string(currency),
        ])
    }

    // MARK: - Holdings

    /// Finds the same holding: in the same account, or (when the account isn't known) one that belongs to the
    /// same person or to nobody yet. Another family member's holding is never matched.
    func findHolding(isin: String?, symbol: String?, name: String, accountId: Int?, kind: String, person: Int?) async throws -> Holding? {
        let all = try await tx.rows(Holding.self, """
        select h.*, null as institution, null as account_number from holdings h
        where ($1::int is not null and h.account_id = $1)
           or ((h.account_id is null or $1::int is null)
               and (($2::int is not null and (h.person_id = $2 or h.person_id is null)) or ($2::int is null and h.person_id is null)))
        order by (h.account_id is not distinct from $1::int) desc, (h.person_id is not distinct from $2::int) desc, h.id
        """, [.opt(accountId), .opt(person)])
        if let isin, !isin.isEmpty, let h = all.first(where: { $0.isin?.uppercased() == isin.uppercased() }) { return h }
        if let symbol, !symbol.isEmpty, let h = all.first(where: { $0.symbol?.uppercased() == symbol.uppercased() && $0.kind == kind }) { return h }
        let n = Self.norm(name)
        return all.first { Self.norm($0.name) == n }
    }

    func upsertHolding(_ h: JSONValue, name: String, kind: String, units: Double, accountId: Int?, person: Int?, asOf: String,
                       summary: inout ImportSummary, reviews: inout Int) async throws -> Int? {
        let isin = h["isin"]?.string?.uppercased()
        let symbol = h["symbol"]?.string?.uppercased()
        let currency = h["currency"]?.string ?? (kind == "stock_us" ? "USD" : "INR")
        var values: [String: JSONValue] = [
            "account_id": .from(accountId), "person_id": .from(person), "kind": .string(kind), "name": .string(name),
            "isin": .from(isin), "symbol": .from(symbol), "plan": .from(h["plan"]?.string), "metal": .from(h["metal"]?.string ?? Self.metalFromName(name)),
            "currency": .string(currency), "statement_value": .from(h["value"]?.double), "statement_date": .string(asOf),
            "source_doc_id": .from(documentId),
        ]
        if let invested = h["invested"]?.double { values["invested"] = .number(invested) }
        if let avg = h["avg_cost"]?.double { values["avg_cost"] = .number(avg) }

        if let existing = try await findHolding(isin: isin, symbol: symbol, name: name, accountId: accountId, kind: kind, person: person) {
            if let existingAsOf = existing.asOf, existingAsOf > asOf {
                // The app already knows newer purchases or sales. Compare what it expected on the statement date.
                let later = try await tx.scalarDouble("""
                select coalesce(sum(case when type in ('buy','sip','switch_in','bonus') then units when type in ('sell','redeem','switch_out') then -units else 0 end), 0)
                from investment_txns where holding_id = $1 and date > $2::date
                """, [.int(existing.id), .text(asOf)]) ?? 0
                let expected = existing.units - later
                if abs(expected - units) > 0.01 {
                    try await review("\(name): the statement of \(Dates.short(asOf)) shows \(Money.units(units)) units, the app expected \(Money.units(expected)).",
                                     table: "holdings", id: existing.id)
                    reviews += 1
                }
                values = values.filter { ["statement_value", "statement_date", "isin", "plan", "metal", "source_doc_id"].contains($0.key) && !$0.value.isNull }
            } else {
                values["units"] = .number(units)
                values["as_of"] = .string(asOf)
                values["not_sure"] = .bool(false)
            }
            if let price = h["price"]?.double, (existing.lastPriceDate ?? "") < asOf {
                values["last_price"] = .number(price)
                values["last_price_date"] = .string(asOf)
                values["price_source"] = .string("statement")
            }
            if existing.personId != nil { values.removeValue(forKey: "person_id") }
            try await tx.update("holdings", id: existing.id, values.filter { !($0.value.isNull && ["isin", "symbol", "plan", "metal", "account_id"].contains($0.key)) })
            summary.holdings += 1
            return existing.id
        }
        values["units"] = .number(units)
        values["as_of"] = .string(asOf)
        if let price = h["price"]?.double {
            values["last_price"] = .number(price)
            values["last_price_date"] = .string(asOf)
            values["price_source"] = .string("statement")
        }
        summary.holdings += 1
        return try await tx.insert("holdings", values)
    }

    static func metalFromName(_ name: String) -> String? {
        let n = name.lowercased()
        if n.contains("silver") { return "silver" }
        if n.contains("gold") || n.contains("sgb") || n.contains("sovereign gold") { return "gold" }
        return nil
    }

    /// Returns false when the transaction was already known.
    func applyInvestmentTxn(_ t: JSONValue, name: String, date: String, holderPerson: Int?,
                            accountFor: (String?, String) async throws -> Int?) async throws -> Bool {
        let kind = t["kind"]?.string ?? "mutual_fund"
        let type = t["type"]?.string ?? "other"
        let isin = t["isin"]?.string?.uppercased()
        let symbol = t["symbol"]?.string?.uppercased()
        let units = t["units"]?.double
        let amount = t["amount"]?.double
        let accountId = try await accountFor(t["account_ref"]?.string, kind == "mutual_fund" ? "folio" : (kind == "stock_us" ? "broker_us" : "demat"))
        let owner: Int?
        if let accountId { owner = try await tx.scalarInt("select person_id from accounts where id = $1", [.int(accountId)]) ?? holderPerson }
        else { owner = holderPerson }

        var holding = try await findHolding(isin: isin, symbol: symbol, name: name, accountId: accountId, kind: kind, person: owner)
        if let h = holding {
            // The same purchase seen twice (an email and a statement, one maybe without a reference) is one purchase,
            // but only within the same holding: two people's identical SIPs are two purchases.
            let seen = try await tx.scalarInt("""
            select count(*) from investment_txns
            where holding_id = $1 and date = $2::date and type = $3
              and coalesce(round(units, 4), -1) = coalesce(round($4::numeric, 4), -1)
              and coalesce(round(amount, 2), -1) = coalesce(round($5::numeric, 2), -1)
            """, [.int(h.id), .text(date), .text(type), .opt(units), .opt(amount)]) ?? 0
            if seen > 0 { return false }
        } else {
            let id = try await tx.insert("holdings", [
                "account_id": .from(accountId), "person_id": .from(owner), "kind": .string(kind), "name": .string(name),
                "isin": .from(isin), "symbol": .from(symbol), "metal": .from(Self.metalFromName(name)), "units": 0,
                "currency": .string(kind == "stock_us" ? "USD" : "INR"), "as_of": .string(date), "source_doc_id": .from(documentId),
            ])
            holding = try await tx.row(Holding.self, "select h.*, null as institution, null as account_number from holdings h where id = $1", [.int(id)])
        }
        guard let h = holding else { return false }
        let key = "\(h.id)|\(date)|\(type)|\(Self.r2(units))|\(Self.r2(amount))|\(Self.norm(t["ref"]?.string))"
        try await tx.insert("investment_txns", [
            "holding_id": .number(Double(h.id)), "date": .string(date), "type": .string(type), "units": .from(units),
            "price": .from(t["price"]?.double), "amount": .from(amount), "ref": .from(t["ref"]?.string),
            "dedup_key": .string(key), "source_doc_id": .from(documentId),
        ])
        // Statements already include anything on or before their date.
        if let u = units, (h.statementDate ?? "") < date {
            let sign: Double = ["buy", "sip", "switch_in", "bonus"].contains(type) ? 1 : (["sell", "redeem", "switch_out"].contains(type) ? -1 : 0)
            if sign != 0 {
                var patch: [String: JSONValue] = ["units": .number(max(h.units + sign * u, 0)), "as_of": .string(max(h.asOf ?? date, date))]
                if sign > 0, let amount { patch["invested"] = .number((h.invested ?? 0) + amount) }
                if sign < 0, let inv = h.invested, h.units > 0 { patch["invested"] = .number(inv * max(h.units - u, 0) / h.units) }
                try await tx.update("holdings", id: h.id, patch)
            }
        }
        return true
    }

    /// The words a bank prints when money moves to the holder's own account, each as whole words in this order inside one
    /// part of the row. A word is also found in its usual other forms (`transferForms`), so "OWN ACCOUNTS" and "SELF
    /// TRANSFERRED" count, and "A/C" reads as "AC".
    static let transferWords: [[String]] = [["SELF", "TRANSFER"], ["OWN", "ACCOUNT"], ["TO", "SELF"], ["SELF", "AC"], ["SELF", "A", "C"],
                                            ["OWN", "AC"], ["OWN", "A", "C"], ["TRF", "TO", "OWN"]]
    static let transferForms: [String: Set<String>] = ["TRANSFER": ["TRANSFER", "TRANSFERS", "TRANSFERRED"],
                                                       "ACCOUNT": ["ACCOUNT", "ACCOUNTS"]]
    /// The same words as banks also print them, run together, sweeps included ("SELFTRANSFER", "AUTOSWEEP", "SWEEPOUT").
    /// Harsh counts these as the holder's own money moving whatever the spelling (13 December 2026, asked whether bank
    /// self-transfer and sweep words count: "Yes that's okay").
    static let joinedTransferWords: Set<String> = ["SELFTRANSFER", "SELFTRF", "TOSELF", "OWNACCOUNT", "OWNAC",
                                                   "AUTOSWEEP", "SWEEPIN", "SWEEPOUT", "SWEEPTRF"]
    /// What may follow "TO SELF" in its part of the row when the money went to the holder's own account: an account,
    /// deposit or transfer word, or a bank's own word (`FamilyTransfers.filler`). A number, a masked number or a bank's
    /// branch code ("XXXXXX1234", "ICIC0001234") counts too, and so does "TO SELF" ending its part ("IMPS/TO SELF/...").
    /// Any other word is a payee's name, as in "TO SELF HELP GROUP" or "TO SELF DRIVE CARS".
    static let afterToSelf: Set<String> = ["A", "AC", "ACC", "ACCT", "ACCOUNT", "ACCOUNTS", "TRANSFER", "TRANSFERS", "TRANSFERRED",
                                           "TRF", "TFR", "SB", "SAVING", "SAVINGS", "CURRENT", "CA", "FD", "TD", "RD", "DEPOSIT"]
    /// The words a bank prints right after "SWEEP" when money sweeps between the holder's own accounts ("SWEEP IN",
    /// "SWEEP TO FD", "SWEEP TRANSFER"); a number there counts too. A payee's name after it ("SWEEP SMART") does not.
    static let afterSweep: Set<String> = ["IN", "OUT", "TO", "FROM", "TRF", "TFR", "TRANSFER", "TRANSFERS", "TRANSFERRED", "FD", "TD",
                                          "DEP", "DEPOSIT", "REV", "REVERSAL", "CR", "DR", "MOD", "AC", "A"]
    /// The words a bank prints right before "SWEEP" ("AUTO SWEEP", "REVERSE SWEEP"). Nothing else before it counts: a
    /// reference number, "TO" or "DR" stands before a payee's name too ("UPI/PAID TO SWEEP SMART").
    static let beforeSweep: Set<String> = ["AUTO", "REVERSE", "REV"]

    /// One word of a row for this check, with letters and digits apart ("TRANSFER123" is "TRANSFER" and "123"), and
    /// whether it stands for a number: digits, a bank's mask ("XXXXXX" of "XXXXXX1234") or part of a bank's branch code
    /// ("ICIC" of "ICIC0001234": four letters, a 0, then six more).
    struct TransferWord { let word: String; let number: Bool }

    /// The row's parts as the bank divides them with "/", "|", a backslash, ":" or "*", each as its words. "A/C" stays whole, as
    /// the word "AC", also with a number or a mask stuck to it ("SELF A/C1234", "SELF A/CXXXX1234"); a "-" or a space joins
    /// words inside one part ("SELF-TRANSFER", "SWEEP-IN").
    static func transferParts(_ description: String) -> [[TransferWord]] {
        let text = description.uppercased()
            .replacingOccurrences(of: "(?<![A-Z0-9])A/C(?=X*(?:[0-9]|[^A-Z0-9]|$))", with: "AC ", options: .regularExpression)
        return text.split(whereSeparator: { "/|\\:*".contains($0) }).map { part in
            FamilyTransfers.words(String(part)).flatMap { token -> [TransferWord] in
                let code = token.count == 11 && token.prefix(4).allSatisfy(\.isLetter) && Array(token)[4] == "0"
                var pieces: [String] = [], piece = ""
                for ch in token {
                    if let last = piece.last, last.isNumber != ch.isNumber { pieces.append(piece); piece = "" }
                    piece.append(ch)
                }
                if !piece.isEmpty { pieces.append(piece) }
                return pieces.map { w in
                    TransferWord(word: w, number: code || w.allSatisfy(\.isNumber) || w.allSatisfy { $0 == "X" })
                }
            }
        }.filter { !$0.isEmpty }
    }

    /// Whether a row's words say the money moved to the holder's own account, judged inside each part of the row the bank
    /// divides with "/" and the like. Whole words only (issue #130), so "UPI/RAMU SWEEPER" and "CLEANSWEEP SERVICES"
    /// aren't sweeps, "PAID TO SWEEP SMART" is a payment to a cleaning firm, and "PAID TO SELF HELP GROUP" is a payment to
    /// a group, not to the holder. Usual other forms count ("OWN ACCOUNTS", "SELF TRANSFERRED"), as do words run together
    /// or joined by a dash ("SELFTRANSFER", "SELF-TRANSFER", "AUTOSWEEP") and words with a number stuck to them ("SELF
    /// TRANSFER123").
    static func looksLikeTransfer(_ description: String) -> Bool {
        for part in transferParts(description) {
            let said = part.map(\.word)
            for (i, w) in said.enumerated() {
                if joinedTransferWords.contains(w) { return true }
                if w == "SWEEP" {
                    if i > 0, beforeSweep.contains(said[i - 1]) { return true }
                    if i + 1 < said.count, afterSweep.contains(said[i + 1]) || said[i + 1].allSatisfy(\.isNumber) { return true }
                    continue
                }
                for phrase in transferWords where i + phrase.count <= said.count {
                    guard phrase.indices.allSatisfy({ (transferForms[phrase[$0]] ?? [phrase[$0]]).contains(said[i + $0]) }) else { continue }
                    if phrase == ["TO", "SELF"], i + 2 < said.count {
                        let next = part[i + 2]
                        guard next.number || afterToSelf.contains(next.word) || FamilyTransfers.filler.contains(next.word) else { continue }
                    }
                    return true
                }
            }
        }
        return false
    }
}
