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
            // One rule with the watchlist: null, or text that is only spaces or line breaks.
            if input.isBlank(f.key) {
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
                // Every item has an owner (issue #27, option A): one person, never "everyone".
                guard let who = try await ReadTools.person(input, ctx) else {
                    throw ToolError.badInput("\(f.key) must be one person in the family: every \(form.words) belongs to someone. \(Self.askWhose)")
                }
                out[f.column] = .number(Double(who.id))
            case .day:
                out[f.column] = .number(Double(try input.int(f.key, default: 1, range: 1...28)))
            case .property:
                _ = try await ChangeTools.existing(input, key: f.key, table: "properties", ctx: ctx)
                out[f.column] = .number(Double(try input.int(f.key, default: 1, range: 1...Int(Int32.max))))
            }
        }
        if adding {
            let missing = form.needed.filter { key in out[form.fields.first { $0.key == key }?.column ?? key] == nil }
            guard missing.isEmpty else {
                let whose = missing.contains("person") ? " \(Self.askWhose)" : ""
                throw ToolError.badInput("To add a \(form.words), give \(missing.joined(separator: ", ")).\(whose)")
            }
        }
        return out
    }

    /// Fields that always have a value: a kind, the closed switch, the currency and the units.
    static let alwaysKept: Set<String> = ["kind", "closed", "currency", "units"]

    static let person = Field("person", "person_id", .person, "Whose it is: one person's label or name. Needed to add one.")
    /// What the assistant does when Harsh hasn't said whose an item is (issue #27, option A: TSP asks whose it is).
    static let askWhose = "If Harsh hasn't said whose it is, ask him; don't guess."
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
    ], needed: ["bank", "put_in", "person"])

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
    ], needed: ["name", "kind", "units", "person"])

    static let account = Form(table: "accounts", words: "account", nameColumn: "institution", fields: [
        Field("bank", "institution", .text, "The bank, or where the cash is."),
        Field("kind", "kind", .choice(["bank", "cash", "wallet"]), "A bank account, cash at home, or a wallet."),
        Field("name", "name", .text, "A short name, such as Savings."),
        number, person, note,
    ], needed: ["bank", "kind", "person"])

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
    ], needed: ["lender", "kind", "still_owed", "person"])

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
        number, Field("person", "person_id", .person, "Who is covered: one person's label or name; for a family policy, the person who holds it. Needed to add one."), note,
    ], needed: ["insurer", "kind", "person"])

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
    /// `alsoWords` names what an add does beyond its fields, for the app's question ("owned by Me").
    static func addOrEdit(_ tool: String, _ form: Form, _ input: ToolInput, _ ctx: AgentContext, others: Set<String> = [], alsoAllowed: Set<String> = [],
                          adding: Int = 1, alsoWords: String? = nil, afterAdding: ((Tx, Int) async throws -> Void)? = nil) async throws -> JSONValue {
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
        let notSure = try input.string("not_sure").map { String($0.prefix(500)) }
        if action == "add" {
            var values = try await values(form, input, ctx, adding: true)
            // A US share is in dollars unless said otherwise, as statement reading saves it.
            if form.table == "holdings", values["kind"] == "stock_us", values["currency"] == nil { values["currency"] = "USD" }
            let name = values[form.nameColumn]?.string ?? form.words
            if let ask = try await ChangeTools.pastLimit(tool, input, ctx, records: adding, notSure: notSure, what: {
                let words = [try await changeWords(form, values, ctx, editing: false), alsoWords].compactMap { $0 }.joined(separator: ", ")
                return "Add the \(form.words) \"\(name)\" (\(words))"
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
        if let ask = try await ChangeTools.pastLimit(tool, input, ctx, notSure: notSure, what: {
            let kind = ChangeTools.deletable.first { $0.value.table == form.table }?.key ?? ""
            let which = try await ChangeTools.describe(kind, id: id, ctx: ctx) ?? "the \(form.words) \"\(name)\""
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
    /// ₹1,000, rate 7%", for an edit "rate to 7%", and for an emptied field "start date removed".
    static func changeWords(_ form: Form, _ values: [String: JSONValue], _ ctx: AgentContext, editing: Bool, id: Int? = nil) async throws -> String {
        let names = try await ReadTools.names(ctx)
        // A US share's money is in dollars: the one given, or the one the holding already has.
        var dollars = values["currency"]?.string == "USD"
        if form.table == "holdings", values["currency"] == nil, let id {
            dollars = try await ctx.store.db.scalarText("select currency from holdings where id = $1", [.int(id)]) == "USD"
        }
        var parts: [String] = []
        // An add's name is already in the question.
        for f in form.fields where editing || f.column != form.nameColumn {
            guard let v = values[f.column] else { continue }
            let w = phrases(f, table: form.table)
            if v == .null {
                parts.append(w.cleared)
                continue
            }
            let shown: String
            switch f.kind {
            case .money: shown = v.double.map { dollars ? Money.dollars($0) : Money.full($0, paise: $0 != $0.rounded()) } ?? "?"
            case .rate: shown = v.double.map { "\(plainNumber($0))%" } ?? "?"
            case .number: shown = v.double.map(plainNumber) ?? "?"
            case .day: shown = v.double.map { "day \(plainNumber($0)) of the month" } ?? "?"
            case .date: shown = v.string.map(plainDate) ?? "?"
            case .bool: shown = v == .bool(true) ? "yes" : "no"
            case .person: shown = v.double.flatMap { names[Int($0)] } ?? "the family"
            case .property:
                var words = "a property"
                if let n = v.double, let d = try await ChangeTools.describe("property", id: Int(n), ctx: ctx) { words = d }
                shown = words
            case .choice: shown = choiceWords(form, f.key, v.string ?? "")
            // In full: the Yes saves all of it, so the card shows all of it.
            case .text: shown = "\"\(v.string ?? "")\""
            }
            parts.append(editing ? w.edit(shown) : w.add(shown))
        }
        // Every field is named, so a Yes never approves something the question left out.
        return parts.isEmpty ? "no details" : parts.joined(separator: ", ")
    }

    /// Up to four decimals with no trailing zeros, never turned into a whole number.
    static func plainNumber(_ v: Double) -> String {
        var t = String(format: "%.4f", v)
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }

    /// Dates read as in the record's own description ("Friday 1 January 2027"), so one question never mixes two styles.
    static func plainDate(_ iso: String) -> String { Dates.long(iso) }

    /// How one field reads in the app's question: in an add ("paid on day 5 of the month"), in an edit ("payment day
    /// to day 5 of the month") and when an edit empties it ("no longer linked to a property").
    struct Phrases {
        let add: (String) -> String
        let edit: (String) -> String
        let cleared: String
    }

    static func phrases(_ f: Field, table: String) -> Phrases {
        // The usual shape: a label in an add, a name for the field in an edit, and "removed" when emptied.
        func usual(_ label: String, _ noun: String) -> Phrases {
            Phrases(add: { "\(label) \($0)" }, edit: { "\(noun) to \($0)" }, cleared: "\(noun) removed")
        }
        func custom(add: @escaping (String) -> String, _ noun: String) -> Phrases {
            Phrases(add: add, edit: { "\(noun) to \($0)" }, cleared: "\(noun) removed")
        }
        switch f.key {
        case "person":
            return table == "insurance_policies"
                ? Phrases(add: { "covering \($0)" }, edit: { "person covered to \($0)" }, cleared: "person covered to the family")
                : Phrases(add: { "for \($0)" }, edit: { "owner to \($0)" }, cleared: "owner to the family")
        case "kind": return Phrases(add: { $0 }, edit: { "kind to \($0)" }, cleared: "kind removed")
        case "currency": return Phrases(add: { "in \($0)" }, edit: { "currency to \($0)" }, cleared: "currency removed")
        case "closed": return Phrases(add: { $0 == "yes" ? "marked closed" : "marked open" }, edit: { $0 == "yes" ? "marked closed" : "marked open" }, cleared: "marked open")
        case "bank": return usual("bank", "bank")
        case "put_in": return usual("put in", "deposit amount")
        case "rate": return usual("rate", "rate")
        case "start": return usual("started", "start date")
        case "maturity": return usual("matures", "maturity date")
        case "at_maturity": return custom(add: { "\($0) at maturity" }, "amount at maturity")
        case "interest_paid":
            return Phrases(add: { "interest \($0)" }, edit: { "interest to be \($0)" }, cleared: "interest payout removed")
        case "name": return usual("name", "name")
        case "symbol": return usual("ticker", "ticker")
        case "isin": return usual("ISIN", "ISIN")
        case "units": return usual("units", "units")
        case "avg_price": return usual("average price", "average price")
        case "total_paid": return usual("total paid", "total paid")
        case "plan" where table == "holdings": return custom(add: { "\($0) plan" }, "plan")
        case "plan": return usual("plan", "plan name")
        case "metal": return custom(add: { "holding \($0)" }, "metal")
        case "units_as_of":
            return Phrases(add: { "units counted on \($0)" }, edit: { "units counted on \($0) instead" }, cleared: "units date removed")
        case "number": return usual("number", "number")
        case "note": return usual("note", "note")
        case "lender": return usual("lender", "lender")
        case "still_owed": return usual("still owed", "amount still owed")
        case "as_of": return usual("owed as of", "date of the amount owed")
        case "borrowed": return usual("borrowed", "amount borrowed")
        case "emi": return usual("monthly payment", "monthly payment")
        case "emi_day": return usual("paid on", "payment day")
        case "ends": return usual("ends", "end date")
        case "property_id":
            return Phrases(add: { "for \($0)" }, edit: { "linked to \($0)" }, cleared: "no longer linked to a property")
        case "insurer": return usual("insurer", "insurer")
        case "cover": return usual("cover", "cover")
        case "premium": return usual("premium", "premium")
        case "how_often":
            return Phrases(add: { "premium \($0)" }, edit: { "premium to be \($0)" }, cleared: "premium timing removed")
        case "next_due": return usual("next premium due", "next premium date")
        case "cash_value": return usual("cash value", "cash value")
        case "city": return custom(add: { "in \($0)" }, "city")
        case "address": return usual("address", "address")
        case "area": return usual("area", "area")
        case "area_unit": return custom(add: { "measured in \($0)" }, "area unit")
        case "bought_on": return usual("bought", "date bought")
        case "paid": return usual("paid", "price paid")
        case "worth": return usual("worth", "worth")
        case "worth_on": return usual("worth as of", "date of the worth")
        case "rent_a_month": return custom(add: { "rent \($0) a month" }, "monthly rent")
        case "tenant": return usual("tenant", "tenant")
        case "property_tax_a_year": return custom(add: { "property tax \($0) a year" }, "yearly property tax")
        case "tax_due": return usual("tax due", "tax due date")
        default:
            let label = f.key.replacingOccurrences(of: "_", with: " ")
            return usual(label, label)
        }
    }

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
        case (_, "interest_paid"): words = ["cumulative": "paid at the end", "monthly": "paid monthly", "quarterly": "paid every three months",
                                            "yearly": "paid yearly"]
        case (_, "how_often"): words = ["yearly": "paid yearly", "half_yearly": "paid every six months", "quarterly": "paid every three months",
                                         "monthly": "paid monthly", "single": "paid once"]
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
            "person": ToolSchema.text("Whose loan it is, or who the policy covers (for a family policy, who holds it): one person's label or name. Needed to add one."),
        ], required: ["what", "action", "reason"]),
        changes: true
    ) { input, ctx in
        guard let what = try input.choice("what", ["loan", "policy"]) else { throw ToolError.badInput("what is needed: loan or policy.") }
        let all = Set((loan.fields + policy.fields).map(\.key))
        return try await addOrEdit("save_loan_or_policy", what == "loan" ? loan : policy, input, ctx, others: all, alsoAllowed: ["what"])
    }

    static let saveProperty = AgentTool(
        name: "save_property",
        description: "Add a property, or edit one's details. Adding needs owner, which gives it to one person in full; shared owners are set on the Properties page.",
        inputSchema: schema([property], extra: ["owner": ToolSchema.text("Needed to add: the one person who owns it, by label or name.")]),
        changes: true
    ) { input, ctx in
        guard let given = input.raw["owner"], given != .null else {
            // Every property has an owner (issue #27, option A), so an add names one.
            if try input.choice("action", ["add", "edit"]) == "add" {
                throw ToolError.badInput("To add a property, give owner: the one person who owns it. \(askWhose)")
            }
            return try await addOrEdit("save_property", property, input, ctx, others: ["owner"])
        }
        guard try input.choice("action", ["add", "edit"]) == "add" else {
            throw ToolError.badInput("owner can only be given when adding. Shared owners are set on the Properties page.")
        }
        guard let person = try await ReadTools.person(ToolInput(["person": given]), ctx) else {
            throw ToolError.badInput("owner must be one person in the family.")
        }
        let owner = person.id
        // The property and its owner go in as one change.
        return try await addOrEdit("save_property", property, input, ctx, alsoAllowed: ["owner"], adding: 2,
                                   alsoWords: "owned in full by \(person.label)") { tx, id in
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
        let notSure = try input.string("not_sure").map { String($0.prefix(500)) }
        if let ask = try await ChangeTools.pastLimit("save_account_or_balance", input, ctx, notSure: notSure, what: {
            let which = try await ChangeTools.describe("account", id: accountId, ctx: ctx) ?? "the account at \"\(bank)\""
            return "Record \(Money.full(balance, paise: balance != balance.rounded())) as the balance of \(which) on \(plainDate(day))"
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

    static let categories = Set(Categorizer.spendingCategories + Categorizer.incomeCategories + ["Transfer", Categorizer.fixedDeposit])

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
            let fits = Categorizer.ownMoneyMoving(category) || category == "Gifts and family"
                || (t.direction == "in" ? Categorizer.incomeCategories : Categorizer.spendingCategories).contains(category)
            guard fits else { throw ToolError.badInput("\(category) is for money \(t.direction == "in" ? "out" : "in"); transaction \(t.id) is money \(t.direction).") }
        }
        // Count every transaction the change would touch, similar ones included, before changing anything. Changes made
        // earlier in the same question count too, so a big change split into small steps is still asked about.
        let counted = try await Engine.categoryTargets(rows, category: category, rememberSimilar: remember, in: ctx.store.db).count
        // A remembered place is a record too: one category rule each.
        let rules = try await remember ? Engine.rememberedPlaces(rows, category: category, in: ctx.store.db).count : 0
        let done = ctx.tally.records
        var allowed = manyAtOnce - done
        // Carrying out a Yes always goes by the count its question named: the question may have been asked because of
        // changes made earlier in that question, which a Yes, run on its own, doesn't see.
        if counted + rules > allowed || ctx.releasing != nil || ctx.tally.webNewsCameIn {
            // Held, with the count the question names kept by the app, so Yes changes no more than that.
            let earlier = ctx.tally.webNewsCameIn ? " Words from the web are in this chat, so the assistant asks first."
                : done > 0 ? " The assistant has already changed \(done) record\(done == 1 ? "" : "s") for this question." : ""
            let question = "Set \(counted) transaction\(counted == 1 ? "" : "s") to \(Categorizer.shown(category) ?? category)\(remember ? ", the ones asked for and the similar ones from the same places, and remember it" : "")?\(earlier)"
            if let ask = try await ChangeTools.hold("set_category", input, ctx, question: question, detail: ["counted": .number(Double(counted))]) {
                return ask
            }
            // Carrying out Harsh's Yes: no more than the number he was asked about.
            allowed = input.raw["counted"]?.double.flatMap { $0 >= 0 && $0 <= 1_000_000 ? Int($0) : nil } ?? manyAtOnce
        }
        var changed = 0
        let made = try await ChangeTools.change(ctx, "Category: \(Categorizer.shown(category) ?? category)", reason: why, table: "transactions", records: 0) { tx in
            // Counted again inside the change: more matching transactions may have come in since Harsh was asked.
            let now = try await Engine.categoryTargets(rows, category: category, rememberSimilar: remember, in: tx)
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
