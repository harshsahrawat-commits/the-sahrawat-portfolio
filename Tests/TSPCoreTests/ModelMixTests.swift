import XCTest
@testable import TSPCore

/// The model mix and the model test, with stand-ins for Claude (no calls, no cost). All values are made up.
final class ModelMixTests: XCTestCase {
    /// A reader that answers from the sample's right answers, as a perfect model would.
    func perfectReader() throws -> SampleReader {
        let book = try SampleBook(today: Date())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-answers-\(UUID().uuidString.prefix(6)).json")
        let answers = JSONValue.object(Dictionary(uniqueKeysWithValues: book.answers.map { (String($0.key), $0.value) }))
        try Data(answers.encodedString().utf8).write(to: file)
        return SampleReader(answersFile: file)
    }

    /// Development aid: TSP_FORMAT_OUT=path writes the answer format, for `TSP --format-check`.
    func testWriteTheAnswerFormatWhenAsked() throws {
        guard let out = ProcessInfo.processInfo.environment["TSP_FORMAT_OUT"] else { return }
        try Data(ReadingSchema.schema.encodedString().utf8).write(to: URL(fileURLWithPath: out))
    }

    func testTheMixIsInOnePlace() {
        XCTAssertEqual(ModelMix.statementFirst.id, "claude-sonnet-5-5")
        XCTAssertEqual(ModelMix.statementFirst.effort, "medium")
        XCTAssertEqual(ModelMix.statementRecheck.id, "claude-fable-5-2")
        XCTAssertEqual(ModelMix.statementRecheck.effort, "high")
        XCTAssertEqual(ModelMix.emailFirst.id, "claude-haiku-5-5")
        XCTAssertEqual(ModelMix.emailRecheck.id, "claude-sonnet-5-5")
        XCTAssertFalse(ModelMix.haiku.serverFallback, "Haiku 5.5 has no server-side fallback")
        // 10,000 tokens in and 5,000 out on Sonnet 5.5: $0.02 + $0.05.
        XCTAssertEqual(ModelMix.sonnet.cost(TokenUsage(input: 10_000, output: 5_000)), 0.07, accuracy: 0.0001)
        // Haiku 5.5 costs five times more over 100,000 input tokens.
        XCTAssertEqual(ModelMix.haiku.cost(TokenUsage(input: 200_000, output: 0)), 0.10, accuracy: 0.0001)
    }

    /// Many reads at once ask the keychain for the Claude key once, so macOS shows one box, not one per read.
    func testTheKeyIsReadOnceForAWholeTestRun() async throws {
        final class Counting: SecretStore, @unchecked Sendable {
            let lock = NSLock(); var claudeReads = 0
            func read(service: String, account: String?) -> String? {
                if service == SecretService.claudeKey { lock.withLock { claudeReads += 1 }; Thread.sleep(forTimeInterval: 0.05); return "made-up-key" }
                return nil
            }
            func write(service: String, account: String, value: String) throws {}
            func delete(service: String, account: String) throws {}
            func accounts(service: String) -> [String] { [] }
        }
        let keychain = Counting()
        let once = OneKeyRead(keychain)
        await withTaskGroup(of: Void.self) { g in for _ in 0..<8 { g.addTask { _ = once.read(service: SecretService.claudeKey, account: nil) } } }
        XCTAssertEqual(keychain.claudeReads, 1)
        _ = try ModelCheck.claudeReader(keychain)
        XCTAssertEqual(keychain.claudeReads, 2, "a new run reads it once more")
        XCTAssertThrowsError(try ModelCheck.claudeReader(MemorySecretStore()), "no key: the test doesn't start")
    }

    func testTheStreamReportsTokensAndTheAnsweringModel() throws {
        var c = StreamCollector()
        for line in [
            #"data: {"type":"message_start","message":{"model":"claude-sonnet-5-5","usage":{"input_tokens":1200,"output_tokens":1,"cache_read_input_tokens":0}}}"#,
            #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"{\"doc_type\":\"other\"}"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":340}}"#,
        ] { try c.take(line) }
        let a = try c.finish()
        XCTAssertEqual(a.usage, TokenUsage(input: 1200, output: 340))
        XCTAssertEqual(a.model, "claude-sonnet-5-5")
    }

    func testTheAppsOwnChecksDecideARead() {
        let ok: JSONValue = ["accounts": [["ref": "A", "opening_balance": 100, "closing_balance": 150]],
                             "transactions": [["account_ref": "A", "amount": 70, "direction": "in", "balance_after": 170],
                                              ["account_ref": "A", "amount": 20, "direction": "out", "balance_after": 150]]]
        XCTAssertEqual(ReadingCheck.problems(ok), [])
        let off: JSONValue = ["accounts": [["ref": "A", "opening_balance": 100, "closing_balance": 160]],
                              "transactions": [["account_ref": "A", "amount": 70, "direction": "in", "balance_after": 170],
                                               ["account_ref": "A", "amount": 20, "direction": "out", "balance_after": 140]]]
        XCTAssertEqual(ReadingCheck.problems(off).count, 2, "totals and running balance")
        let unsure: JSONValue = ["unsure": [["what": "Maturity value", "why": "smudged"]]]
        XCTAssertEqual(ReadingCheck.problems(unsure), ["unsure: Maturity value"])
        let cas: JSONValue = ["statement_total": 1000, "holdings": [["name": "F", "units": 10, "price": 50, "value": 500]]]
        XCTAssertEqual(ReadingCheck.problems(cas).count, 1, "holdings don't add up to the printed total")
    }

    /// The model test's files are the sample's, cleaned the way the app cleans them.
    func testTheQuickSetIsCleanedLikeRealFiles() throws {
        let cases = try ModelCheck.cases(quick: true)
        XCTAssertEqual(cases.filter { !$0.email }.count, 6)
        XCTAssertEqual(cases.filter(\.email).count, 4)
        let sent = cases.map(\.text).joined(separator: "\n")
        for secret in ["ABCPS1234K", "AQWPS5678L", "4512309876", "50100234567891", "kabir.sample@example.com", "122003", "98110 23456"] {
            XCTAssertFalse(sent.contains(secret), "\(secret) would be sent")
        }
        for c in cases { XCTAssertNotNil(SampleReader.marker(in: c.text), c.name) }
        XCTAssertTrue(cases.contains { $0.text.contains("Maturity value") }, "the scan was read by text recognition")
    }

    func testAPerfectReaderScoresFullMarksAndTheMixReReadsOnlyWhenUnsure() async throws {
        let cases = try ModelCheck.cases(quick: true)
        let runs = await ModelCheck.run(cases, reader: try perfectReader())
        XCTAssertEqual(runs.count, 6 * 3 + 4 * 2)
        for r in runs { XCTAssertTrue(r.score?.perfect ?? false, "\(r.model.name) \(r.caseName): \(r.error ?? r.score!.misses.description)") }
        let statements = ModelCheck.mix(runs, email: false)
        XCTAssertEqual(statements.files, 6)
        XCTAssertEqual(statements.rereads.count, 1, "only the smudged scan: \(statements.rereads)")
        XCTAssertEqual(ModelCheck.mix(runs, email: true).rereads.count, 0)
        let report = ModelCheck.report(runs)
        XCTAssertTrue(report.contains("Mix: Sonnet 5.5, Fable 5.2 when unsure"))
        XCTAssertTrue(report.contains("Nowhere: every read was fully right."))
    }

    func testMistakesAreCounted() throws {
        let want = try SampleBook(today: Date()).answers[3]!
        var got = want.object!
        var txns = got["transactions"]!.array!
        txns.removeLast()
        txns[0] = .object(txns[0].object!.merging(["amount": 1]) { $1 })
        got["transactions"] = .array(txns)
        let score = ModelCheck.score(DocumentReader.emptyToNull(.object(got)), DocumentReader.emptyToNull(want))
        XCTAssertFalse(score.perfect)
        XCTAssertEqual(score.misses, ["2 transactions missing or wrong", "1 extra transaction"])
    }

    /// A file whose first read fails the app's checks is read again by the stronger model, and the document says so.
    func testAFailedCheckSendsTheFileToTheStrongerModel() async throws {
        final class TwoModels: ReadingModel, @unchecked Sendable {
            var asked: [String] = []
            func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { [:] }
            func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
                asked.append(choice.id)
                let closing: Double = choice == ModelMix.statementFirst ? 999 : 150   // the first read gets the closing balance wrong
                return ReadResult(value: ["doc_type": "bank_statement", "institution": "Test Bank", "holder": "Rohan Testkumar",
                                          "accounts": [["ref": "001234567890", "kind": "bank", "institution": "Test Bank", "opening_balance": 100,
                                                        "closing_balance": .number(closing), "currency": "INR"]],
                                          "transactions": [["account_ref": "001234567890", "date": "2026-10-05", "description": "SALARY",
                                                            "amount": 50, "direction": "in", "balance_after": 150, "ref": ""]]],
                                  usage: TokenUsage(input: 1000, output: 500))
            }
        }
        let model = TwoModels()
        let root = URL(fileURLWithPath: "/tmp/tspm-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let file = root.appendingPathComponent("statement.csv")
        try Data("Date,Narration,Amount,Balance\n05/10/2026,SALARY,50.00,150.00\n".utf8).write(to: file)
        let r = await engine.upload([file])
        guard case .done(let summary)? = r.first?.outcome else { return XCTFail("\(String(describing: r.first?.outcome))") }
        XCTAssertEqual(model.asked, ["claude-sonnet-5-5", "claude-fable-5-2"])
        XCTAssertEqual(summary.notSure, 0, "the stronger read adds up, so nothing is flagged")
        let doc = try await engine.store.document(r.first!.documentId!)
        XCTAssertEqual(doc?.readBy, "Sonnet 5.5, checked by Fable 5.2")
        XCTAssertEqual(doc?.readCost ?? 0, ModelMix.sonnet.cost(TokenUsage(input: 1000, output: 500)) + ModelMix.fable.cost(TokenUsage(input: 1000, output: 500)), accuracy: 0.0001)
        await engine.stop()
    }
}
