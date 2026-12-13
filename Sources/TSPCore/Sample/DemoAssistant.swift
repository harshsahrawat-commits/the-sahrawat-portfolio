import Foundation

/// The assistant's stand-in for the made-up sample family and for checks on the family's own figures (FamilyFile): it
/// answers from a short script on the Mac and never reaches Claude, so the Ask tab can be tried, and checked, without a
/// key and without spending anything. It looks things up with the real read tools and makes real changes with the real
/// change tools, on the records open in that run, so its words name no particular family.
public struct DemoAssistant: AssistantModel {
    public init() {}

    /// The assistant's tools for the sample family. The money check that guards a note is a stand-in too: the Mac's own
    /// checks still refuse amounts and secrets, and nothing is sent to Claude.
    public static var tools: [AgentTool] {
        Assistant.tools(check: { MoneyCheck(call: DemoMoneyCall(), db: $0.engine.db) }, research: { ResearchRoom(db: $0.engine.db, call: DemoResearchCall(), wider: WiderSearch(db: $0.engine.db, secrets: $0.engine.secrets, call: DemoWiderCall())) })
    }

    /// The money check for the sample family's memory page: the stand-in, after the Mac's own checks. `delay` makes it
    /// take that many seconds, for trying the edit box while it says "Checking…".
    public static func moneyCheck(db: SQLRunner, delay: Double = 0) -> MoneyCheck { MoneyCheck(call: DemoMoneyCall(delay: delay), db: db) }

    /// The writer of a new chat's short title for the sample family: a stand-in that picks a few plain words out of the
    /// question on the Mac, so the chat list can be tried, and checked, without a key and without spending anything.
    public static func titler(db: SQLRunner, guardCheck: @escaping @Sendable () async throws -> Void = {}) -> ChatTitler {
        ChatTitler(call: DemoTitleCall(), db: db, guardCheck: guardCheck)
    }

    public func reply(_ request: AssistantRequest, onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply {
        let last = request.messages.last { $0.role != "system" }
        let asked = request.messages.last { $0.role == "user" && !$0.text.isEmpty }?.text ?? ""
        let question = asked.lowercased()
        let round = request.messages.count
        if let results = last, results.role == "user", let answer = results.content.first(where: { $0["type"]?.string == "tool_result" }) {
            let text = answer["content"]?.string ?? ""
            // A note the app refused: say so, and why.
            if answer["is_error"] == true, results.content.count == 1, question.hasPrefix("remember") {
                return try await say("That wasn't saved: \(text) (This is a stand-in assistant, not Claude.)", onText)
            }
            // A news look-up for something not in TSP: offer the watchlist first, as Claude is told to.
            if answer["is_error"] == true, text.contains("isn't in TSP yet") {
                return try await say("That isn't in TSP yet, so I can't look up news on it. Shall I add it to your watchlist first? (This is a stand-in assistant, not Claude.)", onText)
            }
            // "Remove ... from the watchlist": after looking the watchlist up, ask to remove its first item.
            if question.contains("remove"), question.contains("watchlist"), let items = JSONValue.parse(text)?["items"]?.array,
               let item = items.first(where: { question.contains(($0["name"]?.string ?? "\u{0}").lowercased()) }) ?? items.first,
               let id = item["id"]?.double {
                return Self.use("change_watchlist", ["action": "remove", "id": .number(id), "reason": "You asked me to remove it"], round: round)
            }
            return try await say(Self.summary(of: text), onText)
        }
        // A typed "yes" or "no" on its own: the app's question is answered with its buttons, not in words.
        let words = question.split { !$0.isLetter }.joined(separator: " ")
        if ["yes", "no", "ok", "okay", "haan", "sure", "yes please", "yes do it", "go ahead", "no thanks"].contains(words) {
            return try await say("To answer the app's question, press Yes or No on its card. Typing here doesn't change anything. (This is a stand-in assistant, not Claude.)", onText)
        }
        // A question that starts "Remember (that) ..." saves what follows as a note; "remember" elsewhere is an ordinary
        // question. The match is made in the question as typed, so the cut is always in the right place.
        let typed = asked.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = typed.range(of: #"^remember( that)?\s+"#, options: [.regularExpression, .caseInsensitive]) {
            let rest = typed[range.upperBound...]
            if !rest.isEmpty && rest.lowercased() != "that" {
                return Self.use("save_note", ["wording": .string(rest.prefix(1).uppercased() + rest.dropFirst()), "kind": "fact"], round: round)
            }
        }
        // A question that starts "Forget (that) ..." asks to delete the note it names, found among the notes in view (the
        // memory slot at the fixed start). The app then holds it for a Yes or No, as with Claude.
        if let range = typed.range(of: #"^forget( that)?\s+"#, options: [.regularExpression, .caseInsensitive]) {
            let named = typed[range.upperBound...].lowercased()
            // Each note's line is "- Note 12 · Household · fact · true from … · written by you: <its words>"; only its
            // words are matched.
            for line in (request.system.last ?? "").split(separator: "\n") where line.hasPrefix("- Note ")
                && (line.split(separator: ":", maxSplits: 1).last.map { $0.lowercased().contains(named) } ?? false) {
                if let id = Int(line.dropFirst("- Note ".count).prefix(while: \.isNumber)) {
                    return Self.use("delete_note", ["note_id": .number(Double(id))], round: round)
                }
            }
        }
        if question.contains("remove") && question.contains("watchlist") {
            return Self.use("find_records", ["kind": "watchlist"], round: round)
        }
        if question.contains("have to pay") {
            return Self.use("find_records", ["kind": "coming_up"], round: round)
        }
        if question.contains("deposit") || question.contains("fd") {
            return Self.use("find_records", ["kind": "deposits"], round: round)
        }
        // "Any news on Infosys?": a look-up through the research room (its sample stand-in), with the name as typed.
        if let range = typed.range(of: #"news (on|about|for) "#, options: [.regularExpression, .caseInsensitive]) {
            let name = typed[range.upperBound...].split(whereSeparator: { "?.!".contains($0) }).first.map(String.init)?
                .replacingOccurrences(of: #"\s+(this|today|lately|recently).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: .whitespaces) ?? ""
            return Self.use("look_up_news", ["names": [.string(name)], "topic": "latest"], round: round)
        }
        if question.contains("watch") {
            return Self.use("change_watchlist", ["action": "add", "kind": "share", "name": "Example Share", "code": "EXMPL.NS",
                                                 "reason": "You asked me to watch it"], round: round)
        }
        return Self.use("overview", [:], round: round)
    }

    static func use(_ tool: String, _ input: JSONValue, round: Int) -> AssistantReply {
        AssistantReply(content: [["type": "tool_use", "id": .string("demo_\(round)"), "name": .string(tool), "input": input]],
                       stopReason: "tool_use", model: "stand-in", attempts: [.init(model: "stand-in", usage: TokenUsage())])
    }

    /// Writes the answer a few words at a time, as Claude's answers arrive.
    func say(_ text: String, _ onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply {
        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
            try await Task.sleep(nanoseconds: 25_000_000)
            onText(String(word) + " ")
        }
        return AssistantReply(content: [["type": "text", "text": .string(text)]], stopReason: "end_turn", model: "stand-in",
                              attempts: [.init(model: "stand-in", usage: TokenUsage())])
    }

    /// One plain line from a tool's answer.
    static func summary(of result: String) -> String {
        let value = JSONValue.parse(result)
        if let answer = value?["answer"]?.string {
            let from = (value?["sources"]?.array ?? []).compactMap { $0["title"]?.string }.joined(separator: "; ")
            let wider = value?["wider_web"]?.string.map { " \($0)" } ?? ""
            return "From a news look-up: \(answer)\(from.isEmpty ? "" : " Source: \(from).")\(wider) (This is a stand-in assistant, not Claude.)"
        }
        if value?["held"] == true, let question = value?["question"]?.string {
            return "The app is asking you below: \(question) Press Yes or No. (This is a stand-in assistant, not Claude.)"
        }
        if value?["saved"] == true {
            return "I've noted that. You can see it below. (This is a stand-in assistant, not Claude.)"
        }
        if value?["changed"] == true, let what = value?["what"]?.string {
            return "Done. \(what) You can undo it with the button below. (This is a stand-in assistant, not Claude.)"
        }
        if value?["kind"] == "deposits", let items = value?["items"]?.array {
            let next = items.filter { $0["matured"] != true }.min { ($0["maturity"]?.string ?? "9") < ($1["maturity"]?.string ?? "9") }
            let when = next.flatMap { n in n["maturity"]?.string.map { "\(n["bank"]?.string ?? "A deposit") matures next, on \(Dates.long($0))." } }
            return "The family has \(items.count) fixed deposit\(items.count == 1 ? "" : "s"). \(when ?? "") (This is a stand-in assistant, not Claude.)"
        }
        if value?["kind"] == "coming_up", let items = value?["items"]?.array {
            return "\(items.count) date\(items.count == 1 ? " is" : "s are") coming up in the next 60 days, on Home under Coming up. (This is a stand-in assistant, not Claude.)"
        }
        if let net = value?["net_worth"]?.double {
            return "The family is worth \(Money.full(net)) today, after what it owes. (This is a stand-in assistant, not Claude.)"
        }
        return "I looked that up, but I'm only a stand-in, so I can't say more."
    }
}

/// The sample family's stand-in for Haiku's chat title: the first four words of the question that aren't everyday filler,
/// the first one capitalised ("Which deposits mature in the next 90 days?" becomes "Deposits mature 90 days"). It never
/// leaves the Mac and costs nothing.
struct DemoTitleCall: ClaudeCall {
    static let filler: Set<String> = [
        "a", "an", "the", "of", "to", "for", "in", "on", "at", "and", "or", "with", "from", "about", "is", "are", "was", "were",
        "do", "does", "did", "i", "we", "me", "us", "my", "our", "we're", "i'm", "what", "what's", "which", "how", "when", "can",
        "could", "will", "would", "have", "has", "had",
        "should", "next", "this", "that", "any", "it", "please", "tell", "show", "give",
    ]

    func send(_ body: JSONValue) async throws -> StreamCollector.Answer {
        let asked = JSONValue.parse(body["messages"]?.array?.first?["content"]?.string ?? "")?["question"]?.string ?? ""
        let words = asked.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty && !Self.filler.contains($0.lowercased()) }
            .prefix(4)
        let title = words.joined(separator: " ")
        let text = JSONValue.object(["title": .string(title.prefix(1).uppercased() + title.dropFirst())]).encodedString()
        return StreamCollector.Answer(text: text, usage: TokenUsage(), model: "stand-in", stopReason: "end_turn")
    }
}

/// The sample family's stand-in for the Haiku money check: it finds no amount and no secret, so only the Mac's own checks
/// decide. It never leaves the Mac.
struct DemoMoneyCall: ClaudeCall {
    var delay: Double = 0

    func send(_ body: JSONValue) async throws -> StreamCollector.Answer {
        // The answer comes after the delay even when the check is stopped meanwhile, the hardest case for a cancel.
        if delay > 0 { await Task.detached { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }.value }
        return StreamCollector.Answer(text: #"{"has_money_amount": false, "has_secret": false, "field": "none"}"#, usage: TokenUsage(),
                               model: "stand-in", stopReason: "end_turn")
    }
}
