import Foundation

/// The assistant's stand-in for the made-up sample family: it answers from a short script on the Mac and never reaches
/// Claude, so the Ask tab can be tried, and checked, without a key and without spending anything. It looks things up
/// with the real read tools and makes real changes with the real change tools, on the sample family's own records.
public struct DemoAssistant: AssistantModel {
    public init() {}

    public func reply(_ request: AssistantRequest, onText: @escaping @Sendable (String) -> Void) async throws -> AssistantReply {
        let last = request.messages.last { $0.role != "system" }
        let question = (request.messages.last { $0.role == "user" && !$0.text.isEmpty }?.text ?? "").lowercased()
        let round = request.messages.count
        if let results = last, results.role == "user", let answer = results.content.first(where: { $0["type"]?.string == "tool_result" }) {
            let text = answer["content"]?.string ?? ""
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
            return try await say("To answer the app's question, press Yes or No on its card. Typing here doesn't change anything. (This is the sample family's stand-in assistant, not Claude.)", onText)
        }
        if question.contains("remove") && question.contains("watchlist") {
            return Self.use("find_records", ["kind": "watchlist"], round: round)
        }
        if question.contains("deposit") || question.contains("fd") {
            return Self.use("find_records", ["kind": "deposits"], round: round)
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
        if value?["held"] == true, let question = value?["question"]?.string {
            return "The app is asking you below: \(question) Press Yes or No. (This is the sample family's stand-in assistant, not Claude.)"
        }
        if value?["changed"] == true, let what = value?["what"]?.string {
            return "Done. \(what) You can undo it with the button below. (This is the sample family's stand-in assistant, not Claude.)"
        }
        if value?["kind"] == "deposits", let items = value?["items"]?.array {
            let next = items.filter { $0["matured"] != true }.min { ($0["maturity"]?.string ?? "9") < ($1["maturity"]?.string ?? "9") }
            let when = next.flatMap { n in n["maturity"]?.string.map { "\(n["bank"]?.string ?? "A deposit") matures next, on \(Dates.long($0))." } }
            return "The sample family has \(items.count) fixed deposit\(items.count == 1 ? "" : "s"). \(when ?? "") (This is the sample family's stand-in assistant, not Claude.)"
        }
        if let net = value?["net_worth"]?.double {
            return "The sample family is worth \(Money.full(net)) today, after what it owes. (This is the sample family's stand-in assistant, not Claude.)"
        }
        return "I looked that up, but I'm only the sample family's stand-in, so I can't say more."
    }
}
