import XCTest
@testable import TSPCore

/// Review of #7, round 2. Stand-ins for Claude only (no calls, no cost). All values are made up.
final class ModelMixRound2Tests: XCTestCase {
    func engine(_ model: ReadingModel, _ tag: String) async throws -> (Engine, URL) {
        let root = URL(fileURLWithPath: "/tmp/tsp\(tag)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
        _ = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "family")
        return (engine, root)
    }

    func upload(_ engine: Engine, _ root: URL, _ name: String, _ text: String) async -> Engine.UploadResult? {
        let file = root.appendingPathComponent(name)
        try? Data(text.utf8).write(to: file)
        return await engine.upload([file]).first
    }

    // MARK: Saving

    /// A later statement whose amount can't be read keeps the amount already saved, and its note points at the item.
    func testAnUnreadableAmountNeverWipesASavedOne() async throws {
        func answer(_ amount: String, date: String) -> JSONValue {
            ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": .string(date),
             "other_items": [["kind": "fd", "institution": "Test Bank", "number_ref": "FD1", "amount": .string(amount), "start_date": "2026-01-15"],
                             ["kind": "loan", "institution": "Test Bank", "number_ref": "L1", "type": "home", "amount": .string(amount)],
                             ["kind": "ppf", "institution": "Test Bank", "number_ref": "P1", "amount": .string(amount)]]]
        }
        let model = FakeModel(answer("50000", date: "2026-09-30"))
        let (engine, root) = try await engine(model, "w")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = await upload(engine, root, "september.txt", "September advice, made up, with enough text to read")
        let firstNotes = try await engine.db.scalarInt("select count(*)::int from review_items where entity_table in ('fixed_deposits', 'loans', 'ppf_accounts')")
        XCTAssertEqual(firstNotes, 0)
        model.answer = answer("", date: "2026-10-31")
        guard case .done(let s)? = await upload(engine, root, "october.txt", "October advice, made up, amount smudged")?.outcome else { return XCTFail() }
        XCTAssertEqual(s.notSure, 0, "a good amount is already saved, so there is nothing to flag")
        let fd = try await engine.store.fixedDeposits(person: nil)
        let loan = try await engine.store.loans(person: nil)
        let ppf = try await engine.store.ppfAccounts(person: nil)
        XCTAssertEqual(fd.map(\.principal), [50000])
        XCTAssertEqual(loan.map(\.outstanding), [50000])
        XCTAssertEqual(loan.first?.asOf, "2026-09-30", "the saved amount keeps its own date")
        XCTAssertEqual(ppf.map(\.balance), [50000])
        let notes = try await engine.db.scalarInt("select count(*)::int from review_items where entity_table in ('fixed_deposits', 'loans', 'ppf_accounts')")
        XCTAssertEqual(notes, 0, "no stale notes")
        await engine.stop()
    }

    /// An unnumbered FD first saved at 0 (amount unread) is filled in by a later readable statement: one row, and its
    /// note is closed. A second unreadable statement doesn't add a second note.
    func testAnUnreadFDIsFilledInLater() async throws {
        func fd(_ amount: String, _ date: String) -> JSONValue {
            ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": .string(date),
             "other_items": [["kind": "fd", "institution": "Test Bank", "amount": .string(amount), "start_date": "2026-01-15"]]]
        }
        let model = FakeModel(fd("", "2026-08-31"))
        let (engine, root) = try await engine(model, "f")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = await upload(engine, root, "aug.txt", "FD advice August, made up, amount smudged")
        model.answer = fd("", "2026-09-30")
        guard case .done(let again)? = await upload(engine, root, "sep.txt", "FD advice September, made up, amount smudged")?.outcome else { return XCTFail() }
        XCTAssertEqual(again.notSure, 0, "the note from August is still open; no second one")
        let open = try await engine.db.scalarInt("select count(*)::int from review_items where entity_table = 'fixed_deposits' and status = 'open'")
        XCTAssertEqual(open, 1)
        model.answer = fd("75000", "2026-10-31")
        _ = await upload(engine, root, "oct.txt", "FD advice October, made up, amount readable")
        let fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.map(\.principal), [75000], "the readable statement fills in the row saved at 0")
        let stillOpen = try await engine.db.scalarInt("select count(*)::int from review_items where entity_table = 'fixed_deposits' and status = 'open'")
        XCTAssertEqual(stillOpen, 0, "and its note is closed")
        await engine.stop()
    }

    /// EMIs on a loan statement are not saved as spending on a made-up bank account.
    func testLoanRowsStayOffBankAccounts() async throws {
        let model = FakeModel(["doc_type": "loan", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                               "accounts": [["ref": "HL-1", "kind": "loan", "institution": "Test Bank", "opening_balance": 900000, "closing_balance": 880000]],
                               "transactions": [["account_ref": "HL-1", "date": "2026-10-05", "description": "EMI", "amount": 31500, "direction": "in"]],
                               "other_items": [["kind": "loan", "institution": "Test Bank", "number_ref": "HL-1", "type": "Home loan", "amount": "880000"]]])
        let (engine, root) = try await engine(model, "l")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        guard case .done? = await upload(engine, root, "loan.txt", "Home loan statement, made up, October")?.outcome else { return XCTFail() }
        let accounts = try await engine.db.scalarInt("select count(*)::int from accounts")
        let txns = try await engine.db.scalarInt("select count(*)::int from transactions")
        XCTAssertEqual(accounts, 0)
        XCTAssertEqual(txns, 0)
        let loans = try await engine.store.loans(person: nil)
        XCTAssertEqual(loans.map(\.kind), ["home"])
        await engine.stop()
    }

    /// An FD with no number whose amount can't be read, month after month, stays one FD; an older statement with an
    /// unreadable amount changes nothing and flags nothing; a loan without a ref doesn't swallow the bank's rows.
    func testUnreadableAmountsDontPileUpOrFlagOldNews() async throws {
        func fd(_ date: String) -> JSONValue {
            ["doc_type": "fd", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": .string(date),
             "other_items": [["kind": "fd", "institution": "Test Bank", "amount": ""]]]
        }
        let model = FakeModel(fd("2026-09-30"))
        let (engine, root) = try await engine(model, "p")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        _ = await upload(engine, root, "fd-sep.txt", "FD advice September, made up, amount smudged")
        model.answer = fd("2026-10-31")
        _ = await upload(engine, root, "fd-oct.txt", "FD advice October, made up, amount smudged")
        let fds = try await engine.store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.count, 1, "the second month matches the first instead of adding another 0")

        func loan(_ amount: String, _ date: String) -> JSONValue {
            ["doc_type": "loan", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": .string(date),
             "other_items": [["kind": "loan", "institution": "Test Bank", "number_ref": "L9", "amount": .string(amount)]]]
        }
        model.answer = loan("400000", "2026-10-31")
        _ = await upload(engine, root, "loan-oct.txt", "Loan statement October, made up")
        model.answer = loan("", "2026-08-31")
        guard case .done(let old)? = await upload(engine, root, "loan-aug.txt", "Loan statement August, made up, smudged")?.outcome else { return XCTFail() }
        XCTAssertEqual(old.notSure, 0, "an older statement changes nothing, so it flags nothing")
        let loans = try await engine.store.loans(person: nil)
        XCTAssertEqual(loans.map(\.outstanding), [400000])

        model.answer = ["doc_type": "bank_statement", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                        "accounts": [["ref": "SB-1", "kind": "bank", "opening_balance": 100, "closing_balance": 150], ["ref": "", "kind": "loan"]],
                        "transactions": [["date": "2026-10-05", "description": "SALARY", "amount": 50, "direction": "in", "balance_after": 150]]]
        guard case .done(let bank)? = await upload(engine, root, "bank.txt", "Bank statement with a linked loan, made up")?.outcome else { return XCTFail() }
        XCTAssertEqual(bank.transactions, 1, "the savings row is kept even though the loan has no ref")
        await engine.stop()
    }

    /// The model test's mix tries the stronger model only when the app would.
    func testTheMixFollowsTheAppOnFailures() {
        var a = ModelCheck.Run(caseName: "File", email: false, model: ModelMix.statementFirst)
        a.error = "no key"
        var b = ModelCheck.Run(caseName: "File", email: false, model: ModelMix.statementRecheck)
        b.score = .init(fields: 1, right: 1)
        b.answer = [:]
        XCTAssertEqual(ModelCheck.mix([a, b], email: false).failed, 1, "no key: the app doesn't try again")
        a.strongerMayTry = true
        XCTAssertEqual(ModelCheck.mix([a, b], email: false).perfect, 1, "a declined answer: the stronger model reads it")
    }

    // MARK: Checks and the re-read rule

    /// A read with no rows does not pass when the balance moved.
    func testNoRowsDoesNotPassWhenTheBalanceMoved() {
        let empty: JSONValue = ["accounts": [["ref": "A", "kind": "bank", "opening_balance": 100, "closing_balance": 150]], "transactions": []]
        XCTAssertEqual(ReadingCheck.numberProblems(empty), ["A: the balance changed but no rows were read"])
        let quiet: JSONValue = ["accounts": [["ref": "A", "kind": "bank", "opening_balance": 100, "closing_balance": 100]], "transactions": []]
        XCTAssertEqual(ReadingCheck.problems(quiet), [], "a month with nothing in it is fine")
        let fd: JSONValue = ["accounts": [["ref": "F", "kind": "other", "opening_balance": 100, "closing_balance": 107]], "transactions": []]
        XCTAssertEqual(ReadingCheck.problems(fd), [], "only bank, card and wallet accounts need rows")
    }

    /// A second read that leaves out the first read's mistake (the opening balance read as a deposit) is kept; one that
    /// leaves out real rows is not.
    func testASecondReadThatDropsTheWrongRowIsKept() {
        let rows: [JSONValue] = [["account_ref": "A", "date": "2026-10-05", "amount": 500, "direction": "in", "balance_after": 10_500],
                                 ["account_ref": "A", "date": "2026-10-09", "amount": 200, "direction": "out", "balance_after": 10_300]]
        let bf: JSONValue = ["account_ref": "A", "date": "2026-10-01", "description": "BALANCE B/F", "amount": 10_000, "direction": "in", "balance_after": 10_000]
        let account: JSONValue = ["ref": "A", "kind": "bank", "opening_balance": 10_000, "closing_balance": 10_300]
        let first: JSONValue = ["accounts": [account], "transactions": .array([bf] + rows)]
        let second: JSONValue = ["accounts": [account], "transactions": .array(rows)]
        XCTAssertFalse(ReReadRule.reasons(first, email: false).isEmpty)
        XCTAssertTrue(ReReadRule.reasons(second, email: false).isEmpty)
        XCTAssertTrue(ReReadRule.keepSecond(first: first, second: second, email: false))

        // Dropping a real row instead does not explain the gap.
        let wrongDrop: JSONValue = ["accounts": [["ref": "A", "kind": "bank", "opening_balance": 10_000, "closing_balance": 10_500]],
                                    "transactions": .array([bf, rows[0]])]
        XCTAssertFalse(ReReadRule.keepSecond(first: first, second: wrongDrop, email: false))
        // Nor does dropping every row.
        let none: JSONValue = ["accounts": [account], "transactions": []]
        XCTAssertFalse(ReReadRule.keepSecond(first: first, second: none, email: false))
        // Other lists never shrink.
        var fewerHoldings = second.object!
        fewerHoldings["holdings"] = []
        var withHolding = first.object!
        withHolding["holdings"] = [["name": "Example Fund", "units": 1, "value": 10]]
        XCTAssertFalse(ReReadRule.keepSecond(first: .object(withHolding), second: .object(fewerHoldings), email: false))
    }

    // MARK: Kinds

    func testFreeTextKindsBecomeTheAppsWords() {
        let x = ReadingSchema.expandOtherItems([
            "other_items": [["kind": "insurance", "institution": "A", "type": "Term Life", "frequency": "Semi-annual"],
                            ["kind": "insurance", "institution": "B", "type": "Cardiac care"],
                            ["kind": "insurance", "institution": "C", "type": "Private car", "frequency": "Single premium"],
                            ["kind": "fd", "institution": "D", "type": "On maturity"],
                            ["kind": "loan", "institution": "E", "type": "Credit card"],
                            ["kind": "loan", "institution": "F", "type": "Housing"]],
        ])
        let policies = x["insurance_policies"]?.array ?? []
        XCTAssertEqual(policies.map { $0["kind"]?.string }, ["term", "other", "vehicle"])
        XCTAssertEqual(policies.map { $0["frequency"]?.string }, ["half_yearly", nil, "single"])
        XCTAssertEqual(x["fixed_deposits"]?.array?.first?["payout"]?.string, "cumulative")
        XCTAssertEqual(x["loans"]?.array?.map { $0["kind"]?.string }, ["card", "home"])
        let unsure = x["unsure"]?.array ?? []
        XCTAssertEqual(unsure.count, 1, "only the word it couldn't place")
        XCTAssertTrue(unsure.first?["why"]?.string?.contains("Cardiac care") == true)
    }

    // MARK: Models and cost

    func testModelIdsMatchExactlyOrWithADate() {
        XCTAssertTrue(ModelMix.sameModel("claude-opus-5", "claude-opus-5"))
        XCTAssertTrue(ModelMix.sameModel("claude-opus-5-20261001", "claude-opus-5"))
        XCTAssertFalse(ModelMix.sameModel("claude-opus-5-5", "claude-opus-5"))
        XCTAssertEqual(ModelMix.answering("claude-opus-5-5", chosen: ModelMix.fable).name, "Opus 5.5")
        XCTAssertEqual(ModelMix.answering("claude-opus-5-5", chosen: ModelMix.fable).inputPerMillion, 4)
    }

    /// The stream names the model a mid-stream fallback switched to, and each attempt is priced at its own model's rates.
    func testEachAttemptIsPricedAtItsOwnModel() throws {
        var c = StreamCollector()
        for line in [
            #"data: {"type":"message_start","message":{"model":"claude-fable-5-2","usage":{"input_tokens":1000,"output_tokens":1}}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"fallback","from":{"model":"claude-fable-5-2"},"to":{"model":"claude-opus-5-5"}}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":600,"iterations":[{"model":"claude-fable-5-2","input_tokens":1000,"output_tokens":100},{"model":"claude-opus-5-5","input_tokens":1000,"output_tokens":500}]}}"#,
        ] { try c.take(line) }
        let a = c.answer
        XCTAssertEqual(a.fallbackTo, "claude-opus-5-5")
        XCTAssertEqual(a.iterations.map(\.model), ["claude-fable-5-2", "claude-opus-5-5"])
        let attempts = a.iterations.map { ReadResult.Attempt(model: $0.model, usage: $0.usage) }
        let want = ModelMix.fable.cost(TokenUsage(input: 1000, output: 100)) + 1000 * 4 / 1e6 + 500 * 20 / 1e6
        XCTAssertEqual(ModelMix.cost(attempts, chosen: ModelMix.fable), want, accuracy: 0.000001)
    }

    /// A read that fails after spending tokens is counted on the file; a missing key is not sent to the stronger model.
    func testFailedReadsAreCountedAndOnlyTheRightErrorsRetry() async throws {
        final class Failing: ReadingModel, @unchecked Sendable {
            var asked: [String] = []
            var error: Error
            init(_ e: Error) { error = e }
            func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { [:] }
            func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
                asked.append(choice.id)
                throw error
            }
        }
        let spent = PaidFailure(error: .refused, attempts: [.init(model: "claude-sonnet-5-5", usage: TokenUsage(input: 1000, output: 500))])
        let model = Failing(spent)
        let (engine, root) = try await engine(model, "x")
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let r = await upload(engine, root, "statement.txt", "A made-up statement that both models decline")
        guard case .failed? = r?.outcome else { return XCTFail("\(String(describing: r?.outcome))") }
        XCTAssertEqual(model.asked, ["claude-sonnet-5-5", "claude-fable-5-2"], "a refusal is worth a stronger try")
        let doc = try await engine.store.document(r!.documentId!)
        XCTAssertEqual(doc?.readCost ?? 0, 2 * ModelMix.sonnet.cost(TokenUsage(input: 1000, output: 500)), accuracy: 0.000001,
                       "both failed tries are counted (each priced at the model that answered)")

        model.error = ClaudeError.noKey
        model.asked = []
        _ = await upload(engine, root, "another.txt", "Another made-up statement, read without a key")
        XCTAssertEqual(model.asked, ["claude-sonnet-5-5"], "no key: no second try")
        XCTAssertFalse(DocumentReader.worthAStrongerTry(CancellationError()))
        XCTAssertTrue(DocumentReader.worthAStrongerTry(ClaudeError.busy(529, "overloaded", nil)))
        await engine.stop()
    }

    /// The model test counts its reads from its own files, and stores what each read cost, failures included.
    func testTheModelTestCountsReadsAndFailedCosts() async throws {
        let cases = try ModelCheck.cases(quick: true)
        XCTAssertEqual(ModelCheck.readCount(cases), cases.filter(\.email).count * 2 + cases.filter { !$0.email }.count * 3)
        final class Cut: ReadingModel, @unchecked Sendable {
            func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue { [:] }
            func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
                throw PaidFailure(error: .tooLong, attempts: [.init(model: choice.id, usage: TokenUsage(input: 2000, output: 64000))])
            }
        }
        let run = await ModelCheck.read(cases[0], with: ModelMix.sonnet, reader: Cut())
        XCTAssertNotNil(run.error)
        XCTAssertEqual(run.cost, ModelMix.sonnet.cost(TokenUsage(input: 2000, output: 64000)), accuracy: 0.000001)
    }
}
