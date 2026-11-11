import Foundation

/// One Claude model at one effort level, with its list price for working out what a read cost.
public struct ModelChoice: Sendable, Equatable, Hashable, Codable {
    public var id: String               // API model id
    public var name: String             // plain name shown in the app
    public var effort: String           // output_config.effort
    public var inputPerMillion: Double  // US dollars per million input tokens
    public var outputPerMillion: Double // US dollars per million output tokens
    public var cacheReadPerMillion: Double
    /// Server-side refusal fallback ("fallbacks": "default"). Haiku 5.5 has none, so it is never sent there.
    public var serverFallback: Bool

    public init(id: String, name: String, effort: String, inputPerMillion: Double, outputPerMillion: Double, cacheReadPerMillion: Double,
                serverFallback: Bool) {
        self.id = id; self.name = name; self.effort = effort; self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion; self.cacheReadPerMillion = cacheReadPerMillion; self.serverFallback = serverFallback
    }

    /// The list price of one request. Price each request on its own: Haiku 5.5 charges five times more when a single
    /// request is over 100,000 input tokens.
    public func cost(_ u: TokenUsage) -> Double {
        let long = id.hasPrefix("claude-haiku-5-5") && u.input + u.cacheRead + u.cacheWrite > 100_000
        let m: Double = long ? 5 : 1
        return (Double(u.input) * inputPerMillion * m + Double(u.cacheWrite) * inputPerMillion * 1.25 * m
                + Double(u.cacheRead) * cacheReadPerMillion * m + Double(u.output) * outputPerMillion * m) / 1_000_000
    }
}

/// Tokens one answer used, from the Messages API's "usage".
public struct TokenUsage: Sendable, Equatable, Codable {
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

/// Which Claude model reads what. The one place to change it.
///
/// Harsh chose the recommended mix on 2026-11-12 ("Yes, I would like to go with the recommended model mix"):
/// statements are read by Sonnet 5.5 first and re-read by Fable 5.2 only when the app's number checks fail, with
/// Sonnet's doubts shown in "Needs you" (Harsh, after the first model test: "I like your recommendation"); short emails
/// are read by Haiku 5.5 first and by Sonnet 5.5 when a check fails or Haiku is unsure.
/// Model ids and prices checked against Anthropic's models and pricing pages on 2026-11-11.
public enum ModelMix {
    public static let haiku = ModelChoice(id: "claude-haiku-5-5", name: "Haiku 5.5", effort: "medium",
                                          inputPerMillion: 0.10, outputPerMillion: 0.50, cacheReadPerMillion: 0.01, serverFallback: false)
    public static let sonnet = ModelChoice(id: "claude-sonnet-5-5", name: "Sonnet 5.5", effort: "medium",
                                           inputPerMillion: 2, outputPerMillion: 10, cacheReadPerMillion: 0.10, serverFallback: true)
    public static let fable = ModelChoice(id: "claude-fable-5-2", name: "Fable 5.2", effort: "high",
                                          inputPerMillion: 8, outputPerMillion: 40, cacheReadPerMillion: 0.20, serverFallback: true)
    /// Models a server-side fallback can answer with, so a read they answer is named and priced right.
    static let fallbacks = [
        ModelChoice(id: "claude-sonnet-5", name: "Sonnet 5", effort: "medium", inputPerMillion: 2, outputPerMillion: 10, cacheReadPerMillion: 0.20, serverFallback: false),
        ModelChoice(id: "claude-opus-5", name: "Opus 5", effort: "high", inputPerMillion: 5, outputPerMillion: 25, cacheReadPerMillion: 0.50, serverFallback: false),
        ModelChoice(id: "claude-opus-4-8", name: "Opus 4.8", effort: "high", inputPerMillion: 5, outputPerMillion: 25, cacheReadPerMillion: 0.50, serverFallback: false),
    ]

    /// The model that actually answered: the chosen one, or a known fallback (by its API id).
    public static func answering(_ answeredBy: String?, chosen: ModelChoice) -> ModelChoice {
        guard let id = answeredBy else { return chosen }
        return ([haiku, sonnet, fable] + fallbacks).first { id.hasPrefix($0.id) }
            ?? ModelChoice(id: id, name: id, effort: chosen.effort, inputPerMillion: chosen.inputPerMillion, outputPerMillion: chosen.outputPerMillion,
                           cacheReadPerMillion: chosen.cacheReadPerMillion, serverFallback: false)
    }

    public static let statementFirst = sonnet
    public static let statementRecheck = fable
    public static let emailFirst = haiku
    public static let emailRecheck = sonnet

    public static func first(forEmail email: Bool) -> ModelChoice { email ? emailFirst : statementFirst }
    public static func recheck(forEmail email: Bool) -> ModelChoice { email ? emailRecheck : statementRecheck }
}

/// What one read returned: the answer, the tokens it used, and which model actually answered.
public struct ReadResult: Sendable {
    public var value: JSONValue
    public var usage: TokenUsage?
    /// Set when someone other than the chosen model answered: the sample script, or a server-side fallback model.
    public var answeredBy: String?
    public init(value: JSONValue, usage: TokenUsage? = nil, answeredBy: String? = nil) {
        self.value = value; self.usage = usage; self.answeredBy = answeredBy
    }
}

/// The app's own checks on an answer, before anything is saved. The importer uses the same helpers when it saves.
public enum ReadingCheck {
    /// Money owed (cards, loans) goes up with spending and down with payments; a bank balance the other way round.
    public static func owed(_ kind: String?) -> Bool { ["card", "loan"].contains((kind ?? "").lowercased()) }

    /// How one row moves the balance of an account of this kind.
    public static func signed(_ amount: Double, direction: String?, kind: String?) -> Double {
        let s: Double = direction == "in" ? 1 : -1
        return (owed(kind) ? -s : s) * abs(amount)
    }

    /// Whether a row follows the one before it on the running balance. Either order counts, as some banks list
    /// newest first.
    public static func followsBalance(prevBalance: Double, balance: Double, amount: Double, direction: String?,
                                      prevAmount: Double, prevDirection: String?, kind: String?) -> Bool {
        abs(prevBalance + signed(amount, direction: direction, kind: kind) - balance) < 1
            || abs(balance + signed(prevAmount, direction: prevDirection, kind: kind) - prevBalance) < 1
    }

    /// Only the number checks (totals, running balance, units × price, CAS total), without the reader's own doubts.
    public static func numberProblems(_ x: JSONValue) -> [String] { problems(x).filter { !$0.hasPrefix("unsure:") } }

    public static func problems(_ x: JSONValue) -> [String] {
        var out: [String] = []
        let txns = x["transactions"]?.array ?? []
        let accounts = x["accounts"]?.array ?? []
        for a in accounts {
            let ref = a["ref"]?.string
            let kind = a["kind"]?.string
            let rows = txns.filter { $0["account_ref"]?.string == ref || accounts.count == 1 }
            if let opening = a["opening_balance"]?.double, let closing = a["closing_balance"]?.double, !rows.isEmpty {
                let net = rows.reduce(0.0) { $0 + signed($1["amount"]?.double ?? 0, direction: $1["direction"]?.string, kind: kind) }
                if abs(opening + net - closing) > 1 { out.append("\(ref ?? "account"): opening + money in − money out ≠ closing") }
            }
            var broken = 0
            for i in 1..<max(rows.count, 1) where i < rows.count {
                guard let prev = rows[i - 1]["balance_after"]?.double, let cur = rows[i]["balance_after"]?.double,
                      let amt = rows[i]["amount"]?.double, let prevAmt = rows[i - 1]["amount"]?.double else { continue }
                if !followsBalance(prevBalance: prev, balance: cur, amount: amt, direction: rows[i]["direction"]?.string,
                                   prevAmount: prevAmt, prevDirection: rows[i - 1]["direction"]?.string, kind: kind) { broken += 1 }
            }
            if broken > 0 { out.append("\(ref ?? "account"): \(broken) rows don't follow the running balance") }
        }
        var total = 0.0
        for h in x["holdings"]?.array ?? [] {
            let units = h["units"]?.double ?? 0
            if let v = h["value"]?.double { total += v }
            if let p = h["price"]?.double, let v = h["value"]?.double, v > 0, abs(p * units - v) / v > 0.02 {
                out.append("\(h["name"]?.string ?? "holding"): units × price ≠ value")
            }
        }
        if let printed = x["statement_total"]?.double, printed > 0, total > 0, abs(printed - total) / printed > 0.01 {
            out.append("holdings add up to \(Int(total)), the statement says \(Int(printed))")
        }
        for u in x["unsure"]?.array ?? [] {
            out.append("unsure: \(u["what"]?.string ?? "something")")
        }
        return out
    }
}

/// When a file is read a second time, and which read is kept. The app and the model test both use this, so the test
/// measures exactly what the app does.
public enum ReReadRule {
    /// Why a first read goes to the stronger model. Statements: only when the numbers don't add up (Harsh, 2026-11-12;
    /// doubts go to "Needs you"). Emails: also on a doubt, as a second read is cheap. `doubts` overrides, for comparisons.
    public static func reasons(_ x: JSONValue, email: Bool, doubts: Bool? = nil) -> [String] {
        (doubts ?? email) ? ReadingCheck.problems(x) : ReadingCheck.numberProblems(x)
    }

    static let lists = ["accounts", "transactions", "holdings", "investment_transactions", "other_items",
                        "fixed_deposits", "insurance_policies", "loans", "ppf_accounts"]

    /// The second read is kept only if it has no more problems and leaves out nothing the first read had: a read that
    /// skipped the rows would otherwise "pass" the checks.
    public static func keepSecond(first: JSONValue, second: JSONValue, email: Bool, doubts: Bool? = nil) -> Bool {
        guard reasons(second, email: email, doubts: doubts).count <= reasons(first, email: email, doubts: doubts).count else { return false }
        return lists.allSatisfy { (second[$0]?.array?.count ?? 0) >= (first[$0]?.array?.count ?? 0) }
    }
}
