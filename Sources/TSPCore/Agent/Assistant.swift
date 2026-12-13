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
        /// The question began from "Ask about this" on a news card, so it quotes words from the web.
        public var fromNews: Bool

        public init(_ text: String, pageNote: String? = nil, thinkHarder: Bool = false, page: String? = nil, person: Int? = nil,
                    fromNews: Bool = false) {
            self.text = text
            self.pageNote = pageNote
            self.thinkHarder = thinkHarder
            self.page = page
            self.person = person
            self.fromNews = fromNews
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
        /// What answering the question cost, in US dollars. The memory checks a question makes are on the cost meter
        /// under their own purpose, not in this figure.
        public var dollars: Double
        /// The "Noted: …" lines of notes saved, changed or ended while answering, in order, for the chat to show.
        public var noted: [String] = []
    }

    public let engine: Engine
    let model: AssistantModel
    let tools: ToolRunner
    let instructions: String
    /// The notes the assistant remembers, for the fixed start (the memory plan fills this; empty until then).
    let memory: @Sendable () async -> String
    let today: @Sendable () -> String
    public let limits: Limits
    /// Writes a new chat's short title after its first answer (`titleNewChat`).
    let titler: ChatTitler
    /// Runs before every request. The spending guards (step 6) stop a request by throwing here.
    let beforeEachRequest: @Sendable () async throws -> Void

    /// `tools` defaults to the standard set, whose memory checks get `beforeEachRequest` as their spending guard;
    /// `memory` defaults to every current note (MemoryTools.slot); `titler` defaults to Haiku, behind the same guard.
    public init(engine: Engine, model: AssistantModel? = nil, tools: [AgentTool]? = nil,
                instructions: String = AssistantInstructions.text, memory: (@Sendable () async -> String)? = nil,
                today: @escaping @Sendable () -> String = { Dates.today() }, limits: Limits = Limits(),
                titler: ChatTitler? = nil, beforeEachRequest: @escaping @Sendable () async throws -> Void = {}) {
        self.engine = engine
        self.model = model ?? ClaudeAssistantClient(secrets: engine.secrets)
        self.tools = ToolRunner(tools: tools ?? Self.standardTools(beforeEachRequest: beforeEachRequest))
        self.instructions = instructions
        self.memory = memory ?? { await MemoryTools.slot(engine, today: today()) }
        self.today = today
        self.limits = limits
        self.titler = titler ?? ChatTitler(secrets: engine.secrets, db: engine.db, guardCheck: beforeEachRequest)
        self.beforeEachRequest = beforeEachRequest
    }

    var db: DB { engine.db }

    /// The tools the assistant is given: reading records, changing and adding them, and its memory. The memory checks that write a
    /// note go through the spending guard (`beforeEachRequest`); Harsh's own edits on the memory page don't.
    public static func standardTools(beforeEachRequest: @escaping @Sendable () async throws -> Void) -> [AgentTool] {
        tools(check: { ctx in MoneyCheck(secrets: ctx.engine.secrets, db: ctx.engine.db, guardCheck: beforeEachRequest) },
              research: { ctx in ResearchRoom(db: ctx.engine.db, secrets: ctx.engine.secrets, guardCheck: beforeEachRequest) })
    }

    /// The same tools, with `check` making the money check and `research` the news look-up's research room (the sample
    /// family's stand-ins pass their own).
    static func tools(check: @escaping @Sendable (AgentContext) -> MoneyCheck,
                      research: @escaping @Sendable (AgentContext) -> ResearchRoom) -> [AgentTool] {
        ReadTools.all + [ResearchTool.lookUpNews(research)] + ChangeTools.all + SaveTools.all + MemoryTools.read + MemoryTools.write(check: check)
            + [MemoryTools.deleteNote]
    }

    /// A chat in which words from the web came in at some point (`WebNews.marked`).
    static func hadWebNews(_ history: [ChatMessage]) -> Bool { WebNews.marked(history) }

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
        var told: [Int] = []
        if let chat {
            struct Row: Decodable { let dataVersion: Int? }
            guard let row = try await db.row(Row.self, "select data_version from chats where id = $1", [.int(chat)]) else {
                throw AssistantError.chatGone
            }
            history = try await messages(in: chat)
            if let seen = row.dataVersion, version > seen { notes.append(AssistantInstructions.figuresChanged) }
            // How Harsh answered the app's Yes or No questions since the assistant last spoke.
            for h in try await heldChanges(in: chat) where !h.told && ["done", "declined", "failed"].contains(h.status) {
                notes.append(AssistantInstructions.heldAnswer(MemoryTools.clean(h.ask), status: h.status, result: h.result))
                told.append(h.id)
            }
        }
        if Self.lastDate(in: history) != day { notes.insert(AssistantInstructions.dateNote(day), at: 0) }
        if let page = question.pageNote?.trimmingCharacters(in: .whitespacesAndNewlines), !page.isEmpty { notes.append(page) }
        // "Ask about this" on a news card: the question quotes web words, so the chat is marked.
        if question.fromNews { notes.append(WebNews.questionNote) }
        var pending: [ChatMessage] = [.user(text)]
        if !notes.isEmpty { pending.append(.system(notes.joined(separator: "\n"))) }

        let choice = question.thinkHarder ? ModelMix.thinkHarder : ModelMix.assistant
        let purpose = question.thinkHarder ? "think_harder" : "question"
        let maxTokens = question.thinkHarder ? limits.thinkHarderMaxTokens : limits.maxTokens
        let system = [instructions, await memory()]
        let definitions = tools.tools.map(\.definition)
        var costs: [Cost] = []
        let tally = ChangeTally()
        // Web news earlier in this chat is still in front of Claude, so every change in the chat waits for a Yes.
        if Self.hadWebNews(history) || question.fromNews { tally.sawWebNews() }
        var rounds = 0
        var dollars = 0.0
        var noted: [String] = []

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
                return Outcome(chat: chatId, answer: "", ending: ending, rounds: rounds, dollars: dollars, noted: noted)
            }
            pending.append(message)
            if uses.isEmpty {
                keep(try await save(&pending, into: &history, chat: chatId, version: version, question: question, costs: &costs, told: &told))
                return Outcome(chat: chatId, answer: message.text, ending: Self.cutShort.contains(stop) ? .cutShort : .answered,
                               rounds: rounds, dollars: dollars, noted: noted)
            }
            // A question stopped before its tools run changes nothing: this round isn't saved, and its cost still counts.
            if Task.isCancelled {
                await recordAnyway(costs, chat: chatId)
                throw CancellationError()
            }
            rounds += 1
            let over = rounds > limits.rounds
            let changes = ChangeRecorder()
            let context = AgentContext(engine: engine, today: day, transcript: history + pending, changes: changes, chat: chatId, tally: tally)
            let results = over
                ? uses.map { Self.result(id: $0["id"]?.string ?? "", ToolResult(content: "No more tools run for this question.", isError: true)) }
                : await run(uses, broken: reply.brokenInputs, context: context)
            let round = ChatMessage(role: "user", content: results)
            // The "Noted: …" lines come from the memory tools' own results, so the chat shows them whether or not Claude
            // repeats them.
            noted += Self.noted(in: [message, round])
            pending.append(round)
            if rounds == limits.rounds { pending.append(.system(AssistantInstructions.lastRound(limits.rounds))) }
            keep(try await save(&pending, into: &history, chat: chatId, version: version, question: question, costs: &costs,
                                changes: changes.batches, held: changes.held, told: &told))
            if over { return Outcome(chat: chatId, answer: message.text, ending: .roundLimit, rounds: limits.rounds, dollars: dollars, noted: noted) }
        }
    }

    /// Stop reasons that mean the answer reached a length limit.
    static let cutShort: Set<String> = ["max_tokens", "model_context_window_exceeded", "pause_turn"]

    // MARK: Your Chats

    /// A chat's first title, from its first question: its first words, made on the Mac when the chat is saved. After the
    /// chat's first answer `titleNewChat` replaces it with Haiku's few words, and keeps it if that can't be done.
    public static func title(for question: String) -> String {
        let words = question.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")
        let short = words.count > 60 ? String(words.prefix(57)) + "..." : words
        return short.isEmpty ? "New chat" : short
    }

    /// Gives a new chat a short title from Haiku, once, after its first answer (see `ChatTitler`): returns the title when
    /// it replaced the first words, and nil when they stay (a spending guard was reached, Claude couldn't be used, or the
    /// chat was renamed meanwhile). It never throws and never changes anything else about the chat.
    @discardableResult
    public func titleNewChat(_ chat: Int, firstQuestion: String) async -> String? {
        await titler.title(chat: chat, firstQuestion: firstQuestion)
    }

    /// What the Ask tab does when a question has finished: a chat's first question, when it was answered, gets its chat a short
    /// title. A question in a chat that already existed, one that got no answer (Claude declined, nothing came back, it was
    /// cut short or failed) and one whose chat was not saved send nothing, and the first words stay. A question that was
    /// stopped is stopped by the title step itself.
    @discardableResult
    public func titleAfterQuestion(chatBefore: Int?, chatAfter: Int?, firstQuestion: String, answered: Bool) async -> String? {
        guard chatBefore == nil, answered, let chat = chatAfter else { return nil }
        return await titleNewChat(chat, firstQuestion: firstQuestion)
    }

    /// A chat in the Your Chats list.
    public struct ChatSummary: Decodable, Identifiable, Sendable {
        public let id: Int
        public let title: String
        /// The page a chat began on in the Ask tab, or nil when begun in Your Chats.
        public let startedOnPage: String?
        public let updatedAt: String
    }

    /// Every chat, newest first.
    public func chats(limit: Int = 200) async throws -> [ChatSummary] {
        try await db.rows(ChatSummary.self, """
        select c.id, coalesce(c.title, 'Chat') as title, c.started_on_page, c.updated_at::text as updated_at
        from chats c where exists (select 1 from chat_messages m where m.chat_id = c.id)
        order by c.updated_at desc, c.id desc limit $1
        """, [.int(limit)])
    }

    public func rename(chat: Int, to title: String) async throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try await db.execute("update chats set title = $2 where id = $1", [.int(chat), .text(String(clean.prefix(80)))])
    }

    /// Deletes a chat for good, after Harsh's one "Delete this chat?" check (Harsh, 2026-11-15). Its messages and its
    /// unanswered questions go with it; changes the assistant made from it stay in History with their reason.
    public func deleteChat(_ chat: Int) async throws {
        guard ChatsInUse.shared.claim(chat) else { throw AssistantError.chatBusy }
        defer { ChatsInUse.shared.release(chat) }
        try await db.execute("delete from chats where id = $1", [.int(chat)])
    }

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
        // A round that changes anything runs its requests one at a time, in the order asked. Once the question is
        // stopped (the app locked), the requests not yet run are answered as not run, so nothing more changes.
        if uses.contains(where: { tools.tool($0["name"]?.string ?? "")?.changes == true }) {
            var out: [JSONValue] = []
            for use in uses {
                if Task.isCancelled {
                    out.append(Self.result(id: use["id"]?.string ?? "", ToolResult(content: "Not run: the question was stopped.", isError: true)))
                } else {
                    out.append(await one(use))
                }
            }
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

    /// The "Noted: …" lines in a run of messages, in order: each successful result of a memory write tool, matched to
    /// its request by id, so no other tool's answer can give one. The Ask tab uses this for a saved chat too.
    public static func noted(in messages: [ChatMessage]) -> [String] {
        let writers: Set<String> = ["save_note", "change_note", "end_note"]
        var asked: Set<String> = []
        var lines: [String] = []
        for m in messages {
            if m.role == "assistant" {
                asked = Set(m.toolUses.filter { writers.contains($0["name"]?.string ?? "") }.compactMap { $0["id"]?.string })
            } else if m.role == "user" {
                for block in m.content where block["type"]?.string == "tool_result" && block["is_error"] != .bool(true) {
                    guard let id = block["tool_use_id"]?.string, asked.contains(id), let text = block["content"]?.string,
                          let line = JSONValue.parse(text)?["noted"]?.string else { continue }
                    lines.append(line)
                }
            }
        }
        return lines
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
              costs: inout [Cost], changes: [Int] = [], held: [Int] = [], told: inout [Int]) async throws -> Int {
        let count = (pending.lastIndex { $0.role != "system" } ?? -1) + 1
        let ready = Array(pending.prefix(count))
        let toRecord = costs
        costs.removeAll()
        let toTell = told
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
                    id = try await tx.insert("chats", ["started_on_page": .from(question.page), "person_id": .from(question.person),
                                                       "title": .string(Assistant.title(for: question.text))])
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
                // So are the changes held for Harsh's Yes or No, so their cards show under that message.
                for h in held {
                    try await tx.execute("update held_changes set chat_id = $1, message_id = $2 where id = $3", [.int(id), .opt(asked), .int(h)])
                }
                for h in toTell { try await tx.execute("update held_changes set told = true where id = $1", [.int(h)]) }
                for cost in toRecord { try await assistant.insert(cost, chat: id, into: tx) }
                try await tx.execute("update chats set updated_at = now(), data_version = $2 where id = $1", [.int(id), .int(version)])
                return id
            } }.value
        } catch {
            // Nothing was saved, but the tokens were spent: they still count (with no chat link if the chat is gone).
            await recordAnyway(toRecord, chat: chat)
            // A question held in this round has no chat to show it in, so it is dropped rather than left waiting unseen.
            for h in held { try? await db.execute("delete from held_changes where id = $1 and chat_id is null", [.int(h)]) }
            throw error
        }
        history += ready
        pending.removeFirst(count)
        told.removeAll()
        return id
    }

    // MARK: Held changes: the app's own Yes or No question

    /// A change held for Harsh's Yes or No, for its card in the Ask tab.
    public struct HeldChange: Decodable, Identifiable, Sendable {
        public let id: Int
        public let messageId: Int?
        /// The question the card asks, such as: Delete the fixed deposit "Test Bank"?
        public let ask: String
        /// waiting, done (he pressed Yes and it was carried out), declined (No), or failed (Yes, but it couldn't be done).
        public let status: String
        public let result: String?
        public let told: Bool
        /// A Yes that was cut off (the app quit part way) and can be answered again.
        public let stuck: Bool
    }

    public func heldChanges(in chat: Int) async throws -> [HeldChange] {
        try await db.rows(HeldChange.self, """
        select id, message_id::int as message_id, ask, status, result, told,
               status = 'releasing' and decided_at < now() - interval '5 minutes' as stuck
        from held_changes where chat_id = $1 order by id
        """, [.int(chat)])
    }

    /// Harsh pressed Yes: the held change is carried out, exactly as it was held, as the assistant's change with its
    /// Undo card. The change and its "done" go in together, in the change's own transaction. It can be answered once; a
    /// Yes that was cut off (the app quit part way) can be pressed again after a few minutes.
    @discardableResult
    public func release(_ id: Int) async throws -> HeldChange {
        struct Claimed: Decodable { let tool: String; let input: JSONValue; let chatId: Int? }
        let text = try await db.jsonText("""
        with u as (update held_changes set status = 'releasing', decided_at = now()
                   where id = $1 and (status = 'waiting' or (status = 'releasing' and decided_at < now() - interval '5 minutes'))
                   returning tool, input, chat_id)
        select coalesce(json_agg(u), '[]'::json)::text from u
        """, [.int(id)])
        guard let claimed = try DB.decoder.decode([Claimed].self, from: Data(text.utf8)).first else { throw AssistantError.alreadyAnswered }
        // In its chat, so a note saved by the Yes links back to the chat it came from.
        let context = AgentContext(engine: engine, today: today(), transcript: [], changes: ChangeRecorder(), releasing: id, chat: claimed.chatId)
        let result = await tools.run(claimed.tool, input: claimed.input, context: context)
        if result.isError {
            // In plain words for Harsh's card; what went wrong in detail was for Claude.
            try await db.execute("""
            update held_changes set status = 'failed', result = $2, decided_at = now() where id = $1 and status = 'releasing'
            """, [.int(id), .text("It couldn't be done. What it was about may have changed or gone since the question was asked.")])
        }
        guard let row = try await db.row(HeldChange.self, """
        select id, message_id::int as message_id, ask, status, result, told,
               status = 'releasing' and decided_at < now() - interval '5 minutes' as stuck
        from held_changes where id = $1
        """, [.int(id)]) else { throw AssistantError.chatGone }
        return row
    }

    /// Harsh pressed No: nothing changes. It can be answered once.
    public func decline(_ id: Int) async throws {
        let text = try await db.jsonText("""
        with u as (update held_changes set status = 'declined', result = 'Nothing changed.', decided_at = now()
                   where id = $1 and (status = 'waiting' or (status = 'releasing' and decided_at < now() - interval '5 minutes'))
                   returning id)
        select count(*)::text from u
        """, [.int(id)])
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == "1" else { throw AssistantError.alreadyAnswered }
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
    case alreadyAnswered

    public var errorDescription: String? {
        switch self {
        case .emptyQuestion: "Type a question first."
        case .chatGone: "This chat has been deleted."
        case .chatBusy: "This chat is still answering your last question."
        case .cutOff: "Claude's answer stopped part way. Try again."
        case .alreadyAnswered: "This question was already answered."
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
