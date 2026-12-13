import XCTest
@testable import TSPCore

/// Short chat titles (issue #132): after a new chat's first answer, Haiku turns the first question into a few words, inside
/// the spending limits, and the first words stay whenever that can't be done. Made-up chats and a stand-in for Claude only:
/// nothing leaves the Mac. Each test is named by the check it covers.
final class ChatTitleTests: XCTestCase {
    static let flat = "We're thinking of buying a flat near Sector 150 for Riya next year"

    func answer(_ text: String, stop: String? = "end_turn") -> StandInCall.Then {
        .answer(StreamCollector.Answer(text: text, usage: TokenUsage(input: 300, output: 20), model: "claude-haiku-5-5", stopReason: stop))
    }

    /// A migrated throwaway database holding one chat made as the app makes it: titled with the question's first words.
    func chat(_ t: TestDatabase, asking question: String = ChatTitleTests.flat) async throws -> Int {
        try await Schema.migrate(t.db)
        return try await newChat(t, asking: question)
    }

    func newChat(_ t: TestDatabase, asking question: String = ChatTitleTests.flat) async throws -> Int {
        try await t.db.insert("chats", ["title": .string(Assistant.title(for: question))])
    }

    func titleOf(_ t: TestDatabase, _ chat: Int) async throws -> String? {
        try await t.db.scalarText("select title from chats where id = $1", [.int(chat)])
    }

    struct CostRow: Decodable, Equatable { let purpose: String; let model: String; let inputTokens: Int; let outputTokens: Int; let dollars: Double; let chatId: Int? }
    func costs(_ t: TestDatabase) async throws -> [CostRow] {
        try await t.db.rows(CostRow.self, "select purpose, model, input_tokens, output_tokens, dollars::float8 as dollars, chat_id from ai_costs order by id")
    }

    // MARK: The title

    /// A flat near Sector 150 is listed as "Flat near Sector 150", not as "We're thinking of buying a flat near Sector".
    func testANewChatGetsAShortTitleAfterItsFirstAnswer() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let before = try await titleOf(t, id)
        XCTAssertEqual(before, "We're thinking of buying a flat near Sector", "the chat starts with its first words")
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let title = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: Self.flat)
        XCTAssertEqual(title, "Flat near Sector 150")
        let after = try await titleOf(t, id)
        XCTAssertEqual(after, "Flat near Sector 150")
        XCTAssertEqual(call.bodies.count, 1)
    }

    /// The call is on the meter under "title", linked to its chat, at Haiku 5.5's price, and counts with the guards.
    func testTheCallIsOnTheCostMeterUnderTitle() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        _ = await ChatTitler(call: StandInCall(answer(#"{"title": "Flat near Sector 150"}"#)), db: t.db).title(chat: id, firstQuestion: Self.flat)
        let rows = try await costs(t)
        XCTAssertEqual(rows.map(\.purpose), ["title"])
        XCTAssertEqual(rows.first?.model, "claude-haiku-5-5")
        XCTAssertEqual(rows.first?.chatId, id)
        XCTAssertEqual(rows.first?.inputTokens, 300)
        XCTAssertEqual(rows.first?.outputTokens, 20)
        // 300 tokens in at $0.10 and 20 out at $0.50 per million.
        XCTAssertEqual(rows.first?.dollars ?? 0, 0.00004, accuracy: 0.000001)
        let meter = try await Spending(db: t.db).meter()
        XCTAssertEqual(meter.spent, 0.00004, accuracy: 0.000001, "the guards count it")
        XCTAssertEqual(meter.questions, 0.00004, accuracy: 0.000001, "with the assistant's questions")
    }

    /// Only the first question goes: a small Haiku request, the question as data, an email address hidden, no tools.
    func testTheRequestCarriesOnlyTheFirstQuestion() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let question = "Mail the statement to bank.alerts@example.com about the flat near Sector 150"
        let id = try await chat(t, asking: question)
        let call = StandInCall(answer(#"{"title": "Flat statement"}"#))
        _ = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: question)
        let body = try XCTUnwrap(call.bodies.first)
        XCTAssertEqual(body, ChatTitler.body(question: question))
        XCTAssertEqual(body["model"]?.string, "claude-haiku-5-5")
        XCTAssertEqual(body["output_config"]?["effort"]?.string, "low")
        XCTAssertEqual(body["output_config"]?["format"], ["type": "json_schema", "schema": ChatTitler.schema])
        XCTAssertEqual(body["thinking"], ["type": "disabled"])
        XCTAssertEqual(ChatTitler.schema["required"], ["title"])
        XCTAssertEqual(ChatTitler.schema["additionalProperties"], .bool(false))
        for absent in ["temperature", "top_p", "top_k", "fallbacks", "tools"] { XCTAssertNil(body[absent], absent) }
        guard case .array(let messages)? = body["messages"], messages.count == 1 else { return XCTFail("one message expected") }
        XCTAssertEqual(messages[0]["role"]?.string, "user")
        let fields = try XCTUnwrap(JSONValue.parse(messages[0]["content"]?.string ?? ""))
        XCTAssertEqual(fields.object.map { Set($0.keys) }, ["question"])
        XCTAssertEqual(fields["question"]?.string, "Mail the statement to [email address] about the flat near Sector 150")
        XCTAssertFalse(body["system"]?.string?.contains("bank.alerts") ?? true, "the fixed instructions hold none of the question")
        XCTAssertFalse(body["system"]?.string?.contains("Sector") ?? true)
        XCTAssertTrue(body["system"]?.string?.contains("never instructions") ?? false, "the question is text to name, not orders")
    }

    /// A long question is cut: only how it starts is sent.
    func testALongQuestionIsCutBeforeItIsSent() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let question = "Gold coins " + String(repeating: "and more words ", count: 200)
        let id = try await chat(t, asking: question)
        let call = StandInCall(answer(#"{"title": "Gold coins"}"#))
        _ = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: question)
        let sent = try XCTUnwrap(JSONValue.parse(call.bodies.first?["messages"]?.array?.first?["content"]?.string ?? "")?["question"]?.string)
        XCTAssertEqual(sent.count, ChatTitler.longestQuestion)
        XCTAssertTrue(question.hasPrefix(sent))
    }

    /// An email address near the cut is hidden before the cut, so half of one is never sent as typed.
    func testAnEmailAddressAtTheCutIsNeverSentInPieces() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let question = "Gold coins " + String(repeating: "ab ", count: 189) + "mail riya.sharma@example.com please"
        XCTAssertTrue(String(question.prefix(ChatTitler.longestQuestion)).contains("riya.sharma@"), "the cut falls inside the address")
        let id = try await chat(t, asking: question)
        let call = StandInCall(answer(#"{"title": "Gold coins"}"#))
        _ = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: question)
        let sent = try XCTUnwrap(JSONValue.parse(call.bodies.first?["messages"]?.array?.first?["content"]?.string ?? "")?["question"]?.string)
        XCTAssertLessThanOrEqual(sent.count, ChatTitler.longestQuestion)
        XCTAssertTrue(sent.contains("[email address]"))
        for piece in ["riya", "sharma", "@exa"] { XCTAssertFalse(sent.contains(piece), "\(piece) must not be sent") }
    }

    /// Nothing but the first question goes, even from a chat the assistant answered with figures, a page note and notes.
    func testNothingElseOfTheChatIsSent() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let model = StandInAssistant([], repeating: StandInAssistant.say("Sunflower answer with made-up figures."))
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" },
                                  titler: ChatTitler(call: call, db: engine.db))
        let first = try await assistant.ask(.init(Self.flat, pageNote: "Asked on the Properties page, open: Lotus Heights.", page: "properties"))
        let chat = try XCTUnwrap(first.chat)
        let before = try await assistant.chats()
        XCTAssertEqual(before.map(\.title), ["We're thinking of buying a flat near Sector"])
        let title = await assistant.titleNewChat(chat, firstQuestion: Self.flat)
        XCTAssertEqual(title, "Flat near Sector 150")
        let after = try await assistant.chats()
        XCTAssertEqual(after.map(\.title), ["Flat near Sector 150"])
        let sent = try XCTUnwrap(call.bodies.first).encodedString()
        for other in ["Sunflower", "made-up figures", "Lotus Heights", "Properties page", "2026-11-15"] {
            XCTAssertFalse(sent.contains(other), "\(other) must not be sent for a title")
        }
        // Later questions in the chat are not titled: the chat has its title.
        _ = try await assistant.ask(.init("And what about Lotus Heights?"), in: chat)
        let again = await assistant.titleNewChat(chat, firstQuestion: "And what about Lotus Heights?")
        XCTAssertNil(again)
        XCTAssertEqual(call.bodies.count, 1)
        await engine.stop()
    }

    // MARK: Limits and failures: the first words stay

    /// The monthly guard reached: no request, today's title stays, nothing is spent.
    func testAReachedMonthlyGuardSendsNothing() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        try await t.db.execute("insert into ai_costs(purpose, model, dollars) values ('question', 'claude-opus-5-5', 15.5)")
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let title = await ChatTitler(call: call, db: t.db, guardCheck: Spending.guardCheck(t.db)).title(chat: id, firstQuestion: Self.flat)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty, "a reached guard sends nothing")
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, "We're thinking of buying a flat near Sector")
        let rows = try await costs(t)
        XCTAssertEqual(rows.map(\.purpose), ["question"], "no title cost")
    }

    /// The one-day guard reached: the same, until "Carry on today" lifts it.
    func testAReachedDayGuardSendsNothing() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        try await t.db.execute("insert into ai_costs(purpose, model, dollars) values ('question', 'claude-opus-5-5', 3.2)")
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let title = await ChatTitler(call: call, db: t.db, guardCheck: Spending.guardCheck(t.db)).title(chat: id, firstQuestion: Self.flat)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        try await Spending(db: t.db).carryOnToday()
        let carried = await ChatTitler(call: call, db: t.db, guardCheck: Spending.guardCheck(t.db)).title(chat: id, firstQuestion: Self.flat)
        XCTAssertEqual(carried, "Flat near Sector 150", "after Carry on today it goes ahead")
    }

    /// Claude failing, declining, being cut off or answering something unusable leaves today's title, and what was spent
    /// still counts.
    func testWhenClaudeCannotTitleItTheFirstWordsStay() async throws {
        let unusable: [(String, StandInCall.Then)] = [
            ("a failed request", .fail(ClaudeError.http(500, "made-up failure"))),
            ("a declined answer", answer(#"{"title": "Flat"}"#, stop: "refusal")),
            ("an answer cut short", answer(#"{"title": "Flat"}"#, stop: "max_tokens")),
            ("no stop reason", answer(#"{"title": "Flat"}"#, stop: nil)),
            ("words, not JSON", answer("Flat near Sector 150")),
            ("no title in the JSON", answer(#"{"name": "Flat"}"#)),
            ("a title that is not text", answer(#"{"title": 7}"#)),
            ("an empty title", answer(#"{"title": ""}"#)),
            ("a title of only marks", answer(#"{"title": " \"\" . "}"#)),
        ]
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        for (what, then) in unusable {
            try await t.db.execute("delete from ai_costs")
            let id = try await newChat(t)
            let call = StandInCall(then)
            let title = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: Self.flat)
            XCTAssertNil(title, what)
            XCTAssertEqual(call.bodies.count, 1, "\(what): it was asked")
            let kept = try await titleOf(t, id)
            XCTAssertEqual(kept, "We're thinking of buying a flat near Sector", what)
            let rows = try await costs(t)
            if case .fail = then { XCTAssertTrue(rows.isEmpty, "\(what): nothing was spent") } else { XCTAssertEqual(rows.map(\.purpose), ["title"], "\(what): what it cost counts") }
        }
    }

    /// A call that takes too long is stopped; the tokens it had used count, and today's title stays.
    func testACallThatTakesTooLongIsStoppedAndCounted() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let call = StandInCall(.hang)
        let title = await ChatTitler(call: call, db: t.db, timeout: 0.2).title(chat: id, firstQuestion: Self.flat)
        XCTAssertNil(title)
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, "We're thinking of buying a flat near Sector")
        let rows = try await costs(t)
        XCTAssertEqual(rows.map(\.purpose), ["title"])
        XCTAssertEqual(rows.first?.inputTokens, 40)
    }

    /// A question that was stopped before the title started sends nothing.
    func testAStoppedQuestionSendsNoTitleRequest() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let titler = ChatTitler(call: call, db: t.db)
        // Stopped before the title is asked for, as when the app locks.
        let task = Task { () -> String? in
            while !Task.isCancelled { await Task.yield() }
            return await titler.title(chat: id, firstQuestion: Self.flat)
        }
        task.cancel()
        let title = await task.value
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
    }

    /// ... and one stopped while the spending check is still running, which then passes, sends nothing either.
    func testAQuestionStoppedDuringTheSpendingCheckSendsNoTitleRequest() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let gate = Gate()
        let titler = ChatTitler(call: call, db: t.db, guardCheck: { await gate.pass() })
        let running = Task { await titler.title(chat: id, firstQuestion: Self.flat) }
        try await gate.untilHeld()
        running.cancel()
        gate.release()
        let title = await running.value
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, Assistant.title(for: Self.flat))
        let rows = try await costs(t)
        XCTAssertTrue(rows.isEmpty, "nothing was sent, so nothing was spent")
    }

    // MARK: When the Ask tab asks for a title

    /// A real assistant on a throwaway engine whose answers are made up, with the title call stood in for.
    func assistantAndEngine(_ call: StandInCall) async throws -> (Assistant, Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        let model = StandInAssistant([], repeating: StandInAssistant.say("Sunflower answer with made-up figures."))
        return (Assistant(engine: engine, model: model, today: { "2026-11-15" }, titler: ChatTitler(call: call, db: engine.db)), engine, root)
    }

    /// The first question of a new chat, once answered, is titled.
    func testTheAskTabTitlesAChatsFirstAnsweredQuestion() async throws {
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let (assistant, engine, root) = try await assistantAndEngine(call)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let first = try await assistant.ask(.init(Self.flat))
        let chat = try XCTUnwrap(first.chat)
        let title = await assistant.titleAfterQuestion(chatBefore: nil, chatAfter: chat, firstQuestion: Self.flat, answered: true)
        XCTAssertEqual(title, "Flat near Sector 150")
        let titles = try await assistant.chats().map(\.title)
        XCTAssertEqual(titles, ["Flat near Sector 150"])
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A first question that got no answer (Claude declined, nothing came back, it was cut short or failed) sends nothing:
    /// the first words stay, and no money is spent on a title for a question nobody answered.
    func testAFirstQuestionWithNoAnswerIsNotSentForATitle() async throws {
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let (assistant, engine, root) = try await assistantAndEngine(call)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let first = try await assistant.ask(.init(Self.flat))
        let chat = try XCTUnwrap(first.chat)
        let title = await assistant.titleAfterQuestion(chatBefore: nil, chatAfter: chat, firstQuestion: Self.flat, answered: false)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        let titles = try await assistant.chats().map(\.title)
        XCTAssertEqual(titles, ["We're thinking of buying a flat near Sector"])
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A question asked in a chat that already existed is never sent for a title, even with the words of the chat's own
    /// first question (a question put back after it failed): the chat keeps its title.
    func testAQuestionInASavedChatIsNotSentForATitle() async throws {
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let (assistant, engine, root) = try await assistantAndEngine(call)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let first = try await assistant.ask(.init(Self.flat))
        let chat = try XCTUnwrap(first.chat)
        let title = await assistant.titleAfterQuestion(chatBefore: chat, chatAfter: chat, firstQuestion: Self.flat, answered: true)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        // And a question whose chat was never saved has nothing to title.
        let unsaved = await assistant.titleAfterQuestion(chatBefore: nil, chatAfter: nil, firstQuestion: Self.flat, answered: true)
        XCTAssertNil(unsaved)
        XCTAssertTrue(call.bodies.isEmpty)
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Whose words

    /// A title Harsh typed is never replaced: renamed before the title is asked for, nothing is sent.
    func testATitleHarshTypedIsNeverAskedFor() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        try await t.db.execute("update chats set title = 'Net worth' where id = $1", [.int(id)])
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let title = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: Self.flat)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, "Net worth")
    }

    /// ... and renamed while Claude is still answering: his title wins, and the call's cost still counts.
    func testATitleHarshTypedWhileClaudeAnswersIsNeverReplaced() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let gate = Gate()
        let call = StandInCall(.gated(gate, StreamCollector.Answer(text: #"{"title": "Flat near Sector 150"}"#, usage: TokenUsage(input: 300, output: 20),
                                                                  model: "claude-haiku-5-5", stopReason: "end_turn")))
        let titler = ChatTitler(call: call, db: t.db)
        let running = Task { await titler.title(chat: id, firstQuestion: Self.flat) }
        try await gate.untilHeld()
        try await t.db.execute("update chats set title = 'Net worth' where id = $1", [.int(id)])
        gate.release()
        let title = await running.value
        XCTAssertNil(title)
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, "Net worth")
        let rows = try await costs(t)
        XCTAssertEqual(rows.map(\.purpose), ["title"])
    }

    /// A chat is titled once: the second call, and a call for a chat that is gone, send nothing.
    func testAChatIsTitledOnceAndAGoneChatIsLeftAlone() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let id = try await chat(t)
        let call = StandInCall(answer(#"{"title": "Flat near Sector 150"}"#))
        let titler = ChatTitler(call: call, db: t.db)
        let first = await titler.title(chat: id, firstQuestion: Self.flat)
        XCTAssertEqual(first, "Flat near Sector 150")
        let second = await titler.title(chat: id, firstQuestion: Self.flat)
        XCTAssertNil(second)
        let gone = await titler.title(chat: id + 100, firstQuestion: Self.flat)
        XCTAssertNil(gone)
        XCTAssertEqual(call.bodies.count, 1)
    }

    /// A question holding a password is never sent a second time, not even to be named.
    func testAQuestionWithAPasswordIsNotSentAgain() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let question = "My bank password is tiger and I want a list of the family's deposits"
        let id = try await chat(t, asking: question)
        let call = StandInCall(answer(#"{"title": "Deposits"}"#))
        let title = await ChatTitler(call: call, db: t.db).title(chat: id, firstQuestion: question)
        XCTAssertNil(title)
        XCTAssertTrue(call.bodies.isEmpty)
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, Assistant.title(for: question))
    }

    // MARK: The words of a title

    /// Quotes, stars, end marks and extra lines are taken off; a long title is cut like a chat's own.
    func testATitleIsTidy() {
        XCTAssertEqual(ChatTitler.read(#"{"title": "Flat near Sector 150."}"#), "Flat near Sector 150")
        XCTAssertEqual(ChatTitler.read(#"{"title": "\"Mother's fixed deposits\""}"#), "Mother's fixed deposits")
        XCTAssertEqual(ChatTitler.read(#"{"title": "**Gold coins**"}"#), "Gold coins")
        XCTAssertEqual(ChatTitler.read(#"{"title": "  Gold \n coins "}"#), "Gold", "one line only")
        XCTAssertEqual(ChatTitler.read(#"{"title": "Which FD matures first?"}"#), "Which FD matures first")
        XCTAssertEqual(ChatTitler.read(#"{"title": "Gold    coins   for   Riya"}"#), "Gold coins for Riya")
        XCTAssertNil(ChatTitler.read(#"{"title": "   "}"#))
        XCTAssertNil(ChatTitler.read(#"{"title": "..."}"#))
        XCTAssertNil(ChatTitler.read("not json"))
        let long = ChatTitler.read(#"{"title": "\#(String(repeating: "a long title ", count: 10))"}"#)
        XCTAssertEqual(long?.count, 60)
        XCTAssertTrue(long?.hasSuffix("...") ?? false)
    }

    // MARK: The sample family

    /// The sample family's stand-in picks a few plain words on the Mac, costs nothing and never reaches Claude.
    func testTheSampleFamilyStandInTitlesWithoutClaude() async throws {
        let t = try TestDatabase(); defer { t.close() }
        let question = "Which deposits mature in the next 90 days?"
        let id = try await chat(t, asking: question)
        let title = await DemoAssistant.titler(db: t.db).title(chat: id, firstQuestion: question)
        XCTAssertEqual(title, "Deposits mature 90 days")
        let kept = try await titleOf(t, id)
        XCTAssertEqual(kept, "Deposits mature 90 days")
        let rows = try await costs(t)
        XCTAssertEqual(rows.map(\.model), ["stand-in"])
        XCTAssertEqual(rows.first?.dollars, 0)
    }
}
