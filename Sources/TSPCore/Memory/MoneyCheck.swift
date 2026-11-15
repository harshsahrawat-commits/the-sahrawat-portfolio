import Foundation

/// The second guard on what a note may say (the memory plan, "Never in a note"). AmountGuard runs first; only when it
/// passes does one small call to Haiku 5.5 read the note's wording, why and why-not (nothing else) and say whether any
/// of them holds a money amount. It fails closed: an error, a refusal, a timeout, an answer it can't read or a paused
/// guard all refuse the save. Each call goes on the cost meter, failed tries included.
public struct MoneyCheck: Sendable {
    /// Who is saving: the assistant, or Harsh on the memory page, whose edits are still checked while spending is paused.
    public enum Origin: Sendable { case assistant, page }

    /// Haiku 5.5 at low effort, priced as ModelMix.haiku ($0.10 in and $0.50 out per million tokens, five times that
    /// for a prompt over 100,000 tokens; Anthropic's pricing page, 2026-11-15).
    static let choice: ModelChoice = { var c = ModelMix.haiku; c.effort = "low"; return c }()
    static let purpose = "memory_check"

    let call: ClaudeCall
    let db: SQLRunner
    let timeout: TimeInterval
    let guardCheck: @Sendable () async throws -> Void

    /// The real check, with the app's Claude key. `guardCheck` is shaped like the assistant's beforeEachRequest: it throws
    /// to stop a request (the spending guards, build step 6). Until those exist it allows every check.
    public init(secrets: SecretStore, db: SQLRunner, guardCheck: @escaping @Sendable () async throws -> Void = {}) {
        self.init(call: ClaudeOneCall(secrets: secrets), db: db, guardCheck: guardCheck)
    }

    init(call: ClaudeCall, db: SQLRunner, timeout: TimeInterval = 30, guardCheck: @escaping @Sendable () async throws -> Void = {}) {
        self.call = call
        self.db = db
        self.timeout = timeout
        self.guardCheck = guardCheck
    }

    /// Returns quietly when the note holds no money amount; otherwise throws a MemoryError that says why it can't be
    /// saved. `chat` links the call's cost to the chat it came from.
    public func check(wording: String, why: String? = nil, whyNot: String? = nil, origin: Origin = .assistant, chat: Int? = nil) async throws {
        guard ![wording, why, whyNot].compactMap({ $0 }).contains(where: AmountGuard.holdsAmount) else { throw MemoryError.holdsAmount }
        if origin == .assistant {
            do { try await guardCheck() } catch { throw MemoryError.checksPaused }
        }
        let answer: StreamCollector.Answer
        do {
            answer = try await timed(Self.body(wording: wording, why: why, whyNot: whyNot))
        } catch {
            await record((error as? PaidFailure)?.attempts ?? [], chat: chat)
            throw MemoryError.couldNotCheck
        }
        await record(answer.attempts(chosen: Self.choice.id), chat: chat)
        guard answer.stopReason == "end_turn", let verdict = JSONValue.parse(answer.text),
              case .bool(let found)? = verdict["has_money_amount"], let field = verdict["field"]?.string,
              Self.fields.contains(field) else {
            throw MemoryError.couldNotCheck
        }
        if found { throw MemoryError.holdsAmount }
        // "No amount" while naming a field contradicts itself, so it isn't taken as a pass.
        if field != "none" { throw MemoryError.couldNotCheck }
    }

    static let fields = ["wording", "why", "why_not", "none"]

    /// The request: only the three fields, with any email address hidden (as in every tool answer), no thinking, low
    /// effort and a small JSON answer. No temperature, no prefill, no fallback (Haiku 5.5 has none).
    static func body(wording: String, why: String?, whyNot: String?) -> JSONValue {
        let fields: JSONValue = ["wording": .string(MemoryTools.clean(wording)), "why": .text(why.map(MemoryTools.clean)),
                                 "why_not": .text(whyNot.map(MemoryTools.clean))]
        return [
            "model": .string(choice.id),
            "max_tokens": 1024,
            "stream": true,
            "thinking": ["type": "disabled"],
            "output_config": ["effort": .string(choice.effort), "format": ["type": "json_schema", "schema": schema]],
            "system": .string(instructions),
            "messages": [["role": "user", "content": .string(fields.encodedString())]],
        ]
    }

    static let schema: JSONValue = [
        "type": "object",
        "properties": [
            "has_money_amount": ["type": "boolean"],
            "field": ["type": "string", "enum": .array(fields.map(JSONValue.string))],
        ],
        "required": ["has_money_amount", "field"],
        "additionalProperties": false,
    ]

    static let instructions = """
    You check one note that a family's finance app keeps for its assistant. The note is a JSON object with the fields \
    wording, why and why_not. Say whether any field states a money amount: a sum of money in any form, in digits or in \
    words, with or without a currency (for example: 5000 a month, fifty thousand, two lakh, 1.5 crore, Rs 500). Years, \
    dates, ages, counts, percentages and interest rates are not money amounts. In field, name the first field that \
    holds one, or none.
    """

    /// The request with a time limit. When the time runs out the request is stopped, and what it had spent so far comes
    /// with the error, so it still counts.
    func timed(_ body: JSONValue) async throws -> StreamCollector.Answer {
        let call = self.call, timeout = self.timeout
        return try await withThrowingTaskGroup(of: StreamCollector.Answer?.self) { group in
            group.addTask { try await call.send(body) }
            group.addTask { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)); return nil }
            do {
                if let first = try await group.next(), let answer = first {
                    group.cancelAll()
                    return answer
                }
            } catch {
                group.cancelAll()
                throw error
            }
            group.cancelAll()
            // What the stopped request had spent, or its whole answer if it came just as the time ran out, still counts.
            var spent: [ReadResult.Attempt] = []
            while let result = await group.nextResult() {
                switch result {
                case .success(let late?): spent += late.attempts(chosen: Self.choice.id)
                case .failure(let paid as PaidFailure): spent += paid.attempts
                default: break
                }
            }
            throw PaidFailure(error: .http(0, "The money check took too long."), attempts: spent)
        }
    }

    /// Puts the call's cost on the meter, under its own purpose. A cost that can't be written doesn't change the answer.
    func record(_ attempts: [ReadResult.Attempt], chat: Int?) async {
        for a in attempts {
            let model = ModelMix.answering(a.model, chosen: Self.choice)
            try? await db.execute("""
                insert into ai_costs (purpose, model, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, dollars, chat_id)
                values ($1, $2, $3, $4, $5, $6, $7, (select id from chats where id = $8))
                """, [.text(Self.purpose), .text(a.model ?? Self.choice.id), .int(a.usage.input), .int(a.usage.output), .int(a.usage.cacheRead),
                      .int(a.usage.cacheWrite), .double(model.cost(a.usage)), .opt(chat)])
        }
    }
}

/// One request to the Messages API, its streamed answer gathered. Tests use a stand-in that never leaves the Mac.
protocol ClaudeCall: Sendable {
    func send(_ body: JSONValue) async throws -> StreamCollector.Answer
}

/// The real request, through the same door as statement reading and the assistant (ClaudeClient.open): the key read
/// from the keychain for the call, redirects refused. One try; a failure part way brings the tokens it had spent.
struct ClaudeOneCall: ClaudeCall {
    let secrets: SecretStore

    func send(_ body: JSONValue) async throws -> StreamCollector.Answer {
        let key = try ClaudeClient.key(secrets)
        var collector = StreamCollector()
        do {
            let bytes = try await ClaudeClient.open(body, key: key, betas: [], session: ClaudeAssistantClient.sharedSession)
            for try await line in bytes.lines { try collector.take(line) }
            return collector.answer
        } catch {
            throw ClaudeAssistantClient.withSpent(error, collector.model == nil ? [] : collector.answer.attempts(chosen: MoneyCheck.choice.id))
        }
    }
}
