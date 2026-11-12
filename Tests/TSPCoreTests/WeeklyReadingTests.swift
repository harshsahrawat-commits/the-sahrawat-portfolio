import XCTest
@testable import TSPCore

/// The weekly half-price reading, with a stand-in for Claude's batch service (no calls, no cost). All values are made up.
final class WeeklyReadingTests: XCTestCase {
    /// Records what was sent and answers each request with `answer` once `finished` is set.
    final class FakeBatches: BatchReading, @unchecked Sendable {
        var sent: [[BatchRequest]] = []
        var finished = false
        var answer: (BatchRequest) -> BatchResult.Outcome = { _ in .notRun("no answer") }
        var deleted: [String] = []
        func send(_ requests: [BatchRequest]) async throws -> String { sent.append(requests); return "msgbatch_\(sent.count)" }
        func delete(_ batchId: String) async throws { deleted.append(batchId) }
        func answers(_ batchId: String) async throws -> [BatchResult]? {
            guard finished, let n = Int(batchId.dropFirst(9)), n <= sent.count else { return nil }
            return sent[n - 1].map { BatchResult(customId: $0.customId, outcome: answer($0)) }
        }
    }

    /// A stand-in for reading now, counting its calls.
    final class CountingModel: ReadingModel, @unchecked Sendable {
        var calls = 0
        let value: JSONValue
        init(_ value: JSONValue) { self.value = value }
        func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { calls += 1; return value }
    }

    static func statement(closing: Double) -> JSONValue {
        ["doc_type": "bank_statement", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
         "accounts": [["ref": "001234567890", "kind": "bank", "institution": "Test Bank", "opening_balance": 100, "closing_balance": .number(closing), "currency": "INR"]],
         "transactions": [["account_ref": "001234567890", "date": "2026-10-05", "description": "SALARY", "amount": 50, "direction": "in", "balance_after": 150, "ref": ""]]]
    }

    static func answered(_ value: JSONValue, model: String, usage: TokenUsage = TokenUsage(input: 1000, output: 500)) -> BatchResult.Outcome {
        .answered(ReadResult(value: value, usage: usage, answeredBy: model, attempts: [.init(model: model, usage: usage)]))
    }

    func engine(_ model: ReadingModel, _ batches: FakeBatches) async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model, batches: batches)
        try await engine.start()
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        return (engine, root)
    }

    func upload(_ engine: Engine, _ root: URL, _ name: String) async -> Engine.UploadResult? {
        let file = root.appendingPathComponent(name)
        try? Data("Date,Narration,Amount,Balance\n05/10/2026,SALARY,50.00,150.00\n\(name)\n".utf8).write(to: file)
        return await engine.upload([file]).first
    }

    /// An upload waits; nothing is sent before Sunday 7 PM; then it goes at half price and is saved when the run ends.
    func testUploadsWaitAndAreReadOnSundayEvening() async throws {
        let model = CountingModel(Self.statement(closing: 150)), batches = FakeBatches()
        let (engine, root) = try await engine(model, batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        XCTAssertEqual(r?.outcome, .waiting)
        XCTAssertEqual(model.calls, 0, "nothing is read at upload")
        let monday = Date()
        _ = await engine.runWeekly(now: monday)                      // the first time only starts the clock
        XCTAssertTrue(batches.sent.isEmpty)
        let sunday = WeeklyReader.nextSlot(after: monday).addingTimeInterval(300)
        let sent = await engine.runWeekly(now: sunday)
        XCTAssertEqual(sent?.sent, 1)
        XCTAssertEqual(batches.sent.first?.map(\.choice), [ModelMix.statementFirst])
        XCTAssertEqual(batches.sent.first?.map(\.customId), ["d\(r!.documentId!)-p0-n1-r1"])
        var doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "batched")
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))  // still going: nothing changes
        XCTAssertEqual(batches.sent.count, 1)

        batches.answer = { _ in Self.answered(Self.statement(closing: 150), model: "claude-sonnet-5-5") }
        batches.finished = true
        let saved = await engine.runWeekly(now: sunday.addingTimeInterval(1200))
        XCTAssertEqual(saved?.saved, 1)
        doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "done")
        XCTAssertEqual(doc?.readBy, "Sonnet 5.5 (weekly, half price)")
        XCTAssertEqual(doc?.readCost ?? 0, ModelMix.sonnet.cost(TokenUsage(input: 1000, output: 500)) / 2, accuracy: 0.000001)
        let banks = try await engine.store.bankAccounts(person: nil)
        XCTAssertEqual(banks.first?.balance, 150)
        XCTAssertEqual(model.calls, 0, "never read at full price")
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(86400))   // the same Sunday doesn't send twice
        XCTAssertEqual(batches.sent.count, 1)
        await engine.stop()
    }

    /// Numbers that don't add up send the file to the stronger model in a second half-price run, and the ReReadRule
    /// decides which read is kept, as it does for a read now.
    func testNumbersThatDontAddUpGetASecondRun() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        batches.answer = { req in
            req.customId.hasSuffix("r1") ? Self.answered(Self.statement(closing: 999), model: "claude-sonnet-5-5")
                                         : Self.answered(Self.statement(closing: 150), model: "claude-fable-5-2")
        }
        batches.finished = true
        let s = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        XCTAssertEqual(s?.checkedAgain, 1)
        XCTAssertEqual(batches.sent.last?.map(\.choice), [ModelMix.statementRecheck])
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(1200))
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "done")
        XCTAssertEqual(doc?.readBy, "Sonnet 5.5, checked by Fable 5.2 (weekly, half price)")
        let usage = TokenUsage(input: 1000, output: 500)
        XCTAssertEqual(doc?.readCost ?? 0, (ModelMix.sonnet.cost(usage) + ModelMix.fable.cost(usage)) / 2, accuracy: 0.000001)
        let banks = try await engine.store.bankAccounts(person: nil)
        XCTAssertEqual(banks.first?.balance, 150, "the second read, which adds up, is kept")
        await engine.stop()
    }

    /// A file the run never reached isn't charged and simply waits for the next run.
    func testAFileTheRunNeverReachedWaitsAgain() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        batches.answer = { _ in .notRun("expired") }
        batches.finished = true
        let s = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        XCTAssertEqual(s?.waitingAgain, 1)
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "waiting")
        XCTAssertEqual(doc?.readCost ?? 0, 0)
        await engine.stop()
    }

    /// A run that can't be sent (no key, no network) is tried again an hour later, not every ten minutes.
    func testAFailedSendWaitsAnHour() async throws {
        final class Broken: BatchReading, @unchecked Sendable {
            var tries = 0
            func send(_ requests: [BatchRequest]) async throws -> String { tries += 1; throw ClaudeError.noKey }
            func answers(_ batchId: String) async throws -> [BatchResult]? { nil }
            func delete(_ batchId: String) async throws {}
        }
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let broken = Broken()
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: CountingModel([:]), batches: broken)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        _ = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        XCTAssertEqual(broken.tries, 1, "not again ten minutes later")
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(3700))
        XCTAssertEqual(broken.tries, 2, "again after an hour")
        await engine.stop()
    }

    /// "Read this now" reads a waiting file at once, at the normal price.
    func testReadThisNowReadsAtOnce() async throws {
        let model = CountingModel(Self.statement(closing: 150)), batches = FakeBatches()
        let (engine, root) = try await engine(model, batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        guard case .done = await engine.readNow(document: r!.documentId!) else { return XCTFail() }
        XCTAssertEqual(model.calls, 1)
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "done")
        _ = await engine.runWeekly(now: Date())
        _ = await engine.runWeekly(now: WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60))
        XCTAssertTrue(batches.sent.isEmpty, "nothing left to send")
        await engine.stop()
    }

    /// Without a batch service (tests, the sample family), uploads are read at once, as before.
    func testWithoutTheBatchServiceUploadsAreReadAtOnce() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let model = CountingModel(Self.statement(closing: 150))
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        XCTAssertNil(engine.weekly)
        guard case .done? = await upload(engine, root, "october.csv")?.outcome else { return XCTFail() }
        await engine.stop()
    }

    // MARK: Safeguards

    /// A file read with "Read this now" while its run is out is not saved a second time when the run ends.
    func testAReadNowDuringARunIsNotSavedTwice() async throws {
        let model = CountingModel(Self.statement(closing: 150)), batches = FakeBatches()
        let (engine, root) = try await engine(model, batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        guard case .done = await engine.readNow(document: r!.documentId!) else { return XCTFail() }
        batches.answer = { _ in Self.answered(Self.statement(closing: 150), model: "claude-sonnet-5-5") }
        batches.finished = true
        let s = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        XCTAssertEqual(s?.saved, 0)
        let rows = try await engine.db.scalarInt("select count(*)::int from transactions")
        XCTAssertEqual(rows, 1, "saved once")
        await engine.stop()
    }

    /// A run Anthropic no longer has (its results expired) puts its files back in the queue instead of blocking the rest.
    func testAGoneRunPutsItsFilesBack() async throws {
        final class Gone: BatchReading, @unchecked Sendable {
            func send(_ requests: [BatchRequest]) async throws -> String { "batch_gone" }
            func answers(_ batchId: String) async throws -> [BatchResult]? { throw ClaudeError.http(404, "not found") }
            func delete(_ batchId: String) async throws {}
        }
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: CountingModel([:]), batches: Gone())
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        var doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "batched")
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "waiting")
        await engine.stop()
    }

    /// A second read that can't be sent keeps the file's first read and is sent an hour later.
    func testASecondReadThatCantBeSentIsSentLater() async throws {
        final class FlakyBatches: BatchReading, @unchecked Sendable {
            let inner = FakeBatches()
            var failSecond = true
            func send(_ requests: [BatchRequest]) async throws -> String {
                if requests.first?.customId.hasSuffix("r2") == true && failSecond { failSecond = false; throw ClaudeError.busy(529, "busy", nil) }
                return try await inner.send(requests)
            }
            func answers(_ batchId: String) async throws -> [BatchResult]? { try await inner.answers(batchId) }
            func delete(_ batchId: String) async throws {}
        }
        let flaky = FlakyBatches()
        flaky.inner.answer = { req in
            req.customId.hasSuffix("r1") ? Self.answered(Self.statement(closing: 999), model: "claude-sonnet-5-5")
                                         : Self.answered(Self.statement(closing: 150), model: "claude-fable-5-2")
        }
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: CountingModel([:]), batches: flaky)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        flaky.inner.finished = true
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))      // round 1 collected; round 2 send fails
        var doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "reread")
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(1200))     // within the hour: not tried
        XCTAssertEqual(flaky.inner.sent.count, 1)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(4400))     // after the hour: sent
        XCTAssertEqual(flaky.inner.sent.count, 2)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(5000))     // answered: saved with the second read
        doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "done")
        XCTAssertEqual(doc?.readBy, "Sonnet 5.5, checked by Fable 5.2 (weekly, half price)")
        await engine.stop()
    }

    // MARK: Review of #22, round 1

    /// Answers are deleted at Anthropic once saved (otherwise kept there 29 days).
    func testFinishedRunsAreDeletedAtAnthropic() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        batches.answer = { _ in Self.answered(Self.statement(closing: 150), model: "claude-sonnet-5-5") }
        batches.finished = true
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        XCTAssertEqual(batches.deleted, ["msgbatch_1"])
        let open = try await engine.db.scalarInt("select count(*)::int from reading_runs where deleted_at is null")
        XCTAssertEqual(open, 0)
        await engine.stop()
    }

    /// A run recorded but never sent (the app stopped mid-send) puts its files back, so nothing is paid for twice unseen.
    func testAnInterruptedSendPutsItsFilesBack() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        let run = try await engine.db.insert("reading_runs", ["round": 1])
        try await engine.db.execute("update documents set status = 'batched', weekly_batch_id = $2 where id = $1", [.int(r!.documentId!), .int(run)])
        _ = await engine.runWeekly(now: Date())
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "waiting")
        XCTAssertEqual(doc?.statusNote, "Sending was interrupted; it goes in the next run")
        let status = try await engine.db.scalarText("select status from reading_runs where id = $1", [.int(run)])
        XCTAssertEqual(status, "failed")
        await engine.stop()
    }

    /// Many files go in several runs, each under the limits.
    func testABigLoadIsSplitIntoSeveralRuns() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        engine.weekly?.maxRequests = 2
        for n in 1...5 { _ = await upload(engine, root, "statement-\(n).csv") }
        _ = await engine.runWeekly(now: Date())
        let s = await engine.runWeekly(now: WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60))
        XCTAssertEqual(s?.sent, 5)
        XCTAssertEqual(batches.sent.map(\.count), [2, 2, 1])
        await engine.stop()
    }

    /// An error Claude reports is tried once more next week, then the file is marked failed with the error shown.
    func testAnErrorIsTriedOnceMoreThenShown() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        batches.answer = { _ in .errored("invalid request") }
        batches.finished = true
        _ = await engine.runWeekly(now: Date())
        var sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        var doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "waiting")
        XCTAssertTrue(doc?.statusNote?.contains("invalid request") == true)
        sunday = WeeklyReader.nextSlot(after: sunday).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "failed")
        XCTAssertTrue(doc?.statusNote?.contains("invalid request") == true)
        await engine.stop()
    }

    /// A repeated part never stands in for a missing one: the file isn't saved as complete.
    func testEveryPartMustBeThereExactlyOnce() async throws {
        let batches = FakeBatches()
        let (engine, root) = try await engine(CountingModel([:]), batches)
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "october.csv")
        let id = r!.documentId!
        let run = try await engine.db.insert("reading_runs", ["round": 1, "batch_id": "msgbatch_dup", "status": "sent"])
        try await engine.db.execute("update documents set status = 'batched', weekly_batch_id = $2 where id = $1", [.int(id), .int(run)])
        final class Dup: BatchReading, @unchecked Sendable {
            let id: Int
            init(_ id: Int) { self.id = id }
            func send(_ requests: [BatchRequest]) async throws -> String { "x" }
            func answers(_ batchId: String) async throws -> [BatchResult]? {
                // An answer that still passes every check when doubled, so only the "every part once" rule can stop it.
                let holdings: JSONValue = ["doc_type": "cas", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                                           "holdings": [["name": "Example Fund", "kind": "mutual_fund", "units": 10, "price": 50, "value": 500]]]
                let a = WeeklyReadingTests.answered(holdings, model: "claude-sonnet-5-5")
                return [BatchResult(customId: "d\(id)-p0-n2-r1", outcome: a), BatchResult(customId: "d\(id)-p0-n2-r1", outcome: a)]
            }
            func delete(_ batchId: String) async throws {}
        }
        let weekly = WeeklyReader(db: engine.db, store: engine.store, reader: engine.reader, batches: Dup(id))
        _ = await weekly.tick(now: Date())
        let doc = try await engine.store.document(id)
        XCTAssertNotEqual(doc?.status, "done", "part 1 of 2 is missing")
        await engine.stop()
    }

    /// Only "not found" retires a run; another refusal (e.g. 403) leaves it to be checked again, not re-sent and paid twice.
    func testOnlyNotFoundRetiresARun() async throws {
        final class Forbidden: BatchReading, @unchecked Sendable {
            func send(_ requests: [BatchRequest]) async throws -> String { "batch_f" }
            func answers(_ batchId: String) async throws -> [BatchResult]? { throw ClaudeError.http(403, "forbidden") }
            func delete(_ batchId: String) async throws {}
        }
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: CountingModel([:]), batches: Forbidden())
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let r = await upload(engine, root, "october.csv")
        _ = await engine.runWeekly(now: Date())
        let sunday = WeeklyReader.nextSlot(after: Date()).addingTimeInterval(60)
        _ = await engine.runWeekly(now: sunday)
        _ = await engine.runWeekly(now: sunday.addingTimeInterval(600))
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.status, "batched")
        await engine.stop()
    }

    /// "Try again" starts the weekly error count afresh, even when the read fails, so a later weekly error doesn't fail
    /// the file at once.
    func testTryAgainResetsTheErrorCount() async throws {
        final class Failing: ReadingModel, @unchecked Sendable {
            func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { throw ClaudeError.noKey }
        }
        let root = URL(fileURLWithPath: "/tmp/tspw-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: Failing(), batches: FakeBatches())
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let r = await upload(engine, root, "october.csv")
        try await engine.db.execute("update documents set weekly_errors = 1 where id = $1", [.int(r!.documentId!)])
        _ = await engine.retry(document: r!.documentId!)
        let errors = try await engine.db.scalarInt("select weekly_errors from documents where id = $1", [.int(r!.documentId!)])
        XCTAssertEqual(errors, 0)
        await engine.stop()
    }

    // MARK: Pieces

    func testSundaySevenPM() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let fri = cal.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 10))!
        let next = WeeklyReader.nextSlot(after: fri, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.weekday, .day, .hour], from: next), DateComponents(day: 15, hour: 19, weekday: 1))
        let last = WeeklyReader.lastSlot(before: fri, calendar: cal)
        XCTAssertEqual(cal.dateComponents([.day, .hour], from: last), DateComponents(day: 8, hour: 19))
        XCTAssertEqual(WeeklyReader.key("d12-p1-n3-r2")?.doc, 12)
        XCTAssertEqual(WeeklyReader.key("d12-p1-n3-r2")?.parts, 3)
        XCTAssertNil(WeeklyReader.key("nonsense"))
    }

    /// The batch request is the same as a read now, without streaming or the server-side fallback (not allowed there).
    func testBatchRequestsAndResults() {
        let body = ClaudeClient.body(system: "s", user: "u", schema: ReadingSchema.schema, choice: ModelMix.sonnet, streaming: false)
        XCTAssertNil(body["stream"]); XCTAssertNil(body["fallbacks"])
        XCTAssertNotNil(body["output_config"])
        let streaming = ClaudeClient.body(system: "s", user: "u", schema: ReadingSchema.schema, choice: ModelMix.sonnet, streaming: true)
        XCTAssertEqual(streaming["fallbacks"]?.string, "default")

        let ok = #"{"custom_id":"d1-p0-n1-r1","result":{"type":"succeeded","message":{"model":"claude-sonnet-5-5","stop_reason":"end_turn","content":[{"type":"text","text":"{\"doc_type\":\"other\"}"}],"usage":{"input_tokens":100,"output_tokens":20}}}}"#
        guard case .answered(let r)? = ClaudeBatchClient.parse(ok)?.outcome else { return XCTFail() }
        XCTAssertEqual(r.value["doc_type"]?.string, "other")
        XCTAssertEqual(r.usage, TokenUsage(input: 100, output: 20))
        let refused = #"{"custom_id":"d1-p0-n1-r1","result":{"type":"succeeded","message":{"model":"claude-sonnet-5-5","stop_reason":"refusal","content":[],"usage":{"input_tokens":100,"output_tokens":1}}}}"#
        guard case .unusable(.refused, _)? = ClaudeBatchClient.parse(refused)?.outcome else { return XCTFail() }
        let errored = #"{"custom_id":"d1-p0-n1-r1","result":{"type":"errored","error":{"type":"error","error":{"type":"invalid_request_error","message":"bad"}}}}"#
        guard case .errored("bad")? = ClaudeBatchClient.parse(errored)?.outcome else { return XCTFail() }
        XCTAssertTrue(ClaudeBatchClient.isAnthropic(URL(string: "https://api.anthropic.com/v1/messages/batches/x/results")!))
        XCTAssertFalse(ClaudeBatchClient.isAnthropic(URL(string: "https://example.com/results")!), "the key never goes elsewhere")
        XCTAssertFalse(ClaudeBatchClient.isAnthropic(URL(string: "http://api.anthropic.com/v1/messages/batches/x/results")!))
        XCTAssertFalse(ClaudeBatchClient.isAnthropic(URL(string: "https://api.anthropic.com:8443/v1/messages/batches/x/results")!))
        XCTAssertFalse(ClaudeBatchClient.isAnthropic(URL(string: "https://user@api.anthropic.com/v1/messages/batches/x/results")!))
        XCTAssertFalse(ClaudeBatchClient.isAnthropic(URL(string: "https://api.anthropic.com/v1/files/x")!))
        XCTAssertTrue(ClaudeBatchClient.isBatchId("msgbatch_013Zva2CMHLNnXjNJJKqJ2EF"))
        XCTAssertFalse(ClaudeBatchClient.isBatchId("msgbatch_../../v1/files"))
        XCTAssertFalse(ClaudeBatchClient.isBatchId("batch_1"))
        XCTAssertEqual(WeeklyReader.brief(ClaudeError.http(400, "secret wording from Anthropic")), "HTTP 400")
        guard case .notRun("expired")? = ClaudeBatchClient.parse(#"{"custom_id":"x","result":{"type":"expired"}}"#)?.outcome else { return XCTFail() }
    }
}
