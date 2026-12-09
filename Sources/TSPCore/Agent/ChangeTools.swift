import Foundation

/// The assistant's tools that change records (the AI agent build plan, section 2, step 3, first part): the watchlist,
/// settling a "not sure" item, deleting a record, and undoing one of its own changes.
///
/// Every change is one batch in the app's change history, marked as the assistant's, with the reason it gave, so History
/// shows it and the usual Undo works. A change can carry "not sure", which puts a card in "Needs you". A delete, a
/// removal from the watchlist, or an undo is held: the app itself asks Harsh "Do you want to ...?" on a card with Yes
/// and No, and only his press of Yes carries it out (Harsh, 2026-11-15: "the app itself asks me, "Do you want to delete
/// this?" and this gives me two options: yes or no"). Nothing typed, by him or in a tool answer, can release it.
public enum ChangeTools {
    public static let all: [AgentTool] = [changeWatchlist, settleNeedsYou, deleteRecord, undoChange]

    // MARK: Shared steps

    static let reasonField = ToolSchema.text("In a few words, why this change: usually what Harsh asked, in his words.")
    static let notSureField = ToolSchema.text("Only if you are not sure this is right: what you are unsure of. Harsh then gets a card to check it.")

    static func reason(_ input: ToolInput) throws -> String {
        guard let r = try input.string("reason") else { throw ToolError.badInput("reason is needed: say in a few words why, usually what Harsh asked.") }
        return String(r.prefix(500))
    }

    /// Runs one change as its own batch in the change history, marked as the assistant's, with its reason, and a "not
    /// sure" card when the assistant wasn't sure. The body returns the record it changed, if one remains.
    /// `records` is how many records the change touches, counted toward the question's limit of 10 (set_category
    /// counts its own, so it passes 0).
    static func change(_ ctx: AgentContext, _ label: String, reason: String, notSure: String? = nil, table: String, records: Int = 1,
                       _ body: (Tx) async throws -> Int?) async throws -> (batch: Int, record: Int?) {
        // A backstop: once web news came in, a change goes ahead only as Harsh's Yes on a held change.
        if ctx.tally.webNewsCameIn && ctx.releasing == nil {
            throw ToolError.badInput("News from the web came in, so this change has to wait for Harsh's Yes. Ask him in your answer.")
        }
        let (record, batch) = try await ctx.store.db.batch(label, source: "assistant") { tx -> Int? in
            let record = try await body(tx)
            try await Store.noteAssistantChange(reason: reason, label: label, held: ctx.releasing, in: tx)
            if let notSure {
                _ = try await tx.insert("review_items", ["entity_table": .string(table), "entity_id": .from(record),
                                                          "message": .string("Check this: \(label). The assistant wasn't sure: \(notSure)")])
            }
            return record
        }
        ctx.changes.add(batch)
        ctx.tally.add(records)
        return (batch, record)
    }

    /// Every record changed while answering one question counts, whichever tool changes it, and once 10 have been
    /// changed the next change waits for Harsh's Yes (Harsh, 2026-11-16: "I will also go with your recommendation
    /// regarding how the assistant should count the records being changed before asking me first"). `what` is the
    /// app's own words for the change. Carrying out his Yes goes ahead, once `hold` has checked it is exactly that
    /// change. Notes are not records: they stay out of the change history, so they don't count.
    static func pastLimit(_ name: String, _ input: ToolInput, _ ctx: AgentContext, records: Int = 1, notSure: String? = nil,
                          what: () async throws -> String) async throws -> JSONValue? {
        if ctx.releasing != nil { return try await hold(name, input, ctx, question: "") }
        if ctx.tally.webNewsCameIn {
            return try await hold(name, input, ctx, question: "\(try await what())? News from the web came in while answering, so the assistant asks first.",
                                  notSure: notSure)
        }
        let done = ctx.tally.records
        guard done + records > SaveTools.manyAtOnce else { return nil }
        let question = "\(try await what())? The assistant has already changed \(done) record\(done == 1 ? "" : "s") for this question."
        return try await hold(name, input, ctx, question: question, notSure: notSure)
    }

    /// The id of a record that must exist, with the words that name it (from `column`).
    static func existing(_ input: ToolInput, key: String = "id", table: String, column: String = "id",
                         ctx: AgentContext) async throws -> (id: Int, name: String) {
        guard try input.number(key) != nil else { throw ToolError.badInput("\(key) is needed: the record's id from a find tool.") }
        let id = try input.int(key, default: 0, range: 1...Int(Int32.max))
        struct Row: Decodable { let name: String? }
        guard let row = try await ctx.store.db.row(Row.self, "select \(column)::text as name from \(table) where id = $1", [.int(id)]) else {
            throw ToolError.badInput("There is no record with id \(id) there. Look it up again with a find tool.")
        }
        return (id, row.name ?? "")
    }

    /// Holds a change for Harsh's Yes or No. The request is saved as a held change, the card in the Ask tab asks
    /// `question` with Yes and No, and nothing changes now. Returns nil (go ahead) only when the app is carrying out this
    /// very held change because Harsh pressed Yes: that is set by the app, never by anything Claude sends.
    /// `detail` is kept with the held change by the app (such as how many records the question counted) and is part of
    /// what is carried out on Yes; Claude's own input can't set it.
    static func hold(_ name: String, _ input: ToolInput, _ ctx: AgentContext, question: String,
                     detail: [String: JSONValue] = [:], notSure: String? = nil) async throws -> JSONValue? {
        if let releasing = ctx.releasing {
            // Carrying out a held change: it must be this tool, with exactly what was held.
            struct Row: Decodable { let tool: String; let input: JSONValue }
            guard let row = try await ctx.store.db.row(Row.self, "select tool, input from held_changes where id = $1 and status = 'releasing'",
                                                       [.int(releasing)]),
                  row.tool == name, row.input == .object(input.raw) else {
                throw ToolError.badInput("This isn't the change Harsh said yes to.")
            }
            return nil
        }
        let stored = input.raw.merging(detail) { _, app in app }
        // A "not sure" note goes into Needs you on Yes, so the card says so, in full: the same text the caller passes to
        // `change`, which writes it.
        var question = question
        if let notSure { question += " It also puts a check in Needs you: \"\(notSure)\"." }
        let held = try await ctx.store.db.insert("held_changes", ["tool": .string(name), "input": .object(stored), "ask": .string(question)])
        ctx.changes.addHeld(held)
        // The card shows Harsh everything; what goes back to Claude has any email address hidden, as in every tool answer.
        return ["held": true, "changed": false, "held_id": .int(held), "question": .string(MemoryTools.clean(question)),
                "note": "Nothing has changed. The app asks Harsh this with Yes and No buttons under your answer, and only his press of Yes carries it out. Tell him in a short sentence what is waiting for him. If he answers in words, point him to the buttons."]
    }

    /// The record a held question is about, in words built by the app from the record itself, so two alike records never
    /// read the same: whose it is, and its amount and date. Claude's wording plays no part. Only an account shows its
    /// masked number (Harsh, 2026-11-15, allowed that for accounts only); other records are told apart by owner, amount
    /// and date. Every figure is the one the app's own pages and tools show.
    static func describe(_ kind: String, id: Int, ctx: AgentContext) async throws -> String? {
        struct Row: Decodable {
            let name: String?; let amount: Double?; let other: Double?; let day: String?; let person: Int?; let number: String?; let sort: String?
        }
        let sql: String
        switch kind {
        case "deposit": sql = "select bank as name, principal::float8 as amount, null::float8 as other, maturity_date::text as day, person_id as person, null as number, null as sort from fixed_deposits where id = $1"
        case "ppf": sql = "select institution as name, balance::float8 as amount, null::float8 as other, as_of::text as day, person_id as person, null as number, null as sort from ppf_accounts where id = $1"
        case "loan": sql = "select lender as name, outstanding::float8 as amount, null::float8 as other, end_date::text as day, person_id as person, null as number, kind as sort from loans where id = $1"
        case "insurance": sql = "select insurer as name, sum_assured::float8 as amount, null::float8 as other, end_date::text as day, person_id as person, name as number, kind as sort from insurance_policies where id = $1"
        case "property": sql = "select name, value::float8 as amount, cost::float8 as other, city as day, null::int as person, null as number, null as sort from properties where id = $1"
        case "gold": sql = "select coalesce(description, form) as name, value::float8 as amount, cost::float8 as other, grams::text as day, person_id as person, form as number, metal as sort from metals where id = $1"
        case "holding": sql = "select name, units::float8 as amount, null::float8 as other, coalesce(symbol, isin) as day, person_id as person, null as number, null as sort from holdings where id = $1"
        case "account": sql = "select institution as name, null::float8 as amount, null::float8 as other, null as day, person_id as person, number, kind as sort from accounts where id = $1"
        case "transaction": sql = "select t.description as name, t.amount::float8 as amount, null::float8 as other, t.date::text as day, a.person_id as person, a.number, a.institution || '|' || t.direction as sort from transactions t join accounts a on a.id = t.account_id where t.id = $1"
        case "watchlist": sql = "select name, null::float8 as amount, null::float8 as other, code as day, person_id as person, null as number, null as sort from watchlist where id = $1"
        default: return nil
        }
        guard let r = try await ctx.store.db.row(Row.self, sql, [.int(id)]) else { return nil }
        let names = try await ReadTools.names(ctx)
        let owner = r.person.flatMap { names[$0] }
        let whose = owner.map { "\($0)'s" }
        let name = "\"\((r.name ?? ""))\""
        func money(_ v: Double?) -> String? { v.map { Money.full($0, paise: $0 != $0.rounded()) } }
        // %g never becomes a whole number, so a huge stored figure still reads as words.
        func plain(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : String(format: "%g", v) }
        let parts: [String?]
        switch kind {
        case "deposit":
            parts = ["the fixed deposit at \(name)", whose, money(r.amount), r.day.map { "maturing \(Dates.long($0))" }]
        case "ppf":
            parts = ["the PPF account at \(name)", whose, money(r.amount).map { "balance \($0)" }, r.day.map { "as of \(Dates.long($0))" }]
        case "loan":
            // A loan whose amount hasn't been read yet isn't said to be paid off (as in find_records).
            let reviews = try await ctx.store.openReviews()
            let unread = (r.amount ?? 0) == 0 && reviews.contains { $0.entityTable == "loans" && $0.entityId == id }
            let owed = unread ? "the amount still owed not read yet" : money(r.amount).map { "\($0) still owed" }
            parts = ["the \(loanWords[r.sort ?? ""] ?? "loan") from \(name)", whose, owed, r.day.map { "ending \(Dates.long($0))" }]
        case "insurance":
            let plan = r.number.map { " \"\($0)\"" } ?? ""
            parts = ["the \(policyWords[r.sort ?? ""] ?? "insurance policy")\(plan) from \(name)", owner.map { "covering \($0)" },
                     money(r.amount).map { "cover \($0)" }, r.day.map { "ending \(Dates.long($0))" }]
        case "property":
            parts = ["the property \(name)", r.day.map { "in \($0)" },
                     money(r.amount).map { "worth \($0)" } ?? money(r.other).map { "bought for \($0)" }]
        case "gold":
            let what = [r.sort == "silver" ? "silver" : "gold", formWords[r.number ?? ""]].compactMap { $0 }.joined(separator: " ")
            parts = ["the \(what) \(name)", whose, r.day.flatMap(Double.init).map { "\(plain($0)) g" },
                     money(r.amount).map { "worth \($0)" } ?? money(r.other).map { "bought for \($0)" }]
        case "holding":
            parts = ["the holding \(name)\(r.day.map { " (\($0))" } ?? "")", whose, r.amount.map { "\(plain($0)) units" }]
        case "account":
            let masked = Account.mask(r.number)
            parts = ["the \(accountWords[r.sort ?? ""] ?? "account") at \(name)\(masked.isEmpty ? "" : " \(masked)")", whose]
        case "transaction":
            let place = (r.sort ?? "").split(separator: "|", maxSplits: 1).map(String.init)
            let masked = Account.mask(r.number)
            parts = ["the transaction \(name)", r.day.map { "on \(Dates.long($0))" },
                     money(r.amount).map { "\($0) \(place.last == "in" ? "in" : "out")" },
                     place.first.map { "in the \($0) account\(masked.isEmpty ? "" : " \(masked)")" }, whose.map { "\($0)" }]
        default:
            parts = ["\((r.name ?? ""))\(r.day.map { " (\($0))" } ?? "")", owner.map { "for \($0)" }]
        }
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    /// Plain words for the kinds the app stores, so a question never shows a stored key such as "broker_us".
    static let loanWords = ["home": "home loan", "car": "car loan", "personal": "personal loan", "education": "education loan",
                            "gold": "gold loan", "card": "credit card dues", "other": "loan"]
    static let policyWords = ["life": "life insurance policy", "term": "term life policy", "health": "health insurance policy",
                              "vehicle": "vehicle insurance policy", "home": "home insurance policy", "other": "insurance policy"]
    static let accountWords = ["bank": "bank account", "cash": "cash", "wallet": "wallet", "demat": "demat account", "folio": "fund folio",
                               "broker_us": "US share account", "card": "credit card", "loan": "loan account"]
    static let formWords = ["jewellery": "jewellery", "coin": "coin", "bar": "bar", "digital": "digital gold", "other": "piece"]

    static func done(_ change: (batch: Int, record: Int?), _ what: String) -> JSONValue {
        ["changed": true, "change_id": .int(change.batch), "id": .int(change.record), "what": .string(what),
         "note": "Harsh sees this change with an Undo button."]
    }

    // MARK: 1. Watchlist

    static let changeWatchlist = AgentTool(
        name: "change_watchlist",
        description: "Add, edit or remove an item on the watchlist: a share, fund, gold or a property area the family is thinking of buying. Removing waits for Harsh to press Yes on the app's question. A property area is only a locality and a city, never a house or plot number. On edit, null empties a field.",
        inputSchema: ToolSchema.object([
            "action": ToolSchema.choice(["add", "edit", "remove"], "What to do."),
            "id": ToolSchema.integer("For edit or remove: the item's id from find_records kind watchlist."),
            "kind": ToolSchema.choice(WatchItem.kinds.map(\.key), "What it is."),
            "name": ToolSchema.text("Its name, for example a company or fund name."),
            "code": ToolSchema.text("For a share or fund: its code, such as INFY.NS or an ISIN."),
            "locality": ToolSchema.text("For a property area: the locality only."),
            "city": ToolSchema.text("For a property area: the city."),
            "person": ToolSchema.text("Who it is for: a person's label or name. Leave out for the family."),
            "why": ToolSchema.text("Why it is being watched, in Harsh's words."),
            "buy_at": ToolSchema.number("A price Harsh would like to buy at, in rupees."),
            "bought_on": ToolSchema.text("The date it was bought, as YYYY-MM-DD, once it is bought."),
            "still_watching": ["type": "boolean", "description": "false to stop watching it without removing it."],
            "reason": reasonField, "not_sure": notSureField,
        ], required: ["action", "reason"]),
        changes: true
    ) { input, ctx in
        guard let action = try input.choice("action", ["add", "edit", "remove"]) else { throw ToolError.badInput("action is needed: add, edit or remove.") }
        let why = try reason(input)
        let notSure = try input.string("not_sure").map { String($0.prefix(500)) }
        switch action {
        case "add":
            guard let typed = try input.string("name") else { throw ToolError.badInput("name is needed to add an item.") }
            let name = String(typed.prefix(300))
            var values = try await watchValues(input, ctx)
            values["name"] = .string(name)
            if values["kind"] == nil { throw ToolError.badInput("kind is needed to add an item: \(WatchItem.kinds.map(\.key).joined(separator: ", ")).") }
            if let ask = try await pastLimit("change_watchlist", input, ctx, notSure: notSure, what: {
                "Add \"\(name)\" to the watchlist (\(try await watchWords(values, ctx, editing: false)))"
            }) { return ask }
            let made = try await change(ctx, "Add to watchlist: \(name)", reason: why, notSure: notSure, table: "watchlist") { tx in
                try await tx.insert("watchlist", values)
            }
            return done(made, "Added \(name) to the watchlist.")
        case "edit":
            let (id, name) = try await existing(input, table: "watchlist", column: "name", ctx: ctx)
            var values = try await watchValues(input, ctx, editing: true)
            if let newName = try input.string("name") { values["name"] = .string(String(newName.prefix(300))) }
            guard !values.isEmpty else { throw ToolError.badInput("Nothing to change: give at least one field.") }
            if let ask = try await pastLimit("change_watchlist", input, ctx, notSure: notSure, what: {
                "Change \(try await describe("watchlist", id: id, ctx: ctx) ?? "\"\(name)\"") on the watchlist: \(try await watchWords(values, ctx, editing: true))"
            }) { return ask }
            let made = try await change(ctx, "Edit watchlist: \(name)", reason: why, notSure: notSure, table: "watchlist") { tx in
                try await tx.update("watchlist", id: id, values)
                return id
            }
            return done(made, "Changed \(name) on the watchlist.")
        default:
            let (id, name) = try await existing(input, table: "watchlist", column: "name", ctx: ctx)
            let item = try await describe("watchlist", id: id, ctx: ctx) ?? name
            if let ask = try await hold("change_watchlist", input, ctx, question: "Remove \(item) from the watchlist?", notSure: notSure) { return ask }
            let made = try await change(ctx, "Remove \(item) from the watchlist", reason: why, notSure: notSure, table: "watchlist") { tx in
                try await Store.removeRows("watchlist", id: id, in: tx)
                return nil
            }
            return done(made, "Removed \(name) from the watchlist.")
        }
    }

    /// What a watchlist change sets, in plain words for the app's question: in an add, in an edit, and when an edit
    /// empties a field.
    static func watchWords(_ values: [String: JSONValue], _ ctx: AgentContext, editing: Bool) async throws -> String {
        let names = try await ReadTools.names(ctx)
        var parts: [String] = []
        for column in ["name", "kind", "code", "locality", "city", "note", "person_id", "target_price", "bought_on", "active"] {
            guard let v = values[column], editing || column != "name" else { continue }
            // In full: the Yes saves all of it, so the card shows all of it.
            let text = "\"\(v.string ?? "")\""
            switch (column, v) {
            case ("person_id", .null): parts.append("now for the family")
            case ("person_id", _): parts.append("\(editing ? "now for" : "for") \(v.double.flatMap { names[Int($0)] } ?? "the family")")
            case ("active", _): parts.append(v == .bool(true) ? (editing ? "watched again" : "being watched") : "no longer watched")
            case (_, .null):
                if column == "target_price" { parts.append("no price to buy at"); break }
                let noun = ["code": "code", "locality": "locality", "city": "city", "note": "reason", "bought_on": "date bought"][column] ?? column
                parts.append("\(noun) removed")
            case ("kind", _):
                let word = (WatchItem.kinds.first { $0.key == v.string }?.label ?? (v.string ?? "")).lowercased()
                parts.append(editing ? "kind to \(word)" : word)
            case ("target_price", _):
                let price = v.double.map { Money.full($0, paise: $0 != $0.rounded()) } ?? "?"
                parts.append(editing ? "to buy at \(price) instead" : "to buy at \(price)")
            case ("bought_on", _):
                let day = v.string.map(SaveTools.plainDate) ?? "?"
                parts.append(editing ? "date bought to \(day)" : "bought \(day)")
            case ("note", _): parts.append(editing ? "reason to \(text)" : "because \(text)")
            case ("name", _): parts.append("name to \(text)")
            default: parts.append(editing ? "\(column) to \(text)" : "\(column) \(text)")
            }
        }
        return parts.isEmpty ? "no details" : parts.joined(separator: ", ")
    }

    /// The watchlist fields given, checked, as the table's columns.
    /// On an edit, an empty value empties that field (issue 71: it used to be skipped while the tool said "Changed");
    /// on an add it just means not given.
    static func watchValues(_ input: ToolInput, _ ctx: AgentContext, editing: Bool = false) async throws -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        func emptied(_ key: String) -> Bool { editing && input.isBlank(key) }
        // A misnamed field is refused rather than dropped, so nothing reads as changed that wasn't.
        let known: Set<String> = ["action", "id", "kind", "name", "code", "locality", "city", "person", "why", "buy_at", "bought_on",
                                  "still_watching", "reason", "not_sure"]
        if let unknown = input.raw.keys.sorted().first(where: { !known.contains($0) }) {
            throw ToolError.badInput("\(unknown) isn't a field of a watchlist item. The fields are: kind, name, code, locality, city, person, why, buy_at, bought_on, still_watching.")
        }
        // An item always has a name and a kind, and is watched or not: those can't be emptied.
        if let kept = ["name", "kind", "still_watching"].first(where: emptied) {
            throw ToolError.badInput("\(kept) can't be emptied: a watchlist item needs it.")
        }
        if let kind = try input.choice("kind", WatchItem.kinds.map(\.key)) { values["kind"] = .string(kind) }
        for (key, column) in [("code", "code"), ("locality", "locality"), ("city", "city"), ("why", "note")] {
            if emptied(key) { values[column] = .null; continue }
            if let v = try input.string(key) { values[column] = .string(String(v.prefix(300))) }
        }
        if input.raw["person"] != nil { values["person_id"] = .from(try await ReadTools.person(input, ctx)?.id) }
        if emptied("buy_at") {
            values["target_price"] = .null
        } else if let price = try input.number("buy_at") {
            guard price > 0 else { throw ToolError.badInput("buy_at must be more than 0.") }
            guard price < SaveTools.tooBig else { throw ToolError.badInput("buy_at is far too large to be right.") }
            values["target_price"] = .number(price)
        }
        if emptied("bought_on") {
            values["bought_on"] = .null
        } else if let day = try input.date("bought_on") { values["bought_on"] = .string(day) }
        if let watching = try input.bool("still_watching") { values["active"] = .bool(watching) }
        return values
    }

    // MARK: 2. Settle "Needs you"

    static let settleNeedsYou = AgentTool(
        name: "settle_needs_you",
        description: "Settle a \"not sure\" item in Needs you once Harsh has checked it: it was right (ok), it has been fixed (fixed), or it doesn't matter (dismissed). Only items with a review_id from find_records kind needs_you.",
        inputSchema: ToolSchema.object([
            "review_id": ToolSchema.integer("The item's review_id."),
            "outcome": ToolSchema.choice(["ok", "fixed", "dismissed"], "How it was settled."),
            "reason": reasonField,
        ], required: ["review_id", "outcome", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        let (id, message) = try await existing(input, key: "review_id", table: "review_items", column: "message", ctx: ctx)
        guard let outcome = try input.choice("outcome", ["ok", "fixed", "dismissed"]) else { throw ToolError.badInput("outcome is needed: ok, fixed or dismissed.") }
        let why = try reason(input)
        // Checked before the limit too, so Harsh is never asked about an item that is already settled.
        guard try await ctx.store.db.scalarInt("select count(*)::int from review_items where id = $1 and status = 'open'", [.int(id)]) == 1 else {
            throw ToolError.badInput("That item is already settled.")
        }
        if let ask = try await pastLimit("settle_needs_you", input, ctx, what: {
            let how = ["ok": "checked and right", "fixed": "fixed", "dismissed": "not needing anything"][outcome] ?? outcome
            return "Mark the Needs you item \"\(message)\" as \(how)"
        }) { return ask }
        let made = try await change(ctx, "Settled: \(message.prefix(80))", reason: why, table: "review_items") { tx in
            // Checked inside the change, so an item settled meanwhile is reported, not settled twice.
            guard try await tx.scalarInt("select count(*)::int from review_items where id = $1 and status = 'open'", [.int(id)]) == 1 else {
                throw ToolError.badInput("That item is already settled.")
            }
            try await tx.update("review_items", id: id, ["status": .string(outcome)])
            return id
        }
        return done(made, "Settled the item as \(outcome).")
    }

    // MARK: 3. Delete a record

    /// What the assistant may delete, by kind: the records the change history covers, but never people, uploaded
    /// papers or files. The column names the record when asking Harsh.
    static let deletable: [String: (table: String, words: String, column: String)] = [
        "deposit": ("fixed_deposits", "fixed deposit", "bank"), "ppf": ("ppf_accounts", "PPF account", "institution"),
        "loan": ("loans", "loan", "lender"), "insurance": ("insurance_policies", "insurance policy", "insurer"),
        "property": ("properties", "property", "name"), "gold": ("metals", "gold or silver item", "description"),
        "holding": ("holdings", "holding", "name"), "account": ("accounts", "account", "institution"),
        "transaction": ("transactions", "transaction", "description"),
    ]

    static let deleteRecord = AgentTool(
        name: "delete_record",
        description: "Delete one record. It is always held: the app asks Harsh with Yes and No buttons, and it is deleted only when he presses Yes. kind gold is a gold or silver piece (its id); a gold fund or bond is a holding (its holding_id). Deleting an account also deletes its transactions and balances; a property its owners and papers; a holding its transactions. Undo brings them back. A watchlist item is removed with change_watchlist.",
        inputSchema: ToolSchema.object([
            "kind": ToolSchema.choice(deletable.keys.sorted(), "What kind of record."),
            "id": ToolSchema.integer("The record's id from a find tool."),
            "reason": reasonField,
        ], required: ["kind", "id", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        guard let kind = try input.choice("kind", deletable.keys.sorted()), let place = deletable[kind] else {
            throw ToolError.badInput("kind is needed: \(deletable.keys.sorted().joined(separator: ", ")).")
        }
        let (id, named) = try await existing(input, table: place.table, column: place.column, ctx: ctx)
        let why = try reason(input)
        if place.table == "accounts",
           try await ctx.store.db.scalarInt("select count(*)::int from holdings where account_id = $1", [.int(id)]) ?? 0 > 0 {
            throw ToolError.badInput("This account still has holdings in it. They need deleting or moving to another account first.")
        }
        let what = try await describe(kind, id: id, ctx: ctx) ?? (named.isEmpty ? "this \(place.words)" : "the \(place.words) \"\(named.prefix(80))\"")
        if let ask = try await hold("delete_record", input, ctx, question: "Delete \(what)?") { return ask }
        // Labelled with the same words as the question, so History, recent changes and an undo tell alike records apart.
        let made = try await change(ctx, "Delete \(what)", reason: why, table: place.table) { tx in
            try await Store.removeRows(place.table, id: id, in: tx)
            return nil
        }
        return done(made, "Deleted \(what).")
    }

    // MARK: 4. Undo one of the assistant's changes

    static let undoChange = AgentTool(
        name: "undo_change",
        description: "Undo one of your own earlier changes, by its change_id (from the change's answer or recent_changes). Held like a delete, since an undo can remove records: the app asks Harsh with Yes and No buttons. Harsh can undo any change himself in History.",
        inputSchema: ToolSchema.object(["change_id": ToolSchema.integer("The change to undo."), "reason": reasonField],
                                       required: ["change_id", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        let (id, source) = try await existing(input, key: "change_id", table: "batches", column: "source", ctx: ctx)
        let why = try reason(input)
        guard source == "assistant" else {
            throw ToolError.badInput("Only your own changes can be undone here. Harsh can undo any change in History.")
        }
        let label = try await ctx.store.db.scalarText("select label from batches where id = $1", [.int(id)]) ?? "the change"
        let when = try await ctx.store.db.scalarText("""
        select to_char(at at time zone 'Asia/Kolkata', 'DD Mon YYYY "at" HH12:MI AM') from batches where id = $1
        """, [.int(id)])
        if let ask = try await hold("undo_change", input, ctx, question: "Undo \"\(label)\"\(when.map { ", the change made on \($0)" } ?? "")?") { return ask }
        do {
            // The undo is its own batch, saved with the reason in one go, and linked to the chat like any change.
            let (_, undo) = try await ctx.store.undo(batch: id, assistantReason: why, held: ctx.releasing)
            ctx.changes.add(undo)
            return ["changed": true, "undone": .int(id), "change_id": .int(undo)]
        } catch let e as Store.UndoError {
            throw ToolError.badInput(e.localizedDescription)
        }
    }
}
