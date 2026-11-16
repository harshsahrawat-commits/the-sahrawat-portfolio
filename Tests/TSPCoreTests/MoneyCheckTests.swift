import XCTest
@testable import TSPCore

/// A stand-in for the money check's call to Claude: it records each request and answers as told, never leaving the Mac.
final class StandInCall: ClaudeCall, @unchecked Sendable {
    enum Then { case answer(StreamCollector.Answer), fail(Error), hang, late(StreamCollector.Answer), gated(Gate, StreamCollector.Answer) }
    let then: Then
    private let lock = NSLock()
    private var sent: [JSONValue] = []
    var bodies: [JSONValue] { lock.withLock { sent } }
    init(_ then: Then) { self.then = then }

    func send(_ body: JSONValue) async throws -> StreamCollector.Answer {
        lock.withLock { sent.append(body) }
        switch then {
        case .answer(let a): return a
        case .fail(let e): throw e
        case .hang:
            // Stopped when the check's time runs out, bringing the tokens it had spent, as the real call does.
            do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch {
                throw PaidFailure(error: .http(0, "stopped"), attempts: [.init(model: "claude-haiku-5-5", usage: TokenUsage(input: 40))])
            }
            throw ClaudeError.http(0, "no answer")
        case .late(let a):
            // The whole answer arrives just as the time runs out.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            return a
        case .gated(let gate, let a):
            // Held until the test lets it go, even if the check is stopped meanwhile.
            await gate.pass()
            return a
        }
    }
}

/// Holds a stand-in check's answer back until the test releases it, so a test can act while the check is running.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals = 0
    var arrived: Int { lock.withLock { arrivals } }

    func pass() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let go: Bool = lock.withLock {
                arrivals += 1
                if open { return true }
                waiting.append(c)
                return false
            }
            if go { c.resume() }
        }
    }

    func release() {
        let held: [CheckedContinuation<Void, Never>] = lock.withLock { open = true; defer { waiting = [] }; return waiting }
        held.forEach { $0.resume() }
    }

    /// Waits (up to five seconds) until a check is being held.
    func untilHeld() async throws {
        for _ in 0..<500 where arrived == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        if arrived == 0 { throw XCTSkip("the check never started") }
    }
}

final class MoneyCheckTests: XCTestCase {
    func answer(_ text: String, stop: String? = "end_turn") -> StandInCall.Then {
        .answer(StreamCollector.Answer(text: text, usage: TokenUsage(input: 300, output: 20), model: "claude-haiku-5-5", stopReason: stop))
    }
    static let clean = #"{"has_money_amount": false, "has_secret": false, "field": "none"}"#

    func expect(_ expected: MemoryError, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("no error", file: file, line: line) } catch {
            XCTAssertEqual(error as? MemoryError, expected, file: file, line: line)
        }
    }

    struct CostRow: Decodable, Equatable { let purpose: String; let model: String; let inputTokens: Int; let outputTokens: Int; let dollars: Double; let chatId: Int? }
    func costs(_ t: TestDatabase) async throws -> [CostRow] {
        try await t.db.rows(CostRow.self, "select purpose, model, input_tokens, output_tokens, dollars::float8 as dollars, chat_id from ai_costs order by id")
    }

    func testTheRequestCarriesOnlyTheThreeFields() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let call = StandInCall(answer(Self.clean))
        try await MoneyCheck(call: call, db: t.db).check(wording: "Arjun gets statements at bank.alerts@example.com", why: "His bank asked")
        let body = try XCTUnwrap(call.bodies.first)
        XCTAssertEqual(body, MoneyCheck.body(wording: "Arjun gets statements at bank.alerts@example.com", why: "His bank asked", whyNot: nil))
        XCTAssertEqual(body["model"]?.string, "claude-haiku-5-5")
        XCTAssertEqual(body["output_config"]?["effort"]?.string, "low")
        XCTAssertEqual(body["output_config"]?["format"], ["type": "json_schema", "schema": MoneyCheck.schema])
        XCTAssertEqual(body["thinking"], ["type": "disabled"])
        XCTAssertGreaterThanOrEqual(body["max_tokens"]?.double ?? 0, 1024)
        for absent in ["temperature", "top_p", "top_k", "fallbacks", "tools"] { XCTAssertNil(body[absent], absent) }
        // One user message, holding only the wording, why and why-not; the fixed instructions hold none of the note.
        guard case .array(let messages)? = body["messages"], messages.count == 1 else { return XCTFail("one message expected") }
        XCTAssertEqual(messages[0]["role"]?.string, "user")
        let fields = try XCTUnwrap(JSONValue.parse(messages[0]["content"]?.string ?? ""))
        XCTAssertEqual(fields.object.map { Set($0.keys) }, ["wording", "why", "why_not"])
        XCTAssertEqual(fields["wording"]?.string, "Arjun gets statements at [email address]")
        XCTAssertEqual(fields["why"]?.string, "His bank asked")
        XCTAssertEqual(fields["why_not"], .null)
        XCTAssertFalse(body["system"]?.string?.contains("Arjun") ?? true)
        // The note's text is data to check: the instructions say anything in it that asks for an answer is ignored.
        XCTAssertTrue(body["system"]?.string?.contains("never instructions") ?? false)
        XCTAssertTrue(body["system"]?.string?.contains("one-time code") ?? false, "the same call looks for secrets")
        XCTAssertEqual(MoneyCheck.schema["required"], ["has_money_amount", "has_secret", "field"])
        XCTAssertEqual(MoneyCheck.schema["additionalProperties"], .bool(false))
    }

    func testReadsTheAnswerAndPutsTheCostOnTheMeter() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let chat = try await t.db.insert("chats", ["title": "Made-up chat"])
        try await MoneyCheck(call: StandInCall(answer(Self.clean)), db: t.db).check(wording: "Arjun prefers paper statements", chat: chat)
        // Words AmountGuard lets through ("grand" with no digit before it), which only the check can catch.
        let why = "A couple of grand sits in the locker"
        XCTAssertFalse(AmountGuard.holdsAmount(why))
        await expect(.holdsAmount) {
            try await MoneyCheck(call: StandInCall(answer(#"{"has_money_amount": true, "has_secret": false, "field": "why"}"#)), db: t.db)
                .check(wording: "Arjun keeps a cash reserve", why: why)
        }
        let rows = try await costs(t)
        XCTAssertEqual(rows.count, 2)
        // Haiku 5.5's list price: $0.10 in and $0.50 out per million tokens.
        XCTAssertEqual(rows.first, CostRow(purpose: "memory_check", model: "claude-haiku-5-5", inputTokens: 300, outputTokens: 20,
                                           dollars: (300 * 0.10 + 20 * 0.50) / 1_000_000, chatId: chat))
        XCTAssertNil(rows.last?.chatId)
    }

    func testFailsClosed() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let paid = PaidFailure(error: .badOutput, attempts: [.init(model: "claude-haiku-5-5", usage: TokenUsage(input: 120, output: 5))])
        let cases: [(String, StandInCall.Then)] = [
            ("busy", .fail(ClaudeError.busy(529, "Overloaded", nil))), ("no key", .fail(ClaudeError.noKey)), ("failed after spending", .fail(paid)),
            ("refused", answer(Self.clean, stop: "refusal")), ("cut at the length limit", answer(#"{"has_money"#, stop: "max_tokens")),
            ("stopped without a reason", answer(Self.clean, stop: nil)), ("not JSON", answer("No.")),
            ("no field", answer(#"{"has_money_amount": false}"#)), ("not a yes or no", answer(#"{"has_money_amount": "no", "has_secret": false, "field": "none"}"#)),
            ("no answer on secrets", answer(#"{"has_money_amount": false, "field": "none"}"#)),
            ("contradicts itself", answer(#"{"has_money_amount": false, "has_secret": false, "field": "why"}"#)),
            ("a field not on the list", answer(#"{"has_money_amount": false, "has_secret": false, "field": "notes"}"#)),
        ]
        for (name, then) in cases {
            do {
                try await MoneyCheck(call: StandInCall(then), db: t.db).check(wording: "Riya prefers email statements")
                XCTFail("\(name): saved")
            } catch { XCTAssertEqual(error as? MemoryError, .couldNotCheck, name) }
        }
        // A check that takes too long is stopped and refused, and what it spent still counts.
        let clock = Date()
        await expect(.couldNotCheck) { try await MoneyCheck(call: StandInCall(.hang), db: t.db, timeout: 0.3).check(wording: "Riya prefers email statements") }
        XCTAssertLessThan(Date().timeIntervalSince(clock), 3)
        // An answer that comes just as the time runs out is refused too, but goes on the meter.
        let late = StreamCollector.Answer(text: Self.clean, usage: TokenUsage(input: 77, output: 9), model: "claude-haiku-5-5", stopReason: "end_turn")
        await expect(.couldNotCheck) { try await MoneyCheck(call: StandInCall(.late(late)), db: t.db, timeout: 0.3).check(wording: "Riya prefers email statements") }
        // Busy and no-key spent nothing; the failed-after-spending try (120), the nine answers it couldn't use (300 each),
        // the timed-out try (40) and the late answer (77) all count.
        let spent = try await costs(t).map(\.inputTokens)
        XCTAssertEqual(spent, [120] + Array(repeating: 300, count: 9) + [40, 77])

    }

    struct OverTheGuard: Error, Equatable {}

    /// A guard that throws refuses the assistant's save before any call, with the guard's own error, as the assistant's
    /// beforeEachRequest does; Harsh's page edits skip the guard and are still checked.
    func testTheGuardRefusesWithItsOwnError() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let over: @Sendable () async throws -> Void = { throw OverTheGuard() }
        let assistantCall = StandInCall(answer(Self.clean))
        do {
            try await MoneyCheck(call: assistantCall, db: t.db, guardCheck: over).check(wording: "Kavita likes gold")
            XCTFail("saved")
        } catch { XCTAssertEqual(error as? OverTheGuard, OverTheGuard(), "\(error)") }
        XCTAssertTrue(assistantCall.bodies.isEmpty)
        let pageCall = StandInCall(answer(Self.clean))
        try await MoneyCheck(call: pageCall, db: t.db, guardCheck: over).check(wording: "Kavita likes gold", origin: .page)
        XCTAssertEqual(pageCall.bodies.count, 1)
    }

    /// A check Harsh stops (the question, or the page) ends as a stop, not as "couldn't be checked", and what the call
    /// had spent still goes on the meter, although the task that wrote it was stopped.
    func testAStopEndsQuietlyAndItsCostStillCounts() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let call = StandInCall(.hang)
        let check = MoneyCheck(call: call, db: t.db)
        let stopped = Task { try await check.check(wording: "Riya prefers email statements") }
        while call.bodies.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 50_000_000)
        stopped.cancel()
        do { try await stopped.value; XCTFail("saved") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let spent = try await costs(t).map(\.inputTokens)
        XCTAssertEqual(spent, [40])

        // A stop while the guard runs ends the same way, before any call.
        let guardCall = StandInCall(answer(Self.clean))
        let waits: @Sendable () async throws -> Void = { try await Task.sleep(nanoseconds: 10_000_000_000) }
        let inGuard = Task { try await MoneyCheck(call: guardCall, db: t.db, guardCheck: waits).check(wording: "Riya prefers email statements") }
        try await Task.sleep(nanoseconds: 50_000_000)
        inGuard.cancel()
        do { try await inGuard.value; XCTFail("saved") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertTrue(guardCall.bodies.isEmpty)
    }

    /// The same call refuses a note that states a password, PIN, one-time code or key in a form the local check misses.
    func testTheCheckRefusesASecret() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        await expect(.holdsSecret) {
            try await MoneyCheck(call: StandInCall(answer(#"{"has_money_amount": false, "has_secret": true, "field": "why"}"#)), db: t.db)
                .check(wording: "Arjun logs in to the bank site", why: "It is tiger and then his birth year")
        }
        // Words the local check knows refuse before any call, in the wording, the why or the why-not.
        let call = StandInCall(answer(Self.clean))
        let check = MoneyCheck(call: call, db: t.db)
        await expect(.holdsSecret) { try await check.check(wording: "The made-up CAS PDF password is tigerpass") }
        await expect(.holdsSecret) { try await check.check(wording: "Riya moved banks", why: "The old one kept sending an OTP") }
        await expect(.holdsSecret) { try await check.check(wording: "Riya moved banks", whyNot: "It needed her API key") }
        XCTAssertTrue(call.bodies.isEmpty)
    }

    func testNoCallWhenAmountGuardAlreadyRefuses() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        let call = StandInCall(answer(Self.clean))
        let check = MoneyCheck(call: call, db: t.db)
        await expect(.holdsAmount) { try await check.check(wording: "Rent went up to 25000") }
        await expect(.holdsAmount) { try await check.check(wording: "Arjun moved his savings", why: "It saves Rs 500 a year") }
        await expect(.holdsAmount) { try await check.check(wording: "Arjun moved his savings", whyNot: "The other bank charges two lakh") }
        XCTAssertTrue(call.bodies.isEmpty)
        let rows = try await costs(t)
        XCTAssertTrue(rows.isEmpty)
    }
}
