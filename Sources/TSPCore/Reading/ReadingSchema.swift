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

    public static var schema: JSONValue {
        let date = optDate()
        let account = obj([
            "ref": str(),
            "kind": en(["bank", "demat", "folio", "broker_us", "ppf", "loan", "card", "wallet", "other"]),
            "institution": optText(),
            "name": optText(),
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
            "plan": optEnum(["direct", "regular"]),
            "metal": optEnum(["gold", "silver"]),
            "units": num(),
            "price": optNum(),
            "value": optNum(),
            "invested": optNum(),
            "avg_cost": optNum(),
            "currency": en(["INR", "USD"]),
            "as_of": date,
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
            "price": optNum(),
            "amount": optNum(),
            "ref": optText(),
        ])
        let fd = obj([
            "bank": str(), "number_ref": optText(), "principal": num(), "rate": optNum(),
            "start_date": date, "maturity_date": date, "maturity_amount": optNum(),
            "payout": optEnum(["cumulative", "monthly", "quarterly", "yearly"]),
        ])
        let policy = obj([
            "insurer": str(), "kind": en(["life", "term", "health", "vehicle", "home", "other"]), "name": optText(),
            "number_ref": optText(), "sum_assured": optNum(), "premium": optNum(),
            "frequency": optEnum(["yearly", "half_yearly", "quarterly", "monthly", "single"]),
            "next_due": date, "start_date": date, "end_date": date, "fund_value": optNum(),
        ])
        let loan = obj([
            "lender": str(), "kind": en(["home", "car", "personal", "education", "gold", "card", "other"]), "number_ref": optText(),
            "principal": optNum(), "outstanding": num(), "as_of": date, "rate": optNum(), "emi": optNum(),
            "start_date": date, "end_date": date,
        ])
        let ppf = obj([
            "institution": str(), "number_ref": optText(), "balance": num(), "as_of": date,
            "opened_on": date, "maturity_date": date, "deposited_this_year": optNum(),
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
            "fixed_deposits": arr(fd),
            "insurance_policies": arr(policy),
            "loans": arr(loan),
            "ppf_accounts": arr(ppf),
            "unsure": arr(unsure),
        ])
    }

    /// The instructions Claude reads with. They follow Redactor.hideBeforeReading, so the two can't disagree.
    public static var system: String {
        // SendAsIsTests checks that both phrases are in place, so switching hiding back on can't fail quietly.
        guard Redactor.hideBeforeReading else { return baseSystem }
        return baseSystem.replacingOccurrences(of: asPrintedNote, with: placeholderNote)
            .replacingOccurrences(of: accountRefPlain, with: accountRefPlaceholder)
    }

    static let asPrintedNote = "The text is exactly as printed: names, account numbers, numbers, dates and amounts."
    static let accountRefPlain = "ref is the account number (or masked number) shown"
    static let accountRefPlaceholder = "ref is the placeholder or masked number shown"
    static let placeholderNote = """
    Before you got the text, PAN, account, folio and card numbers, Aadhaar, phone numbers, UPI ids, email addresses and postal
    addresses were replaced with placeholders in square brackets, such as [PAN_1], [ACCT_2], [UPI_1] or [ADDRESS_1]. Copy placeholders
    exactly where a field needs that value (for example an account's ref). Never guess what a placeholder hides. Names, shop
    names, fund names, numbers, dates and amounts are as printed.
    """

    static let baseSystem = """
    You read Indian financial statements and emails for a private family finance app, and return their contents as JSON.

    The text is exactly as printed: names, account numbers, numbers, dates and amounts.

    Rules:
    - Copy numbers exactly as printed. Amounts are in rupees unless the statement says otherwise. Write numbers plainly, with no
      commas or currency signs, including numbers written in text fields.
    - Dates as YYYY-MM-DD. Indian statements write dates day first.
    - Transaction amounts are always positive; direction says money "in" (credit/deposit) or "out" (debit/withdrawal).
    - accounts: one entry per account, demat, folio or policy in the statement. ref is the account number (or masked number) shown
      for it. Every transaction and holding names its account with account_ref, using the same ref.
    - holdings: the units held on the statement date. kind stock_in for Indian shares, stock_us for US shares, mutual_fund for
      fund units, etf for exchange traded funds, gold_bond for sovereign gold bonds. metal is "gold" or "silver" for gold or
      silver funds, ETFs and gold bonds, otherwise null. plan is "direct" or "regular" for mutual funds when the scheme name says so.
      value is the market value printed on the statement; price is the NAV or closing price printed.
    - For a CAS, list every holding in every demat account and every mutual fund folio, and put the total portfolio value in
      statement_total if printed.
    - investment_transactions: purchases, SIP instalments, redemptions, switches and trades shown in the statement or email.
    - Leave a list empty if the statement has none of that kind. Leave a field as an empty string if it is not printed.
      Do not invent anything that is not printed.
    - unsure: list anything you could not read clearly or that looks inconsistent, in plain words, e.g. what="closing balance",
      why="two different values are printed".
    """

    /// The user message: what the app already guessed, then the statement's text.
    public static func userMessage(text: String, guess: Classifier.Guess, source: String) -> String {
        var hint = "Source: \(source)."
        if let inst = guess.institution { hint += " It looks like it comes from \(inst)." }
        hint += " It looks like a \(guess.docType.replacingOccurrences(of: "_", with: " "))."
        return hint + "\n\n<document>\n" + text + "\n</document>"
    }
}
