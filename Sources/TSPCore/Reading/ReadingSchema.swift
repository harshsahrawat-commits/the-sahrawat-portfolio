import Foundation

/// The JSON shape Claude must return for any statement, and the instructions it reads with.
public enum ReadingSchema {
    static func str() -> JSONValue { ["type": "string"] }
    static func num() -> JSONValue { ["type": "number"] }
    static func nullable(_ t: JSONValue) -> JSONValue { ["anyOf": [t, ["type": "null"]]] }
    static func en(_ values: [String]) -> JSONValue { ["type": "string", "enum": .array(values.map { .string($0) })] }
    static func arr(_ item: JSONValue) -> JSONValue { ["type": "array", "items": item] }
    static func obj(_ props: [String: JSONValue]) -> JSONValue {
        ["type": "object", "properties": .object(props), "required": .array(props.keys.sorted().map { .string($0) }), "additionalProperties": false]
    }

    public static let docTypes = ["cas", "bank_statement", "broker_holdings", "contract_note", "fund_confirmation", "us_stocks",
                                  "fd", "insurance", "loan", "ppf", "other"]

    public static var schema: JSONValue {
        let date = nullable(str())
        let account = obj([
            "ref": str(),
            "kind": en(["bank", "demat", "folio", "broker_us", "ppf", "loan", "card", "wallet", "other"]),
            "institution": nullable(str()),
            "name": nullable(str()),
            "holder": nullable(str()),
            "opening_balance": nullable(num()),
            "closing_balance": nullable(num()),
            "currency": en(["INR", "USD"]),
        ])
        let holding = obj([
            "account_ref": nullable(str()),
            "kind": en(["stock_in", "stock_us", "mutual_fund", "etf", "bond", "gold_bond", "other"]),
            "name": str(),
            "isin": nullable(str()),
            "symbol": nullable(str()),
            "plan": nullable(en(["direct", "regular"])),
            "metal": nullable(en(["gold", "silver"])),
            "units": num(),
            "price": nullable(num()),
            "value": nullable(num()),
            "invested": nullable(num()),
            "avg_cost": nullable(num()),
            "currency": en(["INR", "USD"]),
            "as_of": date,
        ])
        let txn = obj([
            "account_ref": str(),
            "date": str(),
            "description": str(),
            "amount": num(),
            "direction": en(["in", "out"]),
            "balance_after": nullable(num()),
            "ref": nullable(str()),
        ])
        let itxn = obj([
            "account_ref": nullable(str()),
            "date": str(),
            "type": en(["buy", "sell", "sip", "redeem", "switch_in", "switch_out", "dividend", "bonus", "split", "other"]),
            "name": str(),
            "isin": nullable(str()),
            "symbol": nullable(str()),
            "kind": en(["stock_in", "stock_us", "mutual_fund", "etf", "bond", "gold_bond", "other"]),
            "units": nullable(num()),
            "price": nullable(num()),
            "amount": nullable(num()),
            "ref": nullable(str()),
        ])
        let fd = obj([
            "bank": str(), "number_ref": nullable(str()), "principal": num(), "rate": nullable(num()),
            "start_date": date, "maturity_date": date, "maturity_amount": nullable(num()),
            "payout": nullable(en(["cumulative", "monthly", "quarterly", "yearly"])),
        ])
        let policy = obj([
            "insurer": str(), "kind": en(["life", "term", "health", "vehicle", "home", "other"]), "name": nullable(str()),
            "number_ref": nullable(str()), "sum_assured": nullable(num()), "premium": nullable(num()),
            "frequency": nullable(en(["yearly", "half_yearly", "quarterly", "monthly", "single"])),
            "next_due": date, "start_date": date, "end_date": date, "fund_value": nullable(num()),
        ])
        let loan = obj([
            "lender": str(), "kind": en(["home", "car", "personal", "education", "gold", "card", "other"]), "number_ref": nullable(str()),
            "principal": nullable(num()), "outstanding": num(), "as_of": date, "rate": nullable(num()), "emi": nullable(num()),
            "start_date": date, "end_date": date,
        ])
        let ppf = obj([
            "institution": str(), "number_ref": nullable(str()), "balance": num(), "as_of": date,
            "opened_on": date, "maturity_date": date, "deposited_this_year": nullable(num()),
        ])
        let unsure = obj(["what": str(), "why": str()])
        return obj([
            "doc_type": en(docTypes),
            "institution": nullable(str()),
            "holder": nullable(str()),
            "statement_date": date,
            "period_start": date,
            "period_end": date,
            "statement_total": nullable(num()),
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

    public static let system = """
    You read Indian financial statements and emails for a private family finance app, and return their contents as JSON.

    The text was cleaned before you got it: people's names, PAN, account, folio, card and phone numbers, emails and addresses were
    replaced with placeholders in square brackets, such as [PERSON_1], [ACCT_2] or [PAYEE_3]. Copy placeholders exactly where a
    field needs that value (for example an account's ref, a holder, or a description). Never guess what a placeholder hides.

    Rules:
    - Copy numbers exactly as printed. Amounts are in rupees unless the statement says otherwise. Use plain numbers, no commas.
    - Dates as YYYY-MM-DD. Indian statements write dates day first.
    - Transaction amounts are always positive; direction says money "in" (credit/deposit) or "out" (debit/withdrawal).
    - accounts: one entry per account, demat, folio or policy in the statement. ref is the placeholder or masked number shown
      for it. Every transaction and holding names its account with account_ref, using the same ref.
    - holdings: the units held on the statement date. kind stock_in for Indian shares, stock_us for US shares, mutual_fund for
      fund units, etf for exchange traded funds, gold_bond for sovereign gold bonds. metal is "gold" or "silver" for gold or
      silver funds, ETFs and gold bonds, otherwise null. plan is "direct" or "regular" for mutual funds when the scheme name says so.
      value is the market value printed on the statement; price is the NAV or closing price printed.
    - For a CAS, list every holding in every demat account and every mutual fund folio, and put the total portfolio value in
      statement_total if printed.
    - investment_transactions: purchases, SIP instalments, redemptions, switches and trades shown in the statement or email.
    - Leave a list empty if the statement has none of that kind. Do not invent anything that is not printed.
    - unsure: list anything you could not read clearly or that looks inconsistent, in plain words, e.g. what="closing balance",
      why="two different values are printed".
    """

    /// The user message: what the app already guessed, then the cleaned text.
    public static func userMessage(text: String, guess: Classifier.Guess, source: String) -> String {
        var hint = "Source: \(source)."
        if let inst = guess.institution { hint += " It looks like it comes from \(inst)." }
        hint += " It looks like a \(guess.docType.replacingOccurrences(of: "_", with: " "))."
        return hint + "\n\n<document>\n" + text + "\n</document>"
    }
}
