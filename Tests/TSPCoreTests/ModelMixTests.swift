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

    /// The API refuses answer formats that are too large; keep this one at or under the size it accepted.
    func testTheAnswerFormatStaysSmallEnoughForTheAPI() {
        func fields(_ v: JSONValue) -> Int {
            if let o = v.object { return (o["properties"]?.object?.count ?? 0) + o.values.map(fields).reduce(0, +) }
            if let a = v.array { return a.map(fields).reduce(0, +) }
            return 0
        }
        XCTAssertLessThanOrEqual(fields(ReadingSchema.schema), ReadingSchema.maxFields)
    }

    /// Deposits, policies, loans and PPF come back in one list and become the app's own records again.
    func testOtherItemsBecomeTheAppsOwnRecords() {
        let answer: JSONValue = [
            "other_items": [
                ["kind": "fd", "institution": "Canara Bank", "number_ref": "[ACCT_1]", "type": "cumulative", "name": nil, "amount": "300000",
                 "rate": "7.1", "start_date": "2026-01-15", "end_date": "2026-12-07", "payment": nil, "frequency": nil, "next_due": nil, "value": nil],
                ["kind": "insurance", "institution": "LIC", "number_ref": "[ACCT_2]", "type": "life", "name": "Jeevan Anand", "amount": "500000",
                 "rate": nil, "start_date": "2012-03-28", "end_date": "2037-03-28", "payment": "24120", "frequency": "yearly",
                 "next_due": "2026-12-02", "value": "205400"],
                ["kind": "loan", "institution": "Canara Bank", "number_ref": "[ACCT_3]", "type": "home", "name": nil, "amount": "830609",
                 "rate": "8.4", "start_date": "2019-07-12", "end_date": "2029-03-05", "payment": "31500", "frequency": nil, "next_due": nil, "value": "2500000"],
                ["kind": "ppf", "institution": "State Bank of India", "number_ref": "[ACCT_4]", "type": nil, "name": nil, "amount": "854310",
                 "rate": nil, "start_date": "2016-03-15", "end_date": "2031-03-31", "payment": "90000", "frequency": nil, "next_due": nil, "value": nil],
            ],
            "holdings": [["name": "Made Up Flexi Cap Fund - Direct Plan - Growth", "units": 10], ["name": "Made Up Large Cap Fund - Regular Plan", "units": 5]],
        ]
        let x = ReadingSchema.expandOtherItems(answer)
        XCTAssertNil(x["other_items"])
        XCTAssertEqual(x["fixed_deposits"]?.array?.first?["principal"]?.double, 300_000)
        XCTAssertEqual(x["fixed_deposits"]?.array?.first?["maturity_date"]?.string, "2026-12-07")
        XCTAssertEqual(x["fixed_deposits"]?.array?.first?["payout"]?.string, "cumulative")
        XCTAssertEqual(x["insurance_policies"]?.array?.first?["premium"]?.double, 24_120)
        XCTAssertEqual(x["insurance_policies"]?.array?.first?["fund_value"]?.double, 205_400)
        XCTAssertEqual(x["loans"]?.array?.first?["outstanding"]?.double, 830_609)
        XCTAssertEqual(x["loans"]?.array?.first?["principal"]?.double, 2_500_000)
        XCTAssertEqual(x["loans"]?.array?.first?["emi"]?.double, 31_500)
        XCTAssertEqual(x["ppf_accounts"]?.array?.first?["balance"]?.double, 854_310)
        XCTAssertEqual(x["ppf_accounts"]?.array?.first?["deposited_this_year"]?.double, 90_000)
        XCTAssertEqual(x["holdings"]?.array?.map { $0["plan"]?.string }, ["direct", "regular"])
        // An answer already in the app's own shape passes through unchanged.
        let own: JSONValue = ["fixed_deposits": [["bank": "SBI", "principal": 1000]]]
        XCTAssertEqual(ReadingSchema.expandOtherItems(own)["fixed_deposits"], own["fixed_deposits"])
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
        XCTAssertTrue(report.contains("Mix: Sonnet 5.5, then Fable 5.2 when unsure or numbers don't add up"))
        XCTAssertEqual(ModelCheck.mix(runs, email: false, numbersOnly: true).rereads.count, 0, "the scan's doubt alone doesn't send it to Fable")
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

    /// A statement whose numbers add up but whose first read has a doubt is not sent to Fable; the doubt goes to "Needs you".
    func testADoubtAloneGoesToNeedsYouNotToFable() async throws {
        final class Doubtful: ReadingModel, @unchecked Sendable {
            var asked: [String] = []
            func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { [:] }
            func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
                asked.append(choice.id)
                return ReadResult(value: ["doc_type": "bank_statement", "institution": "Test Bank", "holder": "Rohan Testkumar",
                                          "accounts": [["ref": "001234567890", "kind": "bank", "institution": "Test Bank", "opening_balance": 100,
                                                        "closing_balance": 150, "currency": "INR"]],
                                          "transactions": [["account_ref": "001234567890", "date": "2026-10-05", "description": "SALARY",
                                                            "amount": 50, "direction": "in", "balance_after": 150, "ref": ""]],
                                          "unsure": [["what": "Narration", "why": "partly cut off"]]], usage: TokenUsage(input: 1000, output: 500))
            }
        }
        let model = Doubtful()
        let root = URL(fileURLWithPath: "/tmp/tspd-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        let file = root.appendingPathComponent("statement.csv")
        try Data("Date,Narration,Amount,Balance\n05/10/2026,SALARY,50.00,150.00\n".utf8).write(to: file)
        _ = await engine.upload([file])
        XCTAssertEqual(model.asked, ["claude-sonnet-5-5"], "no second read for a doubt alone")
        let needs = await engine.needsYou()
        XCTAssertTrue(needs.contains { $0.kind == .notSure && $0.title.contains("Narration") }, "\(needs)")
        await engine.stop()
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
