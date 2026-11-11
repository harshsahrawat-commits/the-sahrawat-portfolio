import Foundation

/// One Claude model at one effort level, with its list price for working out what a read cost.
public struct ModelChoice: Sendable, Equatable, Hashable, Codable {
    public var id: String               // API model id
    public var name: String             // plain name shown in the app
    public var effort: String           // output_config.effort
    public var inputPerMillion: Double  // US dollars per million input tokens
    public var outputPerMillion: Double // US dollars per million output tokens
    /// Server-side refusal fallback ("fallbacks": "default"). Haiku 5.5 has none, so it is never sent there.
    public var serverFallback: Bool

    public init(id: String, name: String, effort: String, inputPerMillion: Double, outputPerMillion: Double, serverFallback: Bool) {
        self.id = id; self.name = name; self.effort = effort
        self.inputPerMillion = inputPerMillion; self.outputPerMillion = outputPerMillion; self.serverFallback = serverFallback
    }

    public func cost(_ u: TokenUsage) -> Double {
        // Haiku 5.5 charges five times more when one request is over 100,000 input tokens; the 90,000-character
        // split keeps requests well under that, but count it right anyway.
        let long = id.hasPrefix("claude-haiku-5-5") && u.input + u.cacheRead + u.cacheWrite > 100_000
        let inRate = inputPerMillion * (long ? 5 : 1), outRate = outputPerMillion * (long ? 5 : 1)
        return (Double(u.input) * inRate + Double(u.cacheWrite) * inRate * 1.25 + Double(u.cacheRead) * inRate * 0.1
                + Double(u.output) * outRate) / 1_000_000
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
                                          inputPerMillion: 0.10, outputPerMillion: 0.50, serverFallback: false)
    public static let sonnet = ModelChoice(id: "claude-sonnet-5-5", name: "Sonnet 5.5", effort: "medium",
                                           inputPerMillion: 2, outputPerMillion: 10, serverFallback: true)
    public static let fable = ModelChoice(id: "claude-fable-5-2", name: "Fable 5.2", effort: "high",
                                          inputPerMillion: 8, outputPerMillion: 40, serverFallback: true)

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

/// The app's own checks on an answer, before anything is saved. Any problem sends the file for a second read
/// by the stronger model. The importer runs the same checks again when saving, and flags what is still wrong.
public enum ReadingCheck {
    /// Only the number checks (totals, running balance, units × price, CAS total), without the reader's own doubts.
    public static func numberProblems(_ x: JSONValue) -> [String] { problems(x).filter { !$0.hasPrefix("unsure:") } }

    public static func problems(_ x: JSONValue) -> [String] {
        var out: [String] = []
        let txns = x["transactions"]?.array ?? []
        for a in x["accounts"]?.array ?? [] {
            let ref = a["ref"]?.string
            let rows = txns.filter { $0["account_ref"]?.string == ref || (x["accounts"]?.array?.count == 1) }
            if let opening = a["opening_balance"]?.double, let closing = a["closing_balance"]?.double, !rows.isEmpty {
                let net = rows.reduce(0.0) { $0 + ($1["direction"]?.string == "in" ? 1 : -1) * abs($1["amount"]?.double ?? 0) }
                if abs(opening + net - closing) > 1 { out.append("\(ref ?? "account"): opening + money in − money out ≠ closing") }
            }
            // The running balance, row by row (either order, as some banks list newest first).
            var broken = 0
            for i in 1..<max(rows.count, 1) where i < rows.count {
                guard let prev = rows[i - 1]["balance_after"]?.double, let cur = rows[i]["balance_after"]?.double,
                      let amt = rows[i]["amount"]?.double.map(abs), let prevAmt = rows[i - 1]["amount"]?.double.map(abs) else { continue }
                let up = rows[i]["direction"]?.string == "in"
                let ok = abs((up ? prev + amt : prev - amt) - cur) < 1
                let prevUp = rows[i - 1]["direction"]?.string == "in"
                let okReverse = abs((prevUp ? cur + prevAmt : cur - prevAmt) - prev) < 1
                if !ok && !okReverse { broken += 1 }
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
