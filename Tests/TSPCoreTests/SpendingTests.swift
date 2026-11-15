import XCTest
@testable import TSPCore

/// The assistant's spending guards (build step 6): the month's meter, the $15 starting guard with its warning and
/// "Allow $10 more", the $3 day guard with "Carry on today", and the assistant stopping before a request once paused.
/// Made-up costs only.
final class SpendingTests: XCTestCase {
    func freshEngine() async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspg-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        return (engine, root)
    }

    let india: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; return c }()

    final class Clock: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }

    func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func cost(_ engine: Engine, _ purpose: String, _ dollars: Double, at: String) async throws {
        try await engine.db.execute("insert into ai_costs(at, purpose, model, dollars) values ($1::timestamptz, $2, 'claude-opus-5-5', $3)",
                                    [.text(at), .text(purpose), .double(dollars)])
    }

    /// The meter counts this month's spend by kind, apart from statement reading; the guards pause at their limits and
    /// Harsh's buttons lift them, each press logged; a new month starts the count and the extra again.
    func testTheGuards() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let clock = Clock(at("2026-11-16T12:00:00+05:30"))
        let spending = Spending(db: engine.db, now: { clock.now }, calendar: india)

        var m = try await spending.meter()
        XCTAssertEqual(m.limit, 15)
        XCTAssertFalse(m.paused)
        XCTAssertFalse(m.nearLimit)

        try await cost(engine, "question", 5, at: "2026-11-02T09:00:00+05:30")
        try await cost(engine, "think_harder", 4, at: "2026-11-03T09:00:00+05:30")
        try await cost(engine, "news_sort", 2, at: "2026-11-04T09:00:00+05:30")
        try await cost(engine, "memory_check", 1, at: "2026-11-16T10:00:00+05:30")
        try await cost(engine, "question", 100, at: "2026-10-31T23:00:00+05:30")   // last month
        try await cost(engine, "question", 0.5, at: "2026-11-01T00:10:00+05:30")    // just after midnight in India, still October in UTC
        _ = try await engine.db.insert("documents", ["file_name": "made-up.pdf", "stored_name": "made-up.pdf", "sha256": "made-up-hash", "kind": "pdf", "source": "upload", "status": "done",
                                                      "read_cost": 0.75, "read_at": "2026-11-05T10:00:00+05:30"])
        m = try await spending.meter()
        XCTAssertEqual(m.spent, 12.5, accuracy: 0.001, "this month on the Mac's calendar, not last month")
        XCTAssertEqual(m.questions, 6.5, accuracy: 0.001, "questions include the memory check")
        XCTAssertEqual(m.thinkHarder, 4, accuracy: 0.001)
        XCTAssertEqual(m.dailyRuns, 2, accuracy: 0.001)
        XCTAssertEqual(m.today, 1, accuracy: 0.001)
        XCTAssertEqual(m.reading, 0.75, accuracy: 0.001, "statement reading is shown beside, not counted")
        XCTAssertTrue(m.nearLimit, "past three quarters of $15")
        try await spending.check()

        // The day guard: past $3 today pauses until Harsh says carry on.
        try await cost(engine, "question", 2.25, at: "2026-11-16T11:00:00+05:30")
        do { try await spending.check(); XCTFail("past $3 today") } catch let p as Spending.Paused {
            XCTAssertEqual(p, .day(spent: 3.25))
            XCTAssertTrue(p.localizedDescription.contains("Carry on today"), p.localizedDescription)
        }
        try await spending.carryOnToday()
        try await spending.check()

        // The month guard: reached at $15, lifted $10 at a time.
        try await cost(engine, "question", 0.5, at: "2026-11-16T11:30:00+05:30")
        do { try await spending.check(); XCTFail("past $15 this month") } catch let p as Spending.Paused {
            XCTAssertEqual(p, .month(spent: 15.25, limit: 15))
            XCTAssertTrue(p.localizedDescription.contains("Allow $10 more this month"), p.localizedDescription)
        }
        try await spending.allowMore()
        m = try await spending.meter()
        XCTAssertEqual(m.limit, 25)
        XCTAssertFalse(m.paused)
        XCTAssertEqual(m.log.map(\.what), ["more", "day"], "each press is logged, newest first")
        XCTAssertEqual(m.log.first?.at, "2026-11-16 12:00")

        // The limit Harsh sets, within $1 to $1,000.
        do { try await spending.setMonthly(0.5); XCTFail("below $1") } catch {}
        try await spending.setMonthly(40)
        m = try await spending.meter()
        XCTAssertEqual(m.limit, 50, "his limit plus this month's $10")

        // The next day the day guard counts afresh; the next month the spend and the extra start again.
        clock.now = at("2026-11-17T09:00:00+05:30")
        m = try await spending.meter()
        XCTAssertEqual(m.today, 0)
        XCTAssertFalse(m.carryOnToday)
        clock.now = at("2026-12-01T09:00:00+05:30")
        m = try await spending.meter()
        XCTAssertEqual(m.spent, 0)
        XCTAssertEqual(m.limit, 40)
        await engine.stop()
    }

    /// From the self-check: a limit with cents is refused (every card shows it in whole dollars), a paid read that
    /// never finished counts in the month, two quick presses of "Allow $10 more" both count and are both logged, the
    /// day guard's wording covers all the assistant's spending, and a news look-up counts with questions.
    func testSelfCheckFixes() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let spending = Spending(db: engine.db)
        do { try await spending.setMonthly(12.5); XCTFail("cents") } catch {}
        _ = try await engine.db.insert("documents", ["file_name": "made-up.pdf", "stored_name": "made-up.pdf", "sha256": "made-up-failed",
                                                      "kind": "pdf", "source": "upload", "status": "failed", "read_cost": 0.4])
        try await engine.db.execute("insert into ai_costs(purpose, model, dollars) values ('research', 'claude-sonnet-5-5', 0.07)")
        var m = try await spending.meter()
        XCTAssertEqual(m.reading, 0.4, accuracy: 0.001, "a failed read was paid for")
        XCTAssertEqual(m.questions, 0.07, accuracy: 0.001)
        XCTAssertEqual(m.dailyRuns, 0)
        async let one: Void = spending.allowMore()
        async let two: Void = spending.allowMore()
        _ = try await (one, two)
        m = try await spending.meter()
        XCTAssertEqual(m.extra, 20, "both presses count")
        XCTAssertEqual(m.log.filter { $0.what == "more" }.count, 2, "and both are logged")
        XCTAssertTrue(Spending.Paused.day(spent: 3.2).localizedDescription.contains("it has cost $3.20 today"))
        await engine.stop()
    }

    /// Paused, the assistant asks nothing: the guard runs before the first request, no chat is made and nothing is
    /// spent. Needs you shows the warning, then the paused card.
    func testThePausedAssistantAsksNothing() async throws {
        let (engine, root) = try await freshEngine()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        try await engine.db.execute("insert into ai_costs(purpose, model, dollars) values ('question', 'claude-opus-5-5', 12)")
        var needs = await engine.needsYou()
        XCTAssertTrue(needs.contains { $0.kind == .spending }, "the warning at three quarters")
        try await engine.db.execute("insert into ai_costs(purpose, model, dollars) values ('question', 'claude-opus-5-5', 4)")
        needs = await engine.needsYou()
        XCTAssertTrue(needs.contains { $0.kind == .pausedMonth })
        XCTAssertFalse(needs.contains { $0.kind == .spending || $0.kind == .pausedDay }, "one card when the month is reached")

        let model = StandInAssistant([], repeating: StandInAssistant.say("Made up answer."))
        let assistant = Assistant(engine: engine, model: model, beforeEachRequest: Spending.guardCheck(engine.db))
        do { _ = try await assistant.ask(.init("Made up question")); XCTFail("paused") } catch {
            XCTAssertTrue(error.localizedDescription.contains("paused for this month"), error.localizedDescription)
        }
        XCTAssertTrue(model.requests.isEmpty, "nothing was sent")
        let chats = try await engine.db.scalarInt("select count(*)::int from chats")
        XCTAssertEqual(chats, 0)
        let spent = try await engine.db.scalarDouble("select sum(dollars)::float8 from ai_costs")
        XCTAssertEqual(spent, 16)

        // $10 more for the month; today's $16 is still past the day guard, which is a guard of its own.
        try await Spending(db: engine.db).allowMore()
        needs = await engine.needsYou()
        XCTAssertTrue(needs.contains { $0.kind == .pausedDay })
        do { _ = try await assistant.ask(.init("Made up question")); XCTFail("still paused for the day") } catch {
            XCTAssertTrue(error.localizedDescription.contains("paused for today"), error.localizedDescription)
        }
        try await Spending(db: engine.db).carryOnToday()
        let answered = try await assistant.ask(.init("Made up question"))
        XCTAssertEqual(answered.answer, "Made up answer.")
        await engine.stop()
    }
}
