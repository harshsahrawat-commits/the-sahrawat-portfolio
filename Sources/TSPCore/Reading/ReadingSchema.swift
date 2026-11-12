import Foundation

/// The JSON shape Claude must return for any statement, and the instructions it reads with.
public enum ReadingSchema {
    static func str() -> JSONValue { ["type": "string"] }
    static func num() -> JSONValue { ["type": "number"] }
    // Structured outputs allow at most 16 union-typed fields, so "unknown" is an empty string instead of null.
    static func optText() -> JSONValue { ["type": "string", "description": "Empty if not shown."] }
    static func optNum() -> JSONValue { ["type": "string", "description": "A plain number such as 1234.50, or empty if not shown."] }
    static func optDate() -> JSONValue { ["type": "string", "description": "YYYY-MM-DD, or empty if not shown."] }
    static func optEnum(_ values: [String]) -> JSONValue { en(values + [""]) }
    static func en(_ values: [String]) -> JSONValue { ["type": "string", "enum": .array(values.map { .string($0) })] }
    static func arr(_ item: JSONValue) -> JSONValue { ["type": "array", "items": item] }
    static func obj(_ props: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(props.keys.sorted().map { .string($0) }), "additionalProperties": false]
    }

    public static let docTypes = ["cas", "bank_statement", "broker_holdings", "contract_note", "fund_confirmation", "us_stocks",
                                  "fd", "insurance", "loan", "ppf", "other"]

    /// Claude's API compiles the answer format into a grammar and refuses one that is too large. On 2026-11-12 it refused
    /// the first format (94 fields) and a 68-field one, and accepted this 62-field one on Haiku 5.5, Sonnet 5.5 and Fable 5.2.
    /// Keep it at or under 62 fields (ReadingSchemaTests checks). FDs, policies, loans and PPF share one list, other_items,
    /// which the app turns back into its own records (expandOtherItems).
    public static let maxFields = 62

    public static var schema: JSONValue {
        let date = optDate()
        let account = obj([
            "ref": str(),
            "kind": en(["bank", "demat", "folio", "broker_us", "ppf", "loan", "card", "wallet", "other"]),
            "institution": optText(),
            "holder": optText(),
            "opening_balance": optNum(),
            "closing_balance": optNum(),
            "currency": en(["INR", "USD"]),
        ])
        let holding = obj([
            "account_ref": optText(),
            "kind": en(["stock_in", "stock_us", "mutual_fund", "etf", "bond", "gold_bond", "other"]),
            "name": str(),
            "isin": optText(),
            "symbol": optText(),
            "units": num(),
            "price": optNum(),
            "value": optNum(),
            "invested": optNum(),
            "currency": en(["INR", "USD"]),
        ])
        let txn = obj([
            "account_ref": str(),
            "date": str(),
            "description": str(),
            "amount": num(),
            "direction": en(["in", "out"]),
            "balance_after": optNum(),
            "ref": optText(),
        ])
        let itxn = obj([
            "account_ref": optText(),
            "date": str(),
            "type": en(["buy", "sell", "sip", "redeem", "switch_in", "switch_out", "dividend", "bonus", "split", "other"]),
            "name": str(),
            "isin": optText(),
            "symbol": optText(),
            "kind": en(["stock_in", "stock_us", "mutual_fund", "etf", "bond", "gold_bond", "other"]),
            "units": optNum(),
            "amount": optNum(),
            "ref": optText(),
        ])
        let other = obj([
            "kind": en(["fd", "insurance", "loan", "ppf"]),
            "institution": str(),
            "number_ref": optText(),
            "type": ["type": "string", "description": "Insurance: life, term, health, vehicle, home or other. Loan: home, car, personal, education, gold, card or other. FD: cumulative, monthly, quarterly or yearly payout. Empty for PPF."],
            "name": optText(),
            "amount": ["type": "string", "description": "FD: principal. Insurance: sum assured. Loan: outstanding. PPF: balance. A plain number."],
            "rate": optNum(),
            "start_date": date,
            "end_date": ["type": "string", "description": "FD: maturity date. Insurance: end date. Loan: last EMI date. PPF: maturity date. YYYY-MM-DD, or empty."],
            "payment": ["type": "string", "description": "Insurance: premium. Loan: EMI. PPF: deposited this financial year. A plain number, or empty."],
            "frequency": ["type": "string", "description": "Insurance premium frequency: yearly, half_yearly, quarterly, monthly or single. Otherwise empty."],
            "next_due": ["type": "string", "description": "Insurance: next premium due date. YYYY-MM-DD, or empty."],
            "value": ["type": "string", "description": "FD: maturity amount. Insurance: fund or surrender value. Loan: amount first borrowed. A plain number, or empty."],
        ])
        let unsure = obj(["what": str(), "why": str()])
        return obj([
            "doc_type": en(docTypes),
            "institution": optText(),
            "holder": optText(),
            "statement_date": date,
            "period_start": date,
            "period_end": date,
            "statement_total": optNum(),
            "accounts": arr(account),
            "holdings": arr(holding),
            "transactions": arr(txn),
            "investment_transactions": arr(itxn),
            "other_items": arr(other),
            "unsure": arr(unsure),
        ])
    }

    /// The app's own words for each free-text kind (the same choices as the edit forms).
    static let tidyWords: [String: [String]] = [
        "insurance": ["life", "term", "health", "vehicle", "home", "other"],
        "loan": ["home", "car", "personal", "education", "gold", "card", "other"],
        "fd": ["cumulative", "monthly", "quarterly", "yearly"],
        "frequency": ["yearly", "half_yearly", "quarterly", "monthly", "single"],
    ]
    /// What models write instead, checked in order (so "term life" is term, and "half yearly" is not yearly).
    static let tidyHints: [String: [(String, [String])]] = [
        "insurance": [("term", ["term"]), ("health", ["health", "medical", "mediclaim"]),
                      ("vehicle", ["vehicle", "motor", "car", "bike", "two_wheeler"]), ("home", ["home", "house", "property"]),
                      ("life", ["life", "endowment", "ulip", "money_back", "pension", "savings"])],
        "loan": [("home", ["home", "housing", "mortgage"]), ("car", ["car", "auto", "vehicle"]), ("education", ["education", "student"]),
                 ("gold", ["gold"]), ("card", ["card", "credit"]), ("personal", ["personal"])],
        "fd": [("cumulative", ["cumulat", "reinvest", "maturity", "at_the_end", "end_of_term"]), ("monthly", ["month"]),
               ("quarterly", ["quarter"]), ("yearly", ["year", "annual"])],
        "frequency": [("half_yearly", ["half", "semi", "six_month", "6_month"]), ("single", ["single", "one_time", "once", "lump"]),
                      ("monthly", ["month"]), ("quarterly", ["quarter"]), ("yearly", ["year", "annual"])],
    ]
    /// The app's word for what a model wrote, or nil when it can't tell.
    static func tidy(_ raw: String, _ list: String) -> String? {
        let t = raw.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        if tidyWords[list]?.contains(t) == true { return t }
        // Whole words, so "car" doesn't match "card" or "care"; a hint of 4 letters or more may start a word ("monthly").
        let words = t.split(separator: "_").map(String.init)
        func has(_ h: String) -> Bool {
            h.contains("_") ? t.contains(h) : words.contains { $0 == h || (h.count >= 4 && $0.hasPrefix(h)) }
        }
        return tidyHints[list]?.first { _, hints in hints.contains(where: has) }?.0
    }

    /// Turns the shared other_items list back into the app's own lists (fixed_deposits, insurance_policies, loans,
    /// ppf_accounts), and fills in what the app works out itself instead of asking for it (the format has no room):
    /// a fund's plan from its name, a holding's average cost (invested ÷ units) and a purchase's price (amount ÷ units).
    /// Free-text kinds are tidied to the app's own words ("Term life" → "term", "On maturity" → "cumulative", "Half
    /// yearly" → "half_yearly"). A word the app doesn't know is saved as "other" (or left empty) and listed as "not sure".
    public static func expandOtherItems(_ answer: JSONValue) -> JSONValue {
        guard var o = answer.object else { return answer }
        var lists: [String: [JSONValue]] = [:]
        var unsure = o["unsure"]?.array ?? []
        for item in o["other_items"]?.array ?? [] {
            let kind = item["kind"]?.string ?? ""
            func f(_ k: String) -> JSONValue {
                let v = item[k] ?? .null
                let list = k == "frequency" ? "frequency" : k == "type" ? kind : nil
                guard let list, let raw = v.string?.trimmingCharacters(in: .whitespaces), !raw.isEmpty,
                      let words = tidyWords[list] else { return v }
                if let w = tidy(raw, list) { return .string(w) }
                let label = ["fd": "fixed deposit", "insurance": "policy", "loan": "loan", "frequency": "policy"][list] ?? list
                let what = k == "frequency" ? "how often the premium is paid" : list == "fd" ? "how interest is paid" : "the kind of \(label)"
                unsure.append(["what": .string("\(item["institution"]?.string ?? "An item") \(label): \(what)"),
                               "why": .string("it says \"\(raw)\", which isn't one of \(words.joined(separator: ", "))")])
                return words.contains("other") ? "other" : .null
            }
            switch item["kind"]?.string {
            case "fd":
                lists["fixed_deposits", default: []].append(["bank": f("institution"), "number_ref": f("number_ref"), "principal": f("amount"),
                    "rate": f("rate"), "start_date": f("start_date"), "maturity_date": f("end_date"), "maturity_amount": f("value"), "payout": f("type")])
            case "insurance":
                lists["insurance_policies", default: []].append(["insurer": f("institution"), "kind": f("type"), "name": f("name"),
                    "number_ref": f("number_ref"), "sum_assured": f("amount"), "premium": f("payment"), "frequency": f("frequency"),
                    "next_due": f("next_due"), "start_date": f("start_date"), "end_date": f("end_date"), "fund_value": f("value")])
            case "loan":
                lists["loans", default: []].append(["lender": f("institution"), "kind": f("type"), "number_ref": f("number_ref"),
                    "principal": f("value"), "outstanding": f("amount"), "rate": f("rate"), "emi": f("payment"),
                    "start_date": f("start_date"), "end_date": f("end_date")])
            case "ppf":
                lists["ppf_accounts", default: []].append(["institution": f("institution"), "number_ref": f("number_ref"), "balance": f("amount"),
                    "opened_on": f("start_date"), "maturity_date": f("end_date"), "deposited_this_year": f("payment")])
            default:
                continue
            }
        }
        for (k, v) in lists { o[k] = .array((o[k]?.array ?? []) + v) }
        o.removeValue(forKey: "other_items")
        if !unsure.isEmpty { o["unsure"] = .array(unsure) }
        if let holdings = o["holdings"]?.array {
            o["holdings"] = .array(holdings.map { h in
                guard var x = h.object else { return h }
                let name = (x["name"]?.string ?? "").lowercased()
                if x["plan"] == nil || x["plan"]!.isNull {
                    if name.contains("direct") { x["plan"] = "direct" } else if name.contains("regular") { x["plan"] = "regular" }
                }
                if x["avg_cost"] == nil || x["avg_cost"]!.isNull, let inv = x["invested"]?.double, let u = x["units"]?.double, u > 0 {
                    x["avg_cost"] = .number((inv / u * 10_000).rounded() / 10_000)
                }
                return .object(x)
            })
        }
        if let txns = o["investment_transactions"]?.array {
            o["investment_transactions"] = .array(txns.map { t in
                guard var x = t.object else { return t }
                if x["price"] == nil || x["price"]!.isNull, let a = x["amount"]?.double, let u = x["units"]?.double, u > 0 {
                    x["price"] = .number((a / u * 10_000).rounded() / 10_000)
                }
                return .object(x)
            })
        }
        return .object(o)
    }

    /// The instructions Claude reads with. They follow Redactor.hideBeforeReading, so the two can't disagree.
    public static var system: String { systemPrompt(hiding: Redactor.hideBeforeReading) }

    static let asPrintedNote = "The text is exactly as printed: names, account numbers, numbers, dates and amounts."
    static let placeholderNote = """
    Before you got the text, PAN, account, folio and card numbers, Aadhaar, phone numbers, UPI ids, email addresses and postal
    addresses were replaced with placeholders in square brackets, such as [PAN_1], [ACCT_2], [UPI_1] or [ADDRESS_1]. Copy placeholders
    exactly where a field needs that value (for example an account's ref). Never guess what a placeholder hides. Names, shop
    names, fund names, numbers, dates and amounts are as printed.
    """

    /// Built from parts, not by find-and-replace, so the wording for hiding on can't silently fall out of step.
    static func systemPrompt(hiding: Bool) -> String {
        """
    You read Indian financial statements and emails for a private family finance app, and return their contents as JSON.

    \(hiding ? placeholderNote : asPrintedNote)

    Rules:
    - Copy numbers exactly as printed. Amounts are in rupees unless the statement says otherwise. Write numbers plainly, with no
      commas or currency signs, including numbers written in text fields.
    - Dates as YYYY-MM-DD. Indian statements write dates day first.
    - Transaction amounts are always positive; direction says money "in" (credit/deposit) or "out" (debit/withdrawal).
    - accounts: one entry per account, demat, folio or policy in the statement. \(hiding ? "ref is the placeholder or masked number shown" : "ref is the account number (or masked number) shown")
      for it. Every transaction and holding names its account with account_ref, using the same ref.
    - holdings: the units held on the statement date. kind stock_in for Indian shares, stock_us for US shares, mutual_fund for
      fund units, etf for exchange traded funds, gold_bond for sovereign gold bonds. value is the market value printed on the
      statement; price is the NAV or closing price printed; invested is the amount invested or cost, if printed.
    - For a CAS, list every holding in every demat account and every mutual fund folio, and put the total portfolio value in
      statement_total if printed.
    - investment_transactions: purchases, SIP instalments, redemptions, switches and trades shown in the statement or email.
      amount is the total paid or received, including charges, when printed.
    - A bank's transaction alert (money debited or credited) is doc_type bank_statement, with that one transaction.
    - other_items: one entry per fixed deposit, insurance policy, loan or PPF account. Each field's description says what goes
      in it for each kind.
    - Leave a list empty if the statement has none of that kind. Leave a field as an empty string if it is not printed.
      Do not invent anything that is not printed.
    - unsure: list only values you returned that may be wrong because the text is unclear, cut off or contradictory, in plain
      words, e.g. what="closing balance", why="two different values are printed". Don't list things that are simply not
      printed.
    """
    }

    /// The user message: what the app already guessed, then the statement's text.
    public static func userMessage(text: String, guess: Classifier.Guess, source: String) -> String {
        var hint = "Source: \(source)."
        if let inst = guess.institution { hint += " It looks like it comes from \(inst)." }
        hint += " It looks like a \(guess.docType.replacingOccurrences(of: "_", with: " "))."
        return hint + "\n\n<document>\n" + text + "\n</document>"
    }
}
