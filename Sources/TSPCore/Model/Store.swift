import Foundation
import PostgresNIO

/// Reads and writes for every screen. Every write goes through a change batch so it can be undone.
public final class Store: @unchecked Sendable {
    public let db: DB

    public init(db: DB) { self.db = db }

    static func person(_ id: Int?) -> SQLValue { .opt(id) }

    // MARK: People

    public func people() async throws -> [Person] {
        try await db.rows(Person.self, "select * from people order by sort, id")
    }

    // MARK: Accounts and banks

    public func accounts() async throws -> [Account] {
        try await db.rows(Account.self, "select * from accounts order by institution, id")
    }

    public func bankAccounts(person: Int?) async throws -> [BankAccountRow] {
        let month = Dates.monthKey(Date())
        return try await db.rows(BankAccountRow.self, """
        select a.id, a.person_id, a.kind, a.institution, a.name, a.number,
               b.amount as balance, b.as_of,
               (select sum(amount) from transactions t where t.account_id = a.id and t.direction = 'in' and not t.is_transfer and to_char(t.date, 'YYYY-MM') = $2) as month_in,
               (select sum(amount) from transactions t where t.account_id = a.id and t.direction = 'out' and not t.is_transfer and to_char(t.date, 'YYYY-MM') = $2) as month_out
        from accounts a
        left join lateral (select amount, as_of from balances where account_id = a.id order by as_of desc limit 1) b on true
        where a.kind in ('bank', 'cash', 'wallet') and not a.closed and ($1::int is null or a.person_id = $1)
        order by a.institution, a.id
        """, [Self.person(person), .text(month)])
    }

    public func transactions(account: Int? = nil, direction: String? = nil, month: String? = nil, person: Int?, limit: Int = 500) async throws -> [BankTransaction] {
        try await db.rows(BankTransaction.self, """
        select t.id, t.account_id, t.date, t.description, t.amount, t.direction, t.balance_after, t.ref, t.category,
               t.category_by, t.is_transfer, t.not_sure, a.institution, a.person_id, t.note, t.label
        from transactions t join accounts a on a.id = t.account_id
        where ($1::int is null or a.person_id = $1)
          and ($2::int is null or t.account_id = $2)
          and ($3::text is null or t.direction = $3)
          and ($4::text is null or to_char(t.date, 'YYYY-MM') = $4)
        order by t.date desc, t.id desc
        limit $5
        """, [Self.person(person), .opt(account), .opt(direction), .opt(month), .int(limit)])
    }

    public struct MonthTotal: Codable, Hashable, Sendable {
        public var month: String
        public var total: Double
    }

    public struct CategoryTotal: Codable, Hashable, Sendable {
        public var category: String
        public var total: Double
        public var count: Int
    }

    /// One of Harsh's labels with its total, under the category its rows count in.
    public struct LabelTotal: Codable, Hashable, Sendable {
        public var category: String
        public var label: String
        public var total: Double
        public var count: Int
    }

    /// Money in or out per month (transfers between the family's own accounts left out).
    public func monthlyTotals(direction: String, months: Int, person: Int?) async throws -> [MonthTotal] {
        let keys = Dates.recentMonths(months)
        let rows = try await db.rows(MonthTotal.self, """
        select to_char(t.date, 'YYYY-MM') as month, sum(t.amount)::float8 as total
        from transactions t join accounts a on a.id = t.account_id
        where t.direction = $1 and not t.is_transfer and ($2::int is null or a.person_id = $2)
          and to_char(t.date, 'YYYY-MM') >= $3
        group by 1 order by 1
        """, [.text(direction), Self.person(person), .text(keys.first ?? "0000-00")])
        let byMonth = Dictionary(uniqueKeysWithValues: rows.map { ($0.month, $0.total) })
        return keys.map { MonthTotal(month: $0, total: byMonth[$0] ?? 0) }
    }

    public func categoryTotals(direction: String, month: String, person: Int?) async throws -> [CategoryTotal] {
        try await db.rows(CategoryTotal.self, """
        select coalesce(t.category, 'Other') as category, sum(t.amount)::float8 as total, count(*)::int as count
        from transactions t join accounts a on a.id = t.account_id
        where t.direction = $1 and not t.is_transfer and ($2::int is null or a.person_id = $2)
          and to_char(t.date, 'YYYY-MM') = $3
        group by 1 order by 2 desc
        """, [.text(direction), Self.person(person), .text(month)])
    }

    /// The labelled part of each category's total, label by label (Harsh, 14 December 2026: on the Income and Spending
    /// pages in Everyone's view, a label gets its own line with its total under its category). The same rows as
    /// `categoryTotals`, so a label's total is part of its category's and never counted again; transfers are left out.
    public func labelTotals(direction: String, month: String, person: Int?) async throws -> [LabelTotal] {
        try await db.rows(LabelTotal.self, """
        select coalesce(t.category, 'Other') as category, t.label, sum(t.amount)::float8 as total, count(*)::int as count
        from transactions t join accounts a on a.id = t.account_id
        where t.direction = $1 and not t.is_transfer and t.label is not null and ($2::int is null or a.person_id = $2)
          and to_char(t.date, 'YYYY-MM') = $3
        group by 1, 2 order by 3 desc, 2
        """, [.text(direction), Self.person(person), .text(month)])
    }

    // MARK: Investments

    public func holdings(kinds: [String]? = nil, person: Int?) async throws -> [Holding] {
        let kindList = kinds.map { $0.joined(separator: ",") }
        return try await db.rows(Holding.self, """
        select h.*, a.institution, a.number as account_number
        from holdings h left join accounts a on a.id = h.account_id
        where h.units > 0 and ($1::int is null or h.person_id = $1)
          and ($2::text is null or h.kind = any(string_to_array($2, ',')))
        order by h.name
        """, [Self.person(person), .opt(kindList)])
    }

    public func metalFunds(person: Int?) async throws -> [Holding] {
        try await db.rows(Holding.self, """
        select h.*, a.institution, a.number as account_number
        from holdings h left join accounts a on a.id = h.account_id
        where h.units > 0 and h.metal is not null and ($1::int is null or h.person_id = $1)
        order by h.metal, h.name
        """, [Self.person(person)])
    }

    // MARK: Other assets and loans

    public func fixedDeposits(person: Int?) async throws -> [FixedDeposit] {
        try await db.rows(FixedDeposit.self, "select * from fixed_deposits where not closed and ($1::int is null or person_id = $1) order by maturity_date nulls last", [Self.person(person)])
    }

    public func ppfAccounts(person: Int?) async throws -> [PPFAccount] {
        try await db.rows(PPFAccount.self, "select * from ppf_accounts where ($1::int is null or person_id = $1) order by id", [Self.person(person)])
    }

    public func metals(person: Int?) async throws -> [MetalItem] {
        try await db.rows(MetalItem.self, "select * from metals where ($1::int is null or person_id = $1) order by metal, id", [Self.person(person)])
    }

    public func insurance(person: Int?) async throws -> [InsurancePolicy] {
        try await db.rows(InsurancePolicy.self, "select * from insurance_policies where ($1::int is null or person_id = $1) order by next_due nulls last, id", [Self.person(person)])
    }

    public func loans(person: Int?) async throws -> [Loan] {
        try await db.rows(Loan.self, "select * from loans where ($1::int is null or person_id = $1) order by outstanding desc", [Self.person(person)])
    }

    /// The watchlist: items still watched first, then the ones bought or stopped, newest first within each. An item
    /// for nobody in particular is the family's, so it shows for each person too.
    public func watchlist(person: Int?) async throws -> [WatchItem] {
        try await db.rows(WatchItem.self, """
        select id, kind, name, code, locality, city, person_id, note, target_price::float8 as target_price,
               last_price::float8 as last_price, last_price_date::text as last_price_date, added_on::text as added_on, active,
               bought_on::text as bought_on
        from watchlist where ($1::int is null or person_id = $1 or person_id is null)
        order by (active and bought_on is null) desc, added_on desc, id desc
        """, [Self.person(person)])
    }

    public func properties() async throws -> [Property] {
        try await db.rows(Property.self, """
        select p.*, coalesce((select json_agg(json_build_object('personId', o.person_id, 'share', o.share)) from property_owners o where o.property_id = p.id), '[]'::json) as owners
        from properties p order by p.name
        """)
    }

    public func papers(property: Int) async throws -> [PropertyPaper] {
        try await db.rows(PropertyPaper.self, """
        select pp.id, pp.property_id, pp.document_id, pp.title, d.file_name
        from property_papers pp left join documents d on d.id = pp.document_id
        where pp.property_id = $1 order by pp.id
        """, [.int(property)])
    }

    // MARK: Documents, review, history

    public func documents(limit: Int = 200) async throws -> [DocumentRow] {
        try await db.rows(DocumentRow.self, "select * from documents where doc_type is distinct from 'paper' order by added_at desc limit $1", [.int(limit)])
    }

    public func document(_ id: Int) async throws -> DocumentRow? {
        try await db.row(DocumentRow.self, "select * from documents where id = $1", [.int(id)])
    }

    public func openReviews() async throws -> [ReviewItem] {
        try await db.rows(ReviewItem.self, """
        select r.*, d.file_name from review_items r left join documents d on d.id = r.document_id
        where r.status = 'open' order by r.created_at desc
        """)
    }

    public func batches(limit: Int = 200) async throws -> [ChangeBatch] {
        try await db.rows(ChangeBatch.self, """
        select b.id, b.at, b.label, b.source, b.undone_at, b.undo_of,
               (select count(*)::int from change_log c where c.batch_id = b.id) as changes
        from batches b
        where exists (select 1 from change_log c where c.batch_id = b.id)
        order by b.id desc limit $1
        """, [.int(limit)])
    }

    public enum UndoError: Error, LocalizedError {
        case blocked(String), alreadyUndone, personHasNotes, personHasLabels, labelPersonGone, labelTakenSince
        public var errorDescription: String? {
            switch self {
            case .blocked(let label): return "Undo \"\(label)\" first. It changed the same thing later."
            case .alreadyUndone: return "This change was already undone."
            case .personHasNotes: return "The agent keeps notes about this person. Forget those notes first, then undo."
            case .personHasLabels: return "This person has labels that repeat on later rows. Remove those labels first, then undo."
            case .labelPersonGone: return "This label was for a person who has since been taken out. Undo taking them out first, then undo this."
            case .labelTakenSince: return "A later label now covers the same place and person. Remove that label first, then undo."
            }
        }
    }

    /// Undoes one batch. Refuses, naming the change in the way, if something later touched the same items.
    public func undo(batch: Int) async throws -> Int {
        try await undo(batch: batch, assistantReason: nil).count
    }

    /// Undoes one batch and returns the undo's own batch. When the assistant undoes, its reason is saved in the same
    /// transaction, so the undo and its reason go in together or not at all.
    func undo(batch: Int, assistantReason: String?, held: Int? = nil) async throws -> (count: Int, undo: Int) {
        let label = try await db.scalarText("select label from batches where id = $1", [.int(batch)]) ?? "change"
        do {
            let (count, undo) = try await db.batch("Undo: \(label)", source: "undo") { tx in
                let count = try await tx.scalarInt("select tsp_undo_batch($1)", [.int(batch)]) ?? 0
                if let assistantReason {
                    try await Self.noteAssistantChange(reason: assistantReason, label: "Undo: \(label)", held: held, in: tx)
                }
                return count
            }
            try await db.execute("update documents set status = 'undone' where batch_id = $1", [.int(batch)])
            return (count, undo)
        } catch let error as PSQLError {
            let message = error.serverInfo?[.message] ?? ""
            if message.hasPrefix("TSP_BLOCKED:") { throw UndoError.blocked(String(message.dropFirst("TSP_BLOCKED:".count))) }
            if message.hasPrefix("TSP_ALREADY_UNDONE") { throw UndoError.alreadyUndone }
            if error.serverInfo?[.constraintName] == "memory_notes_person_id_fkey" { throw UndoError.personHasNotes }
            // A label rule in the way. These name no History entry, so each says plainly what to do.
            if error.serverInfo?[.constraintName] == "label_rules_one_label" { throw UndoError.labelTakenSince }
            if error.serverInfo?[.constraintName] == "label_rules_person_id_fkey" {
                // Either this undo takes a person out who still has label rules, or it brings back a rule for a person
                // who has since been taken out. The undone change tells which: did it add a person?
                let addedPerson = try await db.scalarInt(
                    "select count(*)::int from change_log where batch_id = $1 and table_name = 'people' and action = 'insert'", [.int(batch)]) ?? 0
                throw addedPerson > 0 ? UndoError.personHasLabels : UndoError.labelPersonGone
            }
            throw error
        }
    }

    // MARK: Mail

    public func mailboxes() async throws -> [Mailbox] {
        try await db.rows(Mailbox.self, "select * from mailboxes order by id")
    }

    public func senders(mailbox: Int) async throws -> [MailSender] {
        try await db.rows(MailSender.self, "select * from mail_senders where mailbox_id = $1 order by looks_money desc, mail_count desc", [.int(mailbox)])
    }

    public func sendersAsking() async throws -> [MailSender] {
        try await db.rows(MailSender.self, "select * from mail_senders where decision = 'ask' order by mail_count desc")
    }

    // MARK: Net worth history

    public func netWorthHistory(person: Int?, days: Int = 400) async throws -> [NetWorthPoint] {
        try await db.rows(NetWorthPoint.self, """
        select date::text as date, assets::float8 as assets, liabilities::float8 as liabilities
        from networth_daily where person_id = $1 and date >= current_date - $2::int order by date
        """, [.int(person ?? 0), .int(days)])
    }

    public func recordNetWorth(person: Int?, assets: Double, liabilities: Double) async throws {
        try await db.execute("""
        insert into networth_daily(date, person_id, assets, liabilities) values (current_date, $1, $2, $3)
        on conflict (date, person_id) do update set assets = excluded.assets, liabilities = excluded.liabilities
        """, [.int(person ?? 0), .double(assets), .double(liabilities)])
    }

    // MARK: Settings

    public func setting(_ key: String) async throws -> String? {
        try await db.scalarText("select value from meta where key = $1", [.text("setting." + key)])
    }

    public func setSetting(_ key: String, _ value: String) async throws {
        try await db.execute("insert into meta(key, value) values ($1, $2) on conflict (key) do update set value = excluded.value",
                             [.text("setting." + key), .text(value)])
    }

    // MARK: Manual edits (each one is its own undoable batch)

    @discardableResult
    public func add(_ table: String, _ values: [String: JSONValue], label: String) async throws -> Int {
        try await db.batch(label, source: "manual") { tx in try await tx.insert(table, values) }.0
    }

    public func edit(_ table: String, id: Int, _ values: [String: JSONValue], label: String) async throws {
        _ = try await db.batch(label, source: "manual") { tx in try await tx.update(table, id: id, values) }
    }

    /// The longest note on a family transfer: a brief, short description (Harsh, 13 December 2026: "I also want an option
    /// in TSP where I could write a brief or a short description about any money that is transferred among family members").
    public static let noteLimit = 300

    public enum NoteError: LocalizedError, Equatable {
        case notATransfer, tooLong, gone
        public var errorDescription: String? {
            switch self {
            case .notATransfer: return "A note goes on money moved between family members."
            case .tooLong: return "Keep the note to \(Store.noteLimit) letters or fewer."
            case .gone: return "That transaction is no longer here."
            }
        }
    }

    /// Saves Harsh's note on a family transfer, or takes it away when the note is empty: one change in History, which
    /// Undo reverses. A note already saved can still be changed or taken away after its row stops counting as a transfer,
    /// so no note is ever stuck. The same note again changes nothing.
    public func setTransferNote(_ id: Int, note: String) async throws {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= Self.noteLimit else { throw NoteError.tooLong }
        struct Row: Decodable { let familyTransfer: Bool; let note: String? }
        // A family transfer is a row the app marked as one, or one filed under "Transfer" (shown as "Transferred money
        // between family members"), the same test the row's "Add note" button uses.
        // A fixed deposit opened or matured is the family's own money moving too, but not between family members, so it
        // takes no note.
        let check = """
        select ((is_transfer or category = 'Transfer') and category is distinct from 'Fixed deposit') as family_transfer, note
        from transactions where id = $1
        """
        guard let before = try await db.row(Row.self, check, [.int(id)]) else { throw NoteError.gone }
        if text == (before.note ?? "") { return }   // the same note again changes nothing
        // Checked again inside the change, with the row held, so a category change or Undo landing in between can't put
        // a note on a row that is no longer a family transfer.
        _ = try await db.batch(text.isEmpty ? "Removed a note on a family transfer" : "Note on a family transfer", source: "manual") { tx in
            guard let row = try await tx.row(Row.self, check + "\nfor update", [.int(id)]) else { throw NoteError.gone }
            guard row.familyTransfer || row.note != nil else { throw NoteError.notATransfer }
            try await tx.update("transactions", id: id, ["note": text.isEmpty ? .null : .string(text)])
        }
    }

    public func remove(_ table: String, id: Int, label: String) async throws {
        _ = try await db.batch(label, source: "manual") { tx in try await Self.removeRows(table, id: id, in: tx) }
    }

    /// Notes, inside the change's own batch, that the assistant made it and why. When the change is a held one that Harsh
    /// said Yes to, it is marked done in the same transaction, so the change and its answer go in together or not at all,
    /// and the change is linked to the chat and message that held it.
    static func noteAssistantChange(reason: String, label: String, held: Int?, in tx: Tx) async throws {
        if let held {
            try await tx.execute("""
            insert into assistant_changes(batch_id, reason, chat_id, message_id)
            select current_setting('tsp.batch')::bigint, $1, h.chat_id, h.message_id from (select $2::int as id) x
            left join held_changes h on h.id = x.id
            """, [.text(reason), .int(held)])
            try await tx.execute("""
            update held_changes set status = 'done', batch_id = current_setting('tsp.batch')::bigint, result = $2, decided_at = now()
            where id = $1 and status = 'releasing'
            """, [.int(held), .text(label)])
        } else {
            try await tx.execute("insert into assistant_changes(batch_id, reason) values (current_setting('tsp.batch')::bigint, $1)", [.text(reason)])
        }
    }

    /// Deletes a record with what belongs only to it (a property's owners and papers, an account's rows and balances,
    /// a holding's transactions), inside the caller's batch, so one Undo brings it all back.
    static func removeRows(_ table: String, id: Int, in tx: Tx) async throws {
        if table == "properties" {
            try await tx.execute("delete from property_owners where property_id = $1", [.int(id)])
            try await tx.execute("delete from property_papers where property_id = $1", [.int(id)])
        }
        if table == "accounts" {
            try await tx.execute("delete from transactions where account_id = $1", [.int(id)])
            try await tx.execute("delete from balances where account_id = $1", [.int(id)])
        }
        if table == "holdings" {
            try await tx.execute("delete from investment_txns where holding_id = $1", [.int(id)])
        }
        try await tx.delete(table, id: id)
    }

    /// Replaces a property's owners. Someone always owns it (issue #27, option A): no owner at all is refused.
    public func setPropertyOwners(_ property: Int, owners: [PropertyOwner]) async throws {
        guard owners.contains(where: { $0.share > 0 }) else { throw OwnerBoxError.noOwner }
        _ = try await db.batch("Change owners", source: "manual") { tx in
            try await tx.execute("delete from property_owners where property_id = $1", [.int(property)])
            for o in owners {
                try await tx.insert("property_owners", ["property_id": .from(property), "person_id": .from(o.personId), "share": .number(o.share)])
            }
        }
    }

    public func resolveReview(_ id: Int, status: String) async throws {
        _ = try await db.batch("Checked an item", source: "manual") { tx in
            try await tx.update("review_items", id: id, ["status": .string(status)])
        }
    }
}
