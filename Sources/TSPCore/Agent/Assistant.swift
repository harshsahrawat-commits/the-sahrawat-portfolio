import Foundation

/// The assistant's conversation engine (the AI agent build plan, step 4): it sends a question to Claude with the
/// assistant's tools, runs the tools Claude asks for on the Mac, and saves the chat.
///
/// A chat only grows. Every message is saved exactly as sent or received and never changed, because Claude checks that
/// its earlier reasoning comes back unchanged. Notes from the app (today's date, the page a question was asked on, that
/// figures changed) are added as short system messages in the chat, never by editing the fixed start or an old message.
///
/// Messages are saved only in states Claude accepts as the end of a chat, so a failure part way never leaves a chat
/// that can't be continued: a question with its notes is saved together with the first answer to it, a tool request
/// together with its results, and a note waits for the answer that follows it. If a request fails, is cut off, or
/// Claude declines or says nothing, that step's messages are not saved; what it cost is.
public struct Assistant: Sendable {
    public struct Limits: Sendable {
        /// Rounds of tools one question may use (the plan, section 7).
        public var rounds = 10
        /// The longest one answer may be, reasoning included.
        public var maxTokens = 16_000
        public var thinkHarderMaxTokens = 32_000
        public init() {}
    }

    public struct Question: Sendable {
        public var text: String
        /// Which page the question was asked on, whose figures were showing and which item was open (step 5a).
        public var pageNote: String?
        /// "Think harder": this one question goes to the stronger model.
        public var thinkHarder: Bool
        /// For a new chat: the page it began on (nil in Your Chats) and whose figures were showing.
        public var page: String?
        public var person: Int?

        public init(_ text: String, pageNote: String? = nil, thinkHarder: Bool = false, page: String? = nil, person: Int? = nil) {
            self.text = text
            self.pageNote = pageNote
            self.thinkHarder = thinkHarder
            self.page = page
            self.person = person
        }
    }

    public enum Ending: String, Sendable {
        case answered
        /// The answer reached its length limit.
        case cutShort
        /// Claude declined to answer. Nothing of that step is saved.
        case declined
        /// Claude ended without a word or a tool request. Nothing of that step is saved.
        case noAnswer
        /// The question used all its rounds of tools.
        case roundLimit
    }

    public struct Outcome: Sendable {
        /// The chat; nil only when Claude declined or didn't answer the first question of a new chat, which saves nothing.
        public var chat: Int?
        /// The words of the final answer (empty when it was declined or had none).
        public var answer: String
        public var ending: Ending
        public var rounds: Int
        /// What the question cost, in US dollars.
        public var dollars: Double
    }

    public let engine: Engine
    let model: AssistantModel
    let tools: ToolRunner
    let instructions: String
    /// The notes the assistant remembers, for the fixed start (the memory plan fills this; empty until then).
    let memory: @Sendable () async -> String
    let today: @Sendable () -> String
    public let limits: Limits
    /// Runs before every request. The spending guards (step 6) stop a request by throwing here.
    let beforeEachRequest: @Sendable () async throws -> Void

    public init(engine: Engine, model: AssistantModel? = nil, tools: [AgentTool] = ReadTools.all + ChangeTools.all,
                instructions: String = AssistantInstructions.text, memory: @escaping @Sendable () async -> String = { "" },
                today: @escaping @Sendable () -> String = { Dates.today() }, limits: Limits = Limits(),
                beforeEachRequest: @escaping @Sendable () async throws -> Void = {}) {
        self.engine = engine
        self.model = model ?? ClaudeAssistantClient(secrets: engine.secrets)
        self.tools = ToolRunner(tools: tools)
        self.instructions = instructions
        self.memory = memory
        self.today = today
        self.limits = limits
        self.beforeEachRequest = beforeEachRequest
    }

    var db: DB { engine.db }

    /// Asks a question, in a chat or in a new one when `chat` is nil. `onText` gets the answer's words as they arrive.
    ///
    /// One question at a time in a chat: a second one while the first is still being answered is refused, so the two
    /// never mix. If the question fails after a new chat was made for it, the error is an `AskFailure` naming that chat.
    /// A question that is stopped ends with a plain `CancellationError` either way.
    public func ask(_ question: Question, in chat: Int? = nil, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Outcome {
        let progress = Progress()
        defer { progress.claimed.forEach(ChatsInUse.shared.release) }
        if let chat {
            guard ChatsInUse.shared.claim(chat) else { throw AssistantError.chatBusy }
            progress.claimed.append(chat)
        }
        do {
            return try await answer(question, in: chat, progress: progress, onText: onText)
        } catch {
            // A question Harsh stopped ends the same quiet way, whether or not a new chat was made for it.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if chat == nil, let made = progress.chat { throw AskFailure(chat: made, underlying: error) }
            throw error
        }
    }

    /// The chat a question is in, once it has one, and the chats it holds for itself.
    final class Progress: @unchecked Sendable {
        var chat: Int?
        var claimed: [Int] = []
    }

    func answer(_ question: Question, in chat: Int?, progress: Progress, onText: @escaping @Sendable (String) -> Void) async throws -> Outcome {
        let text = question.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AssistantError.emptyQuestion }
        let day = today()
        // The change history's position as the question starts: saved with the chat, so a change made while this
        // question is answered is noted before the next one.
        let version = try await dataVersion()
        var chatId = chat
        var history: [ChatMessage] = []
        var notes: [String] = []
        if let chat {
            struct Row: Decodable { let dataVersion: Int? }
            guard let row = try await db.row(Row.self, "select data_version from chats where id = $1", [.int(chat)]) else {
                throw AssistantError.chatGone
            }
            history = try await messages(in: chat)
            if let seen = row.dataVersion, version > seen { notes.append(AssistantInstructions.figuresChanged) }
        }
        if Self.lastDate(in: history) != day { notes.insert(AssistantInstructions.dateNote(day), at: 0) }
        if let page = question.pageNote?.trimmingCharacters(in: .whitespacesAndNewlines), !page.isEmpty { notes.append(page) }
        var pending: [ChatMessage] = [.user(text)]
        if !notes.isEmpty { pending.append(.system(notes.joined(separator: "\n"))) }

        let choice = question.thinkHarder ? ModelMix.thinkHarder : ModelMix.assistant
        let purpose = question.thinkHarder ? "think_harder" : "question"
        let maxTokens = question.thinkHarder ? limits.thinkHarderMaxTokens : limits.maxTokens
        let system = [instructions, await memory()]
        let definitions = tools.tools.map(\.definition)
        var costs: [Cost] = []
        var rounds = 0
        var dollars = 0.0

        func keep(_ saved: Int) {
            if chatId == nil, ChatsInUse.shared.claim(saved) { progress.claimed.append(saved) }
            chatId = saved
            progress.chat = saved
        }

        while true {
            // Stopped between rounds (the last round was saved): nothing more is asked.
            if Task.isCancelled { throw CancellationError() }
            let reply: AssistantReply
            do {
                try await beforeEachRequest()
                let request = AssistantRequest(model: choice, system: system, tools: definitions, messages: history + pending, maxTokens: maxTokens)
                reply = try await model.reply(request, onText: onText)
            } catch {
                // A try that failed after spending tokens brings them with the error; they are billed, so they count.
                if let paid = error as? PaidFailure { costs += paid.attempts.map { Cost($0, purpose: purpose, chosen: choice) } }
                await recordAnyway(costs, chat: chatId)
                // A question Harsh stopped ends quietly, not as "Claude could not be reached".
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
            for attempt in reply.attempts {
                let cost = Cost(attempt, purpose: purpose, chosen: choice)
                costs.append(cost)
                dollars += cost.dollars
            }
            let message = ChatMessage(role: "assistant", content: reply.content, model: reply.model)
            let uses = message.toolUses
            // Only a whole answer with something in it is saved. One that stopped without saying why was cut off on the
            // way; a declined one, or one with no words and no tool request, would be refused if sent back.
            guard let stop = reply.stopReason else {
                await recordAnyway(costs, chat: chatId)
                throw AssistantError.cutOff
            }
            if stop == "refusal" || (message.text.isEmpty && uses.isEmpty) {
                try await record(costs, chat: chatId)
                let ending: Ending = stop == "refusal" ? .declined : Self.cutShort.contains(stop) ? .cutShort : .noAnswer
                return Outcome(chat: chatId, answer: "", ending: ending, rounds: rounds, dollars: dollars)
            }
            pending.append(message)
            if uses.isEmpty {
                keep(try await save(&pending, into: &history, chat: chatId, version: version, question: question, costs: &costs))
                return Outcome(chat: chatId, answer: message.text, ending: Self.cutShort.contains(stop) ? .cutShort : .answered,
                               rounds: rounds, dollars: dollars)
            }
            // A question stopped before its tools run changes nothing: this round isn't saved, and its cost still counts.
            if Task.isCancelled {
                await recordAnyway(costs, chat: chatId)
                throw CancellationError()
            }
            rounds += 1
            let over = rounds > limits.rounds
            let changes = ChangeRecorder()
            let context = AgentContext(engine: engine, today: day, transcript: history + pending, changes: changes)
            let results = over
                ? uses.map { Self.result(id: $0["id"]?.string ?? "", ToolResult(content: "No more tools run for this question.", isError: true)) }
                : await run(uses, broken: reply.brokenInputs, context: context)
            pending.append(ChatMessage(role: "user", content: results))
            if rounds == limits.rounds { pending.append(.system(AssistantInstructions.lastRound(limits.rounds))) }
            keep(try await save(&pending, into: &history, chat: chatId, version: version, question: question, costs: &costs,
                                changes: changes.batches))
            if over { return Outcome(chat: chatId, answer: message.text, ending: .roundLimit, rounds: limits.rounds, dollars: dollars) }
        }
    }

    /// Stop reasons that mean the answer reached a length limit.
    static let cutShort: Set<String> = ["max_tokens", "model_context_window_exceeded", "pause_turn"]

    /// A chat's messages, in order, exactly as saved.
    public func messages(in chat: Int) async throws -> [ChatMessage] {
        try await db.rows(ChatMessage.self, "select role, content, model from chat_messages where chat_id = $1 order by seq", [.int(chat)])
    }

    /// A saved message with its id, for showing a chat: a change card goes after the message that asked for it.
    public struct SavedMessage: Decodable, Identifiable, Sendable {
        public let id: Int
        public let role: String
        public let content: [JSONValue]
        public var message: ChatMessage { ChatMessage(role: role, content: content) }
    }

    public func savedMessages(in chat: Int) async throws -> [SavedMessage] {
        try await db.rows(SavedMessage.self, "select id::int as id, role, content from chat_messages where chat_id = $1 order by seq", [.int(chat)])
    }

    /// A change the assistant made in a chat, for its card: what changed, why, and whether it has been undone.
    public struct ChatChange: Decodable, Identifiable, Sendable {
        public let id: Int          // the change's batch
        public let messageId: Int?
        public let label: String
        public let reason: String?
        /// The batch is itself an undo of an earlier change.
        public let isUndo: Bool
        public let undone: Bool
    }

    public func changes(in chat: Int) async throws -> [ChatChange] {
        try await db.rows(ChatChange.self, """
        select a.batch_id::int as id, a.message_id::int as message_id, b.label, a.reason, b.source = 'undo' as is_undo,
               b.undone_at is not null as undone
        from assistant_changes a join batches b on b.id = a.batch_id where a.chat_id = $1 order by a.batch_id
        """, [.int(chat)])
    }

    /// The newest chat made since a moment, to pick up a new chat whose question was stopped after it was saved.
    public func newestChat(since: Date) async throws -> Int? {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try await db.scalarInt("select max(id)::int from chats where created_at >= $1::timestamptz", [.text(stamp.string(from: since))])
    }

    /// Runs the tools Claude asked for, all at once, and returns their results in the order they were asked for, for one
    /// message back. A request whose input didn't arrive whole is answered with an error and not run.
    func run(_ uses: [JSONValue], broken: Set<String>, context: AgentContext) async -> [JSONValue] {
        let tools = self.tools
        func one(_ use: JSONValue) async -> JSONValue {
            let id = use["id"]?.string ?? ""
            let result = broken.contains(id)
                ? ToolResult(content: "The request's input didn't arrive whole. Send it again.", isError: true)
                : await tools.run(use["name"]?.string ?? "", input: use["input"] ?? [:], context: context)
            return Self.result(id: id, result)
        }
        // A round that changes anything runs its requests one at a time, in the order asked.
        if uses.contains(where: { tools.tool($0["name"]?.string ?? "")?.changes == true }) {
            var out: [JSONValue] = []
            for use in uses { out.append(await one(use)) }
            return out
        }
        return await withTaskGroup(of: (Int, JSONValue).self) { group in
            for (index, use) in uses.enumerated() {
                group.addTask { (index, await one(use)) }
            }
            var out = [JSONValue](repeating: .null, count: uses.count)
            for await (index, result) in group { out[index] = result }
            return out
        }
    }

    static func result(id: String, _ r: ToolResult) -> JSONValue {
        var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(id), "content": .string(r.content)]
        if r.isError { block["is_error"] = true }
        return .object(block)
    }

    /// Saves what can be saved: every waiting message up to the last one that isn't a note, with the costs so far, in one
    /// transaction, and moves them to the chat's history for the next request. A new chat is made here, with its first
    /// saved messages. Returns the chat.
    func save(_ pending: inout [ChatMessage], into history: inout [ChatMessage], chat: Int?, version: Int, question: Question,
              costs: inout [Cost], changes: [Int] = []) async throws -> Int {
        let count = (pending.lastIndex { $0.role != "system" } ?? -1) + 1
        let ready = Array(pending.prefix(count))
        let toRecord = costs
        costs.removeAll()
        let id: Int
        let db = self.db
        let assistant = self
        do {
            // Saved apart from the question's task: if the question is stopped while its tools run, a change they made
            // is still saved with its chat and message, so its card and Undo are there.
            id = try await Task.detached { try await db.transaction { tx -> Int in
                let id: Int
                if let chat {
                    // Held until the transaction ends, so nothing else writes to the chat meanwhile; gone if deleted.
                    try await tx.execute("select id from chats where id = $1 for update", [.int(chat)])
                    guard try await tx.scalarInt("select count(*)::int from chats where id = $1", [.int(chat)]) == 1 else {
                        throw AssistantError.chatGone
                    }
                    id = chat
                } else {
                    id = try await tx.insert("chats", ["started_on_page": .from(question.page), "person_id": .from(question.person)])
                }
                var seq = try await tx.scalarInt("select coalesce(max(seq), 0)::int from chat_messages where chat_id = $1", [.int(id)]) ?? 0
                var asked: Int?
                for m in ready {
                    seq += 1
                    let saved = try await tx.insert("chat_messages", ["chat_id": .number(Double(id)), "seq": .number(Double(seq)), "role": .string(m.role),
                                                                      "content": .array(m.content), "model": .from(m.model)])
                    if m.role == "assistant", !m.toolUses.isEmpty { asked = saved }
                }
                // Each change made this round points to the chat and the message that asked for it, for History.
                for batch in changes {
                    try await tx.execute("update assistant_changes set chat_id = $1, message_id = $2 where batch_id = $3",
                                         [.int(id), .opt(asked), .int(batch)])
                }
                for cost in toRecord { try await assistant.insert(cost, chat: id, into: tx) }
                try await tx.execute("update chats set updated_at = now(), data_version = $2 where id = $1", [.int(id), .int(version)])
                return id
            } }.value
        } catch {
            // Nothing was saved, but the tokens were spent: they still count (with no chat link if the chat is gone).
            await recordAnyway(toRecord, chat: chat)
            throw error
        }
        history += ready
        pending.removeFirst(count)
        return id
    }

    /// Records costs on the way out of a failure, even when the question was stopped (the work runs apart from the
    /// stopped task, so it isn't stopped with it). A failure to record is not reported over the failure itself.
    func recordAnyway(_ costs: [Cost], chat: Int?) async {
        guard !costs.isEmpty else { return }
        let assistant = self
        _ = await Task.detached { try? await assistant.record(costs, chat: chat) }.value
    }

    /// Records what a step cost when its messages aren't saved (a failed request, a declined answer).
    func record(_ costs: [Cost], chat: Int?) async throws {
        guard !costs.isEmpty else { return }
        try await db.transaction { tx in
            for cost in costs { try await insert(cost, chat: chat, into: tx) }
        }
    }

    /// One cost row. The chat link is left empty if the chat was deleted meanwhile, so the cost still counts.
    func insert(_ cost: Cost, chat: Int?, into tx: Tx) async throws {
        try await tx.execute("""
        insert into ai_costs(purpose, model, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, dollars, chat_id)
        values ($1, $2, $3, $4, $5, $6, $7, (select id from chats where id = $8))
        """, [.text(cost.purpose), .text(cost.model), .int(cost.usage.input), .int(cost.usage.output), .int(cost.usage.cacheRead),
              .int(cost.usage.cacheWrite), .double(cost.dollars), .opt(chat)])
    }

    /// The change history's latest position.
    func dataVersion() async throws -> Int {
        try await db.scalarInt("select coalesce(max(id), 0)::bigint from change_log") ?? 0
    }

    /// The date in the chat's latest date note.
    static func lastDate(in history: [ChatMessage]) -> String? {
        for m in history.reversed() where m.role == "system" {
            for line in m.text.split(separator: "\n") where line.hasPrefix(AssistantInstructions.datePrefix) {
                return String(line.dropFirst(AssistantInstructions.datePrefix.count).prefix(10))
            }
        }
        return nil
    }

    struct Cost: Sendable {
        var purpose: String
        var model: String
        var usage: TokenUsage
        var dollars: Double

        init(purpose: String, model: String, usage: TokenUsage, dollars: Double) {
            self.purpose = purpose
            self.model = model
            self.usage = usage
            self.dollars = dollars
        }

        /// One model's turn at a request, priced at that model's own rates.
        init(_ attempt: ReadResult.Attempt, purpose: String, chosen: ModelChoice) {
            self.init(purpose: purpose, model: attempt.model ?? chosen.id, usage: attempt.usage,
                      dollars: ModelMix.answering(attempt.model, chosen: chosen).cost(attempt.usage))
        }
    }
}

public enum AssistantError: Error, LocalizedError, Equatable {
    case emptyQuestion
    case chatGone
    case chatBusy
    case cutOff

    public var errorDescription: String? {
        switch self {
        case .emptyQuestion: "Type a question first."
        case .chatGone: "This chat has been deleted."
        case .chatBusy: "This chat is still answering your last question."
        case .cutOff: "Claude's answer stopped part way. Try again."
        }
    }
}

/// A question that failed after a new chat was made for it: the chat holds what was saved before the failure.
public struct AskFailure: Error, LocalizedError {
    public let chat: Int
    public let underlying: Error
    public var errorDescription: String? { underlying.localizedDescription }
}

/// The chats with a question being answered right now, so a second question in the same chat waits its turn.
final class ChatsInUse: @unchecked Sendable {
    static let shared = ChatsInUse()
    private let lock = NSLock()
    private var ids = Set<Int>()

    func claim(_ id: Int) -> Bool { lock.withLock { ids.insert(id).inserted } }
    func release(_ id: Int) { lock.withLock { _ = ids.remove(id) } }
}
