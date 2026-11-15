import Foundation

/// The assistant's tools that change records (the AI agent build plan, section 2, step 3, first part): the watchlist,
/// settling a "not sure" item, deleting a record, and undoing one of its own changes.
///
/// Every change is one batch in the app's change history, marked as the assistant's, with the reason it gave, so History
/// shows it and the usual Undo works. A change can carry "not sure", which puts a card in "Needs you". A delete waits
/// for Harsh's yes: the first request is held, and the same request goes through only after a message from him has come
/// since (Harsh, 2026-11-15: deletes, and changes to more than 10 records at once, are asked about in the chat first).
public enum ChangeTools {
    public static let all: [AgentTool] = [changeWatchlist, settleNeedsYou, deleteRecord, undoChange]

    // MARK: Shared steps

    static let reasonField = ToolSchema.text("In a few words, why this change: usually what Harsh asked, in his words.")
    static let notSureField = ToolSchema.text("Only if you are not sure this is right: what you are unsure of. Harsh then gets a card to check it.")
    static let confirmedField: JSONValue = ["type": "boolean", "description": "true only when sending the same request again after Harsh said yes to it in his latest message."]

    static func reason(_ input: ToolInput) throws -> String {
        guard let r = try input.string("reason") else { throw ToolError.badInput("reason is needed: say in a few words why, usually what Harsh asked.") }
        return String(r.prefix(500))
    }

    /// Runs one change as its own batch in the change history, marked as the assistant's, with its reason, and a "not
    /// sure" card when the assistant wasn't sure. The body returns the record it changed, if one remains.
    static func change(_ ctx: AgentContext, _ label: String, reason: String, notSure: String? = nil, table: String,
                       _ body: (Tx) async throws -> Int?) async throws -> Int {
        let (_, batch) = try await ctx.store.db.batch(label, source: "assistant") { tx -> Void in
            let record = try await body(tx)
            try await tx.execute("insert into assistant_changes(batch_id, reason) values (current_setting('tsp.batch')::bigint, $1)", [.text(reason)])
            if let notSure {
                _ = try await tx.insert("review_items", ["entity_table": .string(table), "entity_id": .from(record),
                                                          "message": .string("Check this: \(label). The assistant wasn't sure: \(notSure)")])
            }
        }
        ctx.changes.add(batch)
        return batch
    }

    /// The id of a record that must exist.
    static func existing(_ input: ToolInput, key: String = "id", table: String, ctx: AgentContext) async throws -> Int {
        guard let id = try input.number(key).map({ _ in try input.int(key, default: 0, range: 1...Int(Int32.max)) }) else {
            throw ToolError.badInput("\(key) is needed: the record's id from a find tool.")
        }
        let found = try await ctx.store.db.scalarInt("select count(*)::int from \(table) where id = $1", [.int(id)]) ?? 0
        guard found == 1 else { throw ToolError.badInput("There is no record with id \(id) there. Look it up again with a find tool.") }
        return id
    }

    /// A delete waits for Harsh's yes. Not confirmed: nothing changes, and the answer says what to ask him. Confirmed: it
    /// goes through only if this same request was held earlier and a message from Harsh has come since; otherwise it is
    /// refused, so nothing in a tool answer or a record can confirm a delete on his behalf.
    static func held(_ name: String, _ input: ToolInput, _ ctx: AgentContext, ask: String) throws -> JSONValue? {
        let request = input.raw.filter { $0.key != "confirmed" }
        guard try input.bool("confirmed") == true else {
            return ["held": true, "changed": false, "ask_harsh": .string("\(ask) Nothing changes until he says yes in his next message.")]
        }
        guard heldThenAnswered(name, request, in: ctx.transcript) else {
            throw ToolError.badInput("Harsh hasn't said yes to this yet. Ask him in your answer, and send the same request with confirmed true only after his next message says yes.")
        }
        return nil
    }

    /// Whether this request was held earlier in the chat and a message from Harsh (a user message with words, not tool
    /// results or a note from the app) came after it.
    static func heldThenAnswered(_ name: String, _ request: [String: JSONValue], in transcript: [ChatMessage]) -> Bool {
        var heldIds = Set<String>()
        var asked = false
        for m in transcript {
            if m.role == "assistant" {
                for use in m.toolUses where use["name"]?.string == name && use["input"]?["confirmed"]?.bool != true {
                    if (use["input"]?.object ?? [:]).filter({ $0.key != "confirmed" }) == request, let id = use["id"]?.string { heldIds.insert(id) }
                }
            } else if m.role == "user" {
                if asked, m.content.contains(where: { $0["type"]?.string == "text" }) { return true }
                for block in m.content where block["type"]?.string == "tool_result" && block["is_error"] == nil {
                    if let id = block["tool_use_id"]?.string, heldIds.contains(id), block["content"]?.string?.contains("\"held\":true") == true {
                        asked = true
                    }
                }
            }
        }
        return false
    }

    static func done(_ batch: Int, _ what: String) -> JSONValue {
        ["changed": true, "change_id": .int(batch), "what": .string(what), "note": "Harsh sees this change with an Undo button."]
    }

    // MARK: 1. Watchlist

    static let changeWatchlist = AgentTool(
        name: "change_watchlist",
        description: "Add, edit or remove an item on the watchlist: a share, fund, gold or a property area the family is thinking of buying. Removing waits for Harsh's yes. A property area is only a locality and a city, never a house or plot number.",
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
            "reason": reasonField, "not_sure": notSureField, "confirmed": confirmedField,
        ], required: ["action", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        guard let action = try input.choice("action", ["add", "edit", "remove"]) else { throw ToolError.badInput("action is needed: add, edit or remove.") }
        let why = try reason(input)
        let notSure = try input.string("not_sure")
        switch action {
        case "add":
            guard let name = try input.string("name") else { throw ToolError.badInput("name is needed to add an item.") }
            var values = try await watchValues(input, ctx)
            values["name"] = .string(name)
            if values["kind"] == nil { throw ToolError.badInput("kind is needed to add an item: \(WatchItem.kinds.map(\.key).joined(separator: ", ")).") }
            let batch = try await change(ctx, "Add to watchlist: \(name)", reason: why, notSure: notSure, table: "watchlist") { tx in
                try await tx.insert("watchlist", values)
            }
            return done(batch, "Added \(name) to the watchlist.")
        case "edit":
            let id = try await existing(input, table: "watchlist", ctx: ctx)
            var values = try await watchValues(input, ctx)
            if let name = try input.string("name") { values["name"] = .string(name) }
            guard !values.isEmpty else { throw ToolError.badInput("Nothing to change: give at least one field.") }
            let name = try await ctx.store.db.scalarText("select name from watchlist where id = $1", [.int(id)]) ?? "item"
            let batch = try await change(ctx, "Edit watchlist: \(name)", reason: why, notSure: notSure, table: "watchlist") { tx in
                try await tx.update("watchlist", id: id, values)
                return id
            }
            return done(batch, "Changed \(name) on the watchlist.")
        default:
            let id = try await existing(input, table: "watchlist", ctx: ctx)
            let name = try await ctx.store.db.scalarText("select name from watchlist where id = $1", [.int(id)]) ?? "item"
            if let ask = try held("change_watchlist", input, ctx, ask: "Ask Harsh whether to remove \(name) from the watchlist.") { return ask }
            let batch = try await change(ctx, "Remove from watchlist: \(name)", reason: why, table: "watchlist") { tx in
                try await Store.removeRows("watchlist", id: id, in: tx)
                return nil
            }
            return done(batch, "Removed \(name) from the watchlist.")
        }
    }

    /// The watchlist fields given, checked, as the table's columns.
    static func watchValues(_ input: ToolInput, _ ctx: AgentContext) async throws -> [String: JSONValue] {
        var values: [String: JSONValue] = [:]
        if let kind = try input.choice("kind", WatchItem.kinds.map(\.key)) { values["kind"] = .string(kind) }
        for (key, column) in [("code", "code"), ("locality", "locality"), ("city", "city"), ("why", "note")] {
            if let v = try input.string(key) { values[column] = .string(String(v.prefix(300))) }
        }
        if input.raw["person"] != nil { values["person_id"] = .from(try await ReadTools.person(input, ctx)?.id) }
        if let price = try input.number("buy_at") {
            guard price > 0 else { throw ToolError.badInput("buy_at must be more than 0.") }
            values["target_price"] = .number(price)
        }
        if let day = try input.date("bought_on") { values["bought_on"] = .string(day) }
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
        let id = try await existing(input, key: "review_id", table: "review_items", ctx: ctx)
        guard let outcome = try input.choice("outcome", ["ok", "fixed", "dismissed"]) else { throw ToolError.badInput("outcome is needed: ok, fixed or dismissed.") }
        let why = try reason(input)
        let open = try await ctx.store.db.scalarText("select message from review_items where id = $1 and status = 'open'", [.int(id)])
        guard let message = open else { throw ToolError.badInput("That item is already settled.") }
        let batch = try await change(ctx, "Settled: \(message.prefix(80))", reason: why, table: "review_items") { tx in
            try await tx.update("review_items", id: id, ["status": .string(outcome)])
            return id
        }
        return done(batch, "Settled the item as \(outcome).")
    }

    // MARK: 3. Delete a record

    /// What the assistant may delete, by kind: the records the change history covers, but never people, uploaded
    /// papers or files. The column names the record when asking Harsh.
    static let deletable: [String: (table: String, words: String, column: String)] = [
        "deposit": ("fixed_deposits", "fixed deposit", "bank"), "ppf": ("ppf_accounts", "PPF account", "institution"),
        "loan": ("loans", "loan", "lender"), "insurance": ("insurance_policies", "insurance policy", "insurer"),
        "property": ("properties", "property", "name"), "gold": ("metals", "gold or silver item", "description"),
        "holding": ("holdings", "holding", "name"), "account": ("accounts", "account", "institution"),
        "transaction": ("transactions", "transaction", "description"), "watchlist": ("watchlist", "watchlist item", "name"),
    ]

    static let deleteRecord = AgentTool(
        name: "delete_record",
        description: "Delete one record. Always held for Harsh's yes first: send it, ask him, and send the same request with confirmed true only after his next message says yes. Deleting an account also deletes its transactions and balances; a property its owners and papers; a holding its transactions. Undo brings them back.",
        inputSchema: ToolSchema.object([
            "kind": ToolSchema.choice(deletable.keys.sorted(), "What kind of record."),
            "id": ToolSchema.integer("The record's id from a find tool."),
            "reason": reasonField, "confirmed": confirmedField,
        ], required: ["kind", "id", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        guard let kind = try input.choice("kind", deletable.keys.sorted()), let place = deletable[kind] else {
            throw ToolError.badInput("kind is needed: \(deletable.keys.sorted().joined(separator: ", ")).")
        }
        let id = try await existing(input, table: place.table, ctx: ctx)
        let why = try reason(input)
        let named = try await ctx.store.db.scalarText("select \(place.column)::text from \(place.table) where id = $1", [.int(id)]) ?? ""
        let what = named.isEmpty ? "this \(place.words)" : "the \(place.words) \"\(named.prefix(80))\""
        if let ask = try held("delete_record", input, ctx, ask: "Ask Harsh whether to delete \(what).") { return ask }
        let batch = try await change(ctx, "Delete \(place.words): \(named.prefix(60))", reason: why, table: place.table) { tx in
            try await Store.removeRows(place.table, id: id, in: tx)
            return nil
        }
        return done(batch, "Deleted \(what).")
    }

    // MARK: 4. Undo one of the assistant's changes

    static let undoChange = AgentTool(
        name: "undo_change",
        description: "Undo one of your own earlier changes, by its change_id (from the change's answer or recent_changes). Harsh can undo any change himself in History.",
        inputSchema: ToolSchema.object(["change_id": ToolSchema.integer("The change to undo."), "reason": reasonField],
                                       required: ["change_id", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        let id = try await existing(input, key: "change_id", table: "batches", ctx: ctx)
        let why = try reason(input)
        guard try await ctx.store.db.scalarText("select source from batches where id = $1", [.int(id)]) == "assistant" else {
            throw ToolError.badInput("Only your own changes can be undone here. Harsh can undo any change in History.")
        }
        do {
            _ = try await ctx.store.undo(batch: id)
        } catch let e as Store.UndoError {
            throw ToolError.badInput(e.localizedDescription)
        }
        // The undo is its own batch; it gets the reason and the link to the chat too.
        if let undo = try await ctx.store.db.scalarInt("select max(id)::int from batches where undo_of = $1", [.int(id)]) {
            try await ctx.store.db.execute("insert into assistant_changes(batch_id, reason) values ($1, $2)", [.int(undo), .text(why)])
            ctx.changes.add(undo)
        }
        return ["changed": true, "undone": .int(id)]
    }
}
