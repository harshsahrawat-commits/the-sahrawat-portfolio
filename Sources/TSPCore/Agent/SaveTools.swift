import Foundation

/// The assistant's tools that add and edit records (the AI agent build plan, section 2, step 3, second part): deposits,
/// holdings, accounts and balances, loans and policies, properties, and spend categories. Each change goes through
/// `ChangeTools.change`, so it is one batch in the change history with its reason, can carry "not sure", and has Undo.
/// Once 10 records have been changed for one question, by any tool, the next change waits for Harsh's yes (Harsh,
/// 2026-11-15 and 2026-11-16; `ChangeTools.pastLimit`).
public enum SaveTools {
    public static let all: [AgentTool] = [saveDeposit, saveHolding, saveAccountOrBalance, saveLoanOrPolicy, saveProperty, setCategory]

    /// More records than this in one change wait for Harsh's yes.
    static let manyAtOnce = 10

    /// Past any real amount or count (10 lakh crore). A bigger number is a mistake, refused before it is saved.
    static let tooBig = 1e13

    // MARK: Fields

    /// One field the assistant may fill: the tool's word for it, the table's column, what it takes, and its meaning.
    struct Field: Sendable {
        enum Kind: Sendable { case text, money, number, rate, date, choice([String]), bool, person, day, property }
        let key: String
        let column: String
        let kind: Kind
        let about: String

        init(_ key: String, _ column: String? = nil, _ kind: Kind = .text, _ about: String) {
            self.key = key
            self.column = column ?? key
            self.kind = kind
            self.about = about
        }

        var schema: JSONValue {
            switch kind {
            case .text, .date, .person: return ToolSchema.text(about)
            case .money, .number, .rate: return ToolSchema.number(about)
            case .day, .property: return ToolSchema.integer(about)
            case .bool: return ["type": "boolean", "description": .string(about)]
            case .choice(let values): return ToolSchema.choice(values, about)
            }
        }
    }

    /// A kind of record the assistant may add or edit.
    struct Form: Sendable {
        let table: String
        let words: String
        let nameColumn: String
        let fields: [Field]
        /// Fields needed to add one.
        let needed: [String]
    }

    /// The checked values of the fields given, as the table's columns. Adding needs the form's needed fields.
    static func values(_ form: Form, _ input: ToolInput, _ ctx: AgentContext, adding: Bool) async throws -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for f in form.fields where input.raw[f.key] != nil {
            // Editing: an empty value clears the field (a tenant who left, a loan's property link), except a needed one.
            let blank = input.raw[f.key] == .null || input.raw[f.key]?.string?.trimmingCharacters(in: .whitespaces).isEmpty == true
            if blank {
                guard !adding else { continue }
                guard !form.needed.contains(f.key), !Self.alwaysKept.contains(f.key) else {
                    throw ToolError.badInput("\(f.key) can't be emptied: a \(form.words) needs it.")
                }
                out[f.column] = .null
                continue
            }
            switch f.kind {
            case .text:
                if let v = try input.string(f.key) { out[f.column] = .string(String(v.prefix(300))) }
            case .money, .number:
                guard let v = try input.number(f.key), v >= 0 else { throw ToolError.badInput("\(f.key) must be 0 or more.") }
                guard v < tooBig else { throw ToolError.badInput("\(f.key) is far too large to be right.") }
                out[f.column] = .number(v)
            case .rate:
                guard let v = try input.number(f.key), v >= 0, v <= 100 else { throw ToolError.badInput("\(f.key) must be a rate from 0 to 100 (% a year).") }
                out[f.column] = .number(v)
            case .date:
                if let v = try input.date(f.key) { out[f.column] = .string(v) }
            case .choice(let allowed):
                if let v = try input.choice(f.key, allowed) { out[f.column] = .string(v) }
            case .bool:
                if let v = try input.bool(f.key) { out[f.column] = .bool(v) }
            case .person:
                out[f.column] = .from(try await ReadTools.person(input, ctx)?.id)
            case .day:
                out[f.column] = .number(Double(try input.int(f.key, default: 1, range: 1...28)))
            case .property:
                _ = try await ChangeTools.existing(input, key: f.key, table: "properties", ctx: ctx)
                out[f.column] = .number(Double(try input.int(f.key, default: 1, range: 1...Int(Int32.max))))
            }
        }
        if adding {
            let missing = form.needed.filter { key in out[form.fields.first { $0.key == key }?.column ?? key] == nil }
            guard missing.isEmpty else { throw ToolError.badInput("To add a \(form.words), give \(missing.joined(separator: ", ")).") }
        }
        return out
    }

    /// Fields that always have a value: a kind, the closed switch, the currency and the units.
    static let alwaysKept: Set<String> = ["kind", "closed", "currency", "units"]

    static let person = Field("person", "person_id", .person, "Whose it is: a person's label or name. Leave out for the family.")
    static let note = Field("note", "note", .text, "A short note.")
    static let number = Field("number", "number", .text, "The number printed on it, if Harsh gives it.")

    static let deposit = Form(table: "fixed_deposits", words: "fixed deposit", nameColumn: "bank", fields: [
        Field("bank", "bank", .text, "The bank."),
        Field("put_in", "principal", .money, "The amount put in, in rupees."),
        Field("rate", "rate", .rate, "Interest rate, % a year, 0 to 100."),
        Field("start", "start_date", .date, "Start date, YYYY-MM-DD."),
        Field("maturity", "maturity_date", .date, "Maturity date, YYYY-MM-DD."),
        Field("at_maturity", "maturity_amount", .money, "The amount at maturity, in rupees."),
        Field("interest_paid", "payout", .choice(["cumulative", "monthly", "quarterly", "yearly"]), "When interest is paid out."),
        Field("closed", "closed", .bool, "true once it is paid out or renewed (a renewal is a new deposit)."),
        number, person, note,
    ], needed: ["bank", "put_in"])

    static let holding = Form(table: "holdings", words: "holding", nameColumn: "name", fields: [
        Field("name", "name", .text, "Its name."),
        Field("kind", "kind", .choice(["stock_in", "stock_us", "mutual_fund", "etf", "gold_bond", "bond", "other"]), "What it is."),
        Field("symbol", "symbol", .text, "Ticker, such as RELIANCE or AAPL."),
        Field("isin", "isin", .text, "ISIN, 12 letters and digits."),
        Field("units", "units", .number, "Units held."),
        Field("avg_price", "avg_cost", .money, "Average price paid per unit."),
        Field("total_paid", "invested", .money, "Total paid."),
        Field("currency", "currency", .choice(["INR", "USD"]), "INR, or USD for a US share."),
        Field("plan", "plan", .choice(["direct", "regular"]), "For a fund: direct or regular."),
        Field("metal", "metal", .choice(["gold", "silver"]), "For a gold or silver fund."),
        Field("units_as_of", "as_of", .date, "The date the units are counted on, YYYY-MM-DD."),
        person, note,
    ], needed: ["name", "kind", "units"])

    static let account = Form(table: "accounts", words: "account", nameColumn: "institution", fields: [
        Field("bank", "institution", .text, "The bank, or where the cash is."),
        Field("kind", "kind", .choice(["bank", "cash", "wallet"]), "A bank account, cash at home, or a wallet."),
        Field("name", "name", .text, "A short name, such as Savings."),
        number, person, note,
    ], needed: ["bank", "kind"])

    static let loan = Form(table: "loans", words: "loan", nameColumn: "lender", fields: [
        Field("lender", "lender", .text, "Who lent it."),
        Field("kind", "kind", .choice(["home", "car", "personal", "education", "gold", "card", "other"]), "What kind of loan."),
        Field("still_owed", "outstanding", .money, "What is still to pay, in rupees."),
        Field("as_of", "as_of", .date, "The date that is still owed on, YYYY-MM-DD."),
        Field("borrowed", "principal", .money, "What was borrowed."),
        Field("rate", "rate", .rate, "Interest rate, % a year, 0 to 100."),
        Field("emi", "emi", .money, "The monthly payment."),
        Field("emi_day", "emi_day", .day, "Day of the month it is paid, 1 to 28."),
        Field("start", "start_date", .date, "When it started, YYYY-MM-DD."),
        Field("ends", "end_date", .date, "When it ends, YYYY-MM-DD."),
        Field("property_id", "property_id", .property, "The property it is for, by its id from find_records."),
        number, person, note,
    ], needed: ["lender", "kind", "still_owed"])

    static let policy = Form(table: "insurance_policies", words: "insurance policy", nameColumn: "insurer", fields: [
        Field("insurer", "insurer", .text, "The insurer."),
        Field("kind", "kind", .choice(["life", "term", "health", "vehicle", "home", "other"]), "What it covers."),
        Field("plan", "name", .text, "The plan's name."),
        Field("cover", "sum_assured", .money, "The cover, in rupees."),
        Field("premium", "premium", .money, "The premium, in rupees."),
        Field("how_often", "frequency", .choice(["yearly", "half_yearly", "quarterly", "monthly", "single"]), "How often the premium is paid."),
        Field("next_due", "next_due", .date, "When the next premium is due, YYYY-MM-DD."),
        Field("ends", "end_date", .date, "When it ends, YYYY-MM-DD."),
        Field("cash_value", "fund_value", .money, "Cash value now, only for plans that build savings."),
        number, Field("person", "person_id", .person, "Who is covered: a person's label or name."), note,
    ], needed: ["insurer", "kind"])

    static let property = Form(table: "properties", words: "property", nameColumn: "name", fields: [
        Field("name", "name", .text, "A short name, such as Flat in Kochi."),
        Field("kind", "kind", .choice(["house", "flat", "land", "plot", "shop", "other"]), "What it is."),
        Field("city", "city", .text, "The city."),
        Field("address", "address", .text, "The address, if Harsh gives it."),
        Field("area", "area", .number, "Its area."),
        Field("area_unit", "area_unit", .choice(["sqft", "sqm", "acre", "gaj", "bigha"]), "The unit of the area."),
        Field("bought_on", "bought_on", .date, "When it was bought, YYYY-MM-DD."),
        Field("paid", "cost", .money, "What was paid, in rupees."),
        Field("worth", "value", .money, "What it is worth now, in rupees."),
        Field("worth_on", "value_date", .date, "The date of that worth, YYYY-MM-DD."),
        Field("rent_a_month", "rent_monthly", .money, "Rent a month, in rupees."),
        Field("tenant", "tenant", .text, "The tenant."),
        Field("property_tax_a_year", "property_tax_yearly", .money, "Property tax a year, in rupees."),
        Field("tax_due", "tax_due", .date, "When the tax is due, YYYY-MM-DD."),
        note,
    ], needed: ["name", "kind"])

    // MARK: The shared add-or-edit tool

    static func schema(_ forms: [Form], extra: [String: JSONValue] = [:], required: [String] = ["action", "reason"]) -> JSONValue {
        var props: [String: JSONValue] = [
            "action": ToolSchema.choice(["add", "edit"], "Add a new one, or edit one by its id."),
            "id": ToolSchema.integer("For edit: the record's id from a find tool."),
            "reason": ChangeTools.reasonField, "not_sure": ChangeTools.notSureField,
        ]
        for f in forms.flatMap(\.fields) where props[f.key] == nil { props[f.key] = f.schema }
        for (k, v) in extra { props[k] = v }
        return ToolSchema.object(props, required: required)
    }

    /// Adds or edits one record of a form. Fields that belong to another form are refused rather than dropped.
    /// `adding` is how many records an add writes (a property with its owner is two).
    static func addOrEdit(_ tool: String, _ form: Form, _ input: ToolInput, _ ctx: AgentContext, others: Set<String> = [], alsoAllowed: Set<String> = [],
                          adding: Int = 1, afterAdding: ((Tx, Int) async throws -> Void)? = nil) async throws -> JSONValue {
        let mine = Set(form.fields.map(\.key))
        if let stray = others.subtracting(mine).sorted().first(where: { input.raw[$0] != nil && input.raw[$0] != .null }) {
            throw ToolError.badInput("\(stray) isn't a field of a \(form.words).")
        }
        // Nothing Claude sends is dropped without a word: a key the form doesn't know is refused, so a misnamed field
        // never reads as changed.
        let known = mine.union(["action", "id", "reason", "not_sure"]).union(others).union(alsoAllowed)
        if let unknown = input.raw.keys.sorted().first(where: { !known.contains($0) }) {
            throw ToolError.badInput("\(unknown) isn't a field of a \(form.words). The fields are: \(form.fields.map(\.key).joined(separator: ", ")).")
        }
        guard let action = try input.choice("action", ["add", "edit"]) else { throw ToolError.badInput("action is needed: add or edit.") }
        let why = try ChangeTools.reason(input)
        let notSure = try input.string("not_sure")
        if action == "add" {
            var values = try await values(form, input, ctx, adding: true)
            // A US share is in dollars unless said otherwise, as statement reading saves it.
            if form.table == "holdings", values["kind"] == "stock_us", values["currency"] == nil { values["currency"] = "USD" }
            let name = values[form.nameColumn]?.string ?? form.words
            if let ask = try await ChangeTools.pastLimit(tool, input, ctx, records: adding, what: {
                "Add the \(form.words) \"\(name.prefix(60))\" (\(try await changeWords(form, values, ctx, editing: false)))"
            }) { return ask }
            let made = try await ChangeTools.change(ctx, "Add \(form.words): \(name)", reason: why, notSure: notSure, table: form.table,
                                                    records: adding) { tx in
                let id = try await tx.insert(form.table, values)
                try await afterAdding?(tx, id)
                return id
            }
            return ChangeTools.done(made, "Added the \(form.words) \(name).")
        }
        let (id, name) = try await ChangeTools.existing(input, table: form.table, column: form.nameColumn, ctx: ctx)
        let values = try await values(form, input, ctx, adding: false)
        guard !values.isEmpty else { throw ToolError.badInput("Nothing to change: give at least one field.") }
        if let ask = try await ChangeTools.pastLimit(tool, input, ctx, what: {
            let kind = ChangeTools.deletable.first { $0.value.table == form.table }?.key ?? ""
            let which = try await ChangeTools.describe(kind, id: id, ctx: ctx) ?? "the \(form.words) \"\(name.prefix(60))\""
            return "Change \(which): \(try await changeWords(form, values, ctx, editing: true, id: id))"
        }) { return ask }
        let made = try await ChangeTools.change(ctx, "Edit \(form.words): \(name)", reason: why, notSure: notSure, table: form.table) { tx in
            try await tx.update(form.table, id: id, values)
            return id
        }
        return ChangeTools.done(made, "Changed the \(form.words) \(name).")
    }

    static func tool(_ name: String, _ description: String, _ form: Form) -> AgentTool {
        AgentTool(name: name, description: description, inputSchema: schema([form]), changes: true) { input, ctx in
            try await addOrEdit(name, form, input, ctx)
        }
    }

    /// What a change sets, in plain words for the app's question, so Harsh's Yes approves what he can see: "put in
    /// ₹1,000, rate 7%", or for an edit "rate to 7%". At most six fields, then "and more".
    static func changeWords(_ form: Form, _ values: [String: JSONValue], _ ctx: AgentContext, editing: Bool, id: Int? = nil) async throws -> String {
        let names = try await ReadTools.names(ctx)
        // A US share's money is in dollars: the one given, or the one the holding already has.
        var dollars = values["currency"]?.string == "USD"
        if form.table == "holdings", values["currency"] == nil, let id {
            dollars = try await ctx.store.db.scalarText("select currency from holdings where id = $1", [.int(id)]) == "USD"
        }
        // Up to four decimals with no trailing zeros, never turned into a whole number.
        func plain(_ v: Double) -> String {
            var t = String(format: "%.4f", v)
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
            return t
        }
        var parts: [String] = []
        // An add's name is already in the question.
        for f in form.fields where editing || f.column != form.nameColumn {
            guard let v = values[f.column] else { continue }
            let label = fieldWords[f.key] ?? f.key.replacingOccurrences(of: "_", with: " ")
            let to = editing ? " to" : ""
            switch f.kind {
            case _ where v == .null:
                if case .person = f.kind { parts.append("for the family") } else { parts.append("\(label) cleared") }
            case .person:
                parts.append("for \(v.double.flatMap { names[Int($0)] } ?? "the family")")
            case .bool:
                parts.append(f.key == "closed" ? (v == .bool(true) ? "marked closed" : "marked open") : "\(label)\(to) \(v == .bool(true) ? "yes" : "no")")
            case .choice:
                let word = choiceWords(form, f.key, v.string ?? "")
                // A kind or a currency reads best on its own: "home loan", "in US dollars".
                // Other choices read as the new state: "interest paid at the end", "premium paid every six months".
                parts.append(f.key == "kind" ? word : f.key == "currency" ? "in \(word)" : "\(label) \(word)")
            case .money:
                let figure = v.double.map { dollars ? Money.dollars($0) : Money.full($0, paise: $0 != $0.rounded()) } ?? "?"
                parts.append("\(label)\(to) \(figure)")
            case .rate: parts.append("\(label)\(to) \(v.double.map { "\(plain($0))%" } ?? "?")")
            case .number: parts.append("\(label)\(to) \(v.double.map(plain) ?? "?")")
            case .day: parts.append("\(label)\(to) day \(v.double.map(plain) ?? "?") of the month")
            case .date: parts.append("\(label)\(to) \(v.string.map(Dates.long) ?? "?")")
            case .property:
                var words = "a property"
                if let n = v.double, let d = try await ChangeTools.describe("property", id: Int(n), ctx: ctx) { words = d }
                parts.append("\(label)\(to) \(words)")
            case .text: parts.append("\(label)\(to) \"\((v.string ?? "").prefix(40))\"")
            }
        }
        if parts.count > 6 { parts = Array(parts.prefix(6)) + ["and more"] }
        return parts.isEmpty ? "no details" : parts.joined(separator: ", ")
    }

    /// Plain words for a field in the app's questions, where its key doesn't read well on its own.
    static let fieldWords = [
        "put_in": "put in", "at_maturity": "at maturity", "interest_paid": "interest paid", "start": "starts", "maturity": "matures",
        "avg_price": "average price", "total_paid": "total paid", "units_as_of": "units counted on", "isin": "ISIN",
        "still_owed": "still owed", "as_of": "owed as of", "emi": "monthly payment", "emi_day": "paid on", "property_id": "for",
        "cover": "cover", "how_often": "premium paid", "next_due": "next premium due", "cash_value": "cash value",
        "area_unit": "area in", "bought_on": "bought on", "worth_on": "worth as of", "rent_a_month": "rent a month",
        "property_tax_a_year": "property tax a year", "tax_due": "tax due",
    ]

    /// Plain words for a choice the app stores as a key ("stock_us", "half_yearly"), in the form it belongs to.
    static func choiceWords(_ form: Form, _ key: String, _ value: String) -> String {
        let words: [String: String]
        switch (form.table, key) {
        case ("loans", "kind"): words = ChangeTools.loanWords
        case ("insurance_policies", "kind"): words = ChangeTools.policyWords
        case ("accounts", "kind"): words = ChangeTools.accountWords
        case ("holdings", "kind"): words = ["stock_in": "Indian share", "stock_us": "US share", "mutual_fund": "mutual fund", "etf": "ETF",
                                            "gold_bond": "gold bond", "bond": "bond", "other": "other holding"]
        case ("properties", "kind"): words = ["other": "other property"]
        case (_, "currency"): words = ["INR": "rupees", "USD": "US dollars"]
        case (_, "interest_paid"): words = ["cumulative": "at the end", "monthly": "monthly", "quarterly": "every three months", "yearly": "yearly"]
        case (_, "how_often"): words = ["yearly": "yearly", "half_yearly": "every six months", "quarterly": "every three months",
                                         "monthly": "monthly", "single": "once"]
        case (_, "area_unit"): words = ["sqft": "square feet", "sqm": "square metres", "acre": "acres", "gaj": "gaj", "bigha": "bigha"]
        default: words = [:]
        }
        return words[value] ?? value.replacingOccurrences(of: "_", with: " ")
    }

    // MARK: The tools

    static let saveDeposit = tool("save_deposit", "Add a fixed deposit, or edit one: its details, or mark it closed once paid out or renewed (record a renewal as a new deposit too).", deposit)

    static let saveHolding = tool("save_holding", "Add a share, fund, ETF, bond or gold fund the family holds, or edit one, such as its units or what was paid.", holding)

    static let saveLoanOrPolicy = AgentTool(
        name: "save_loan_or_policy",
        description: "Add or edit a loan, or an insurance policy. Say which with what: loan or policy, and give only that one's fields.",
        inputSchema: schema([loan, policy], extra: [
            "what": ToolSchema.choice(["loan", "policy"], "A loan or an insurance policy."),
            "kind": ToolSchema.choice(["home", "car", "personal", "education", "gold", "card", "life", "term", "health", "vehicle", "other"],
                                      "A loan: home, car, personal, education, gold, card or other. A policy: life, term, health, vehicle, home or other."),
            "person": ToolSchema.text("Whose loan it is, or who the policy covers: a person's label or name."),
        ], required: ["what", "action", "reason"]),
        changes: true
    ) { input, ctx in
        guard let what = try input.choice("what", ["loan", "policy"]) else { throw ToolError.badInput("what is needed: loan or policy.") }
        let all = Set((loan.fields + policy.fields).map(\.key))
        return try await addOrEdit("save_loan_or_policy", what == "loan" ? loan : policy, input, ctx, others: all, alsoAllowed: ["what"])
    }

    static let saveProperty = AgentTool(
        name: "save_property",
        description: "Add a property, or edit one's details. When adding, owner gives it to one person in full; shared owners are set on the Properties page.",
        inputSchema: schema([property], extra: ["owner": ToolSchema.text("For add: the one person who owns it, by label or name.")]),
        changes: true
    ) { input, ctx in
        guard let given = input.raw["owner"], given != .null else { return try await addOrEdit("save_property", property, input, ctx, others: ["owner"]) }
        guard try input.choice("action", ["add", "edit"]) == "add" else {
            throw ToolError.badInput("owner can only be given when adding. Shared owners are set on the Properties page.")
        }
        guard let owner = try await ReadTools.person(ToolInput(["person": given]), ctx)?.id else {
            throw ToolError.badInput("owner must be one person in the family.")
        }
        // The property and its owner go in as one change.
        return try await addOrEdit("save_property", property, input, ctx, alsoAllowed: ["owner"], adding: 2) { tx, id in
            _ = try await tx.insert("property_owners", ["property_id": .number(Double(id)), "person_id": .number(Double(owner)), "share": 100])
        }
    }

    static let saveAccountOrBalance = AgentTool(
        name: "save_account_or_balance",
        description: "Add or edit a bank account, cash at home or a wallet; or record an account's balance on a date (it replaces a balance already on that date).",
        inputSchema: schema([account], extra: [
            "action": ToolSchema.choice(["add", "edit", "record_balance"], "Add or edit an account, or record a balance."),
            "account_id": ToolSchema.integer("For record_balance: the account's id from find_records kind accounts."),
            "balance": ToolSchema.number("For record_balance: the balance, in rupees."),
            "on": ToolSchema.text("For record_balance: the date, YYYY-MM-DD."),
        ]),
        changes: true
    ) { input, ctx in
        let action = try input.choice("action", ["add", "edit", "record_balance"])
        // Only bank accounts, cash and wallets are kept by hand. A card, demat, folio or US share account comes from its
        // statements, where its balance means something else (a card's is what is owed), so it isn't changed here.
        func handKept(_ key: String) async throws {
            guard try input.number(key) != nil else { return }
            // Checked in range before it becomes a whole number: a huge one would stop the app.
            let id = try input.int(key, default: 0, range: 1...Int(Int32.max))
            let kind = try await ctx.store.db.scalarText("select kind from accounts where id = $1", [.int(id)])
            if let kind, !["bank", "cash", "wallet"].contains(kind) {
                throw ToolError.badInput("That is a \(ChangeTools.accountWords[kind] ?? kind), kept from its statements; it can't be changed here.")
            }
        }
        guard action == "record_balance" else {
            if action == "edit" { try await handKept("id") }
            return try await addOrEdit("save_account_or_balance", account, input, ctx, others: ["account_id", "balance", "on"])
        }
        try await handKept("account_id")
        if let stray = (account.fields.map(\.key) + ["id"]).first(where: { input.raw[$0] != nil && input.raw[$0] != .null }) {
            throw ToolError.badInput("\(stray) isn't part of recording a balance. Change the account with action edit.")
        }
        let (accountId, bank) = try await ChangeTools.existing(input, key: "account_id", table: "accounts", column: "institution", ctx: ctx)
        guard let balance = try input.number("balance") else { throw ToolError.badInput("balance is needed.") }
        guard abs(balance) < tooBig else { throw ToolError.badInput("balance is far too large to be right.") }
        guard let day = try input.date("on") else { throw ToolError.badInput("on is needed: the date of the balance.") }
        // Read before the limit check, so a change that is held can be carried out when Harsh says yes.
        let why = try ChangeTools.reason(input)
        let notSure = try input.string("not_sure")
        if let ask = try await ChangeTools.pastLimit("save_account_or_balance", input, ctx, what: {
            let which = try await ChangeTools.describe("account", id: accountId, ctx: ctx) ?? "the account at \"\(bank.prefix(60))\""
            return "Record \(Money.full(balance, paise: balance != balance.rounded())) as the balance of \(which) on \(Dates.long(day))"
        }) { return ask }
        let made = try await ChangeTools.change(ctx, "Balance for \(bank) on \(day)", reason: why, notSure: notSure, table: "balances") { tx in
            let existing = try await tx.scalarInt("select id from balances where account_id = $1 and as_of = $2::date", [.int(accountId), .text(day)])
            if let existing {
                try await tx.update("balances", id: existing, ["amount": .number(balance)])
                return existing
            }
            return try await tx.insert("balances", ["account_id": .number(Double(accountId)), "as_of": .string(day), "amount": .number(balance)])
        }
        return ChangeTools.done(made, "Recorded the balance for \(bank) on \(day).")
    }

    // MARK: Spend categories

    static let categories = Set(Categorizer.spendingCategories + Categorizer.incomeCategories + ["Transfer"])

    static let setCategory = AgentTool(
        name: "set_category",
        description: "Fix the category of one or more bank transactions, by their ids from find_transactions. With remember_similar, the app remembers it for that place and changes the similar ones too. Past 10 records changed for one question, counting every tool, it is held: the app asks Harsh with Yes and No buttons.",
        inputSchema: ToolSchema.object([
            "transaction_ids": ["type": "array", "items": ["type": "integer"], "description": "The transactions' ids, at most 50."],
            "category": ToolSchema.choice(categories.sorted(), "The category. Use an income category for money in."),
            "remember_similar": ["type": "boolean", "description": "true to remember it for that place and change the similar transactions too."],
            "reason": ChangeTools.reasonField,
        ], required: ["transaction_ids", "category", "reason"]),
        strict: true, changes: true
    ) { input, ctx in
        guard case .array(let raw)? = input.raw["transaction_ids"], !raw.isEmpty, raw.count <= 50 else {
            throw ToolError.badInput("transaction_ids is needed: 1 to 50 ids from find_transactions.")
        }
        let ids = try raw.map { v -> Int in
            guard case .number(let n) = v, n == n.rounded(), n >= 1, n <= Double(Int32.max) else { throw ToolError.badInput("transaction_ids must be whole numbers.") }
            return Int(n)
        }
        guard let category = try input.choice("category", categories.sorted()) else { throw ToolError.badInput("category is needed.") }
        let remember = try input.bool("remember_similar") ?? false
        let why = try ChangeTools.reason(input)
        // All the transactions in one read (the ids are whole numbers, checked above).
        let unique = Set(ids).sorted()
        let rows = try await ctx.store.db.rows(BankTransaction.self, """
        select t.*, null as institution, null as person_id from transactions t where t.id in (\(unique.map(String.init).joined(separator: ","))) order by t.id
        """)
        if let missing = unique.first(where: { id in !rows.contains { $0.id == id } }) { throw ToolError.badInput("There is no transaction with id \(missing).") }
        for t in rows {
            let fits = category == "Transfer" || category == "Gifts and family"
                || (t.direction == "in" ? Categorizer.incomeCategories : Categorizer.spendingCategories).contains(category)
            guard fits else { throw ToolError.badInput("\(category) is for money \(t.direction == "in" ? "out" : "in"); transaction \(t.id) is money \(t.direction).") }
        }
        // Count every transaction the change would touch, similar ones included, before changing anything. Changes made
        // earlier in the same question count too, so a big change split into small steps is still asked about.
        let counted = try await Engine.categoryTargets(rows, rememberSimilar: remember, in: ctx.store.db).count
        // A remembered place is a record too: one category rule each.
        let rules = remember ? Set(rows.map { Categorizer.merchantKey($0.description) }.filter { !$0.isEmpty }).count : 0
        let done = ctx.tally.records
        var allowed = manyAtOnce - done
        // Carrying out a Yes always goes by the count its question named: the question may have been asked because of
        // changes made earlier in that question, which a Yes, run on its own, doesn't see.
        if counted + rules > allowed || ctx.releasing != nil {
            // Held, with the count the question names kept by the app, so Yes changes no more than that.
            let earlier = done > 0 ? " The assistant has already changed \(done) record\(done == 1 ? "" : "s") for this question." : ""
            let question = "Set \(counted) transactions to \(category)\(remember ? ", the ones asked for and the similar ones from the same places, and remember it" : "")?\(earlier)"
            if let ask = try await ChangeTools.hold("set_category", input, ctx, question: question, detail: ["counted": .number(Double(counted))]) {
                return ask
            }
            // Carrying out Harsh's Yes: no more than the number he was asked about.
            allowed = input.raw["counted"]?.double.flatMap { $0 >= 0 && $0 <= 1_000_000 ? Int($0) : nil } ?? manyAtOnce
        }
        var changed = 0
        let made = try await ChangeTools.change(ctx, "Category: \(category)", reason: why, table: "transactions", records: 0) { tx in
            // Counted again inside the change: more matching transactions may have come in since Harsh was asked.
            let now = try await Engine.categoryTargets(rows, rememberSimilar: remember, in: tx)
            guard now.count <= allowed else {
                throw ToolError.badInput("\(now.count) transactions match now, more than Harsh was asked about. Ask him again.")
            }
            changed = try await Engine.applyCategory(rows, category: category, rememberSimilar: remember, targets: now, in: tx)
            return rows.count == 1 ? rows[0].id : nil
        }
        ctx.tally.add(changed + rules)
        return ChangeTools.done(made, "Set \(changed) transaction\(changed == 1 ? "" : "s") to \(category).")
    }
}
