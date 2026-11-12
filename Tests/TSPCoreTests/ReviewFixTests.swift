import XCTest
@testable import TSPCore

/// Checks for the fixes made after the stage 1 review. Made-up names, numbers and funds only.
final class ReviewFixTests: XCTestCase {
    var engine: Engine!
    var root: URL!
    var model: PipelineTests.ScriptedModel!
    var me = 0, mother = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspf-\(UUID().uuidString.prefix(6))", isDirectory: true)
        model = PipelineTests.ScriptedModel { _ in [:] }
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: model)
        try await engine.start()
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func addPeople() async throws {
        me = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "Add person")
        mother = try await engine.store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "Add person")
    }

    // MARK: Privacy

    /// Option (b): names go as they are, UPI ids stay hidden, nothing else in the narration changes.
    func testWrappedAndNEFTNarrationsKeepNamesButHideUPIIds() {
        let text = """
        12/10/2026 UPI/DR/412345678906/ANJALI
        KAPOOR/ICIC/anjali.k@okicici/Gift 1,000.00
        13/10/2026 NEFT-HDFC0000123-VIKRAM MEHTA-Rent for October 15,000.00
        14/10/2026 IMPS/P2A/412345678907/Kiran/SBIN/kiran98@ybl 400.00
        15/10/2026 UPI/DR/412345678908/BLINKIT COMMERCE/YESB/blinkit@yesbank/Groceries 650.00
        """
        let out = Redactor(family: [.init(personId: 1, name: "Rohan Testkumar")]).redact(text).text
        for leaked in ["anjali.k@okicici", "kiran98@ybl"] {
            XCTAssertFalse(out.contains(leaked), "\(leaked) would be sent to Claude\n\(out)")
        }
        for kept in ["ANJALI", "KAPOOR", "VIKRAM MEHTA", "Kiran", "BLINKIT", "1,000.00", "15,000.00", "SBIN", "Groceries"] {
            XCTAssertTrue(out.contains(kept), "lost \(kept)\n\(out)")
        }
    }

    func testNothingIsReadBeforeFamilyNamesExist() async throws {
        model.script = { _ in XCTFail("nothing should be sent"); return [:] }
        let file = root.appendingPathComponent("statement.pdf")
        try PipelineTests.makePDF(PipelineTests.statementLines, to: file)
        let r = await engine.upload([file])
        guard case .failed(let message) = r.first?.outcome else { return XCTFail("should not read without names") }
        XCTAssertTrue(message.contains("family's names"))
        XCTAssertTrue(model.seen.isEmpty)
    }

    // MARK: Undo

    func testUndoIsRefusedWhileALaterChangeTouchesTheSameItem() async throws {
        try await addPeople()
        let acct = try await engine.store.add("accounts", ["kind": "bank", "institution": "Made Up Bank"], label: "Add account")
        let (_, upload) = try await engine.db.batch("Read made-up file", source: "upload") { tx in
            try await tx.insert("transactions", ["account_id": .number(Double(acct)), "date": "2026-10-05", "description": "UPI/LOCAL SHOP/x",
                                                 "amount": 300, "direction": "out", "category": "Other", "dedup_key": "u1"])
        }
        let t = try await engine.store.transactions(person: nil).first!
        _ = try await engine.setCategory(transaction: t, category: "Groceries", rememberSimilar: false)

        do {
            _ = try await engine.store.undo(batch: upload)
            XCTFail("undo should be refused while the category change is in the way")
        } catch let e as Store.UndoError {
            XCTAssertTrue(e.localizedDescription.contains("Category: Groceries"), e.localizedDescription)
        }
        var count = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(count, 1, "nothing changed by the refused undo")

        let category = try await engine.store.batches().first { $0.label == "Category: Groceries" }!
        _ = try await engine.store.undo(batch: category.id)
        _ = try await engine.store.undo(batch: upload)
        count = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(count, 0)
    }

    func testUndoStillWorksAfterAPriceRefresh() async throws {
        let (_, batch) = try await engine.db.batch("Read made-up CAS", source: "upload") { tx in
            try await tx.insert("holdings", ["kind": "mutual_fund", "name": "Made Up Fund", "isin": "INF000X01ZZ9", "units": 10, "currency": "INR"])
        }
        try await engine.db.transaction { tx in
            try await tx.execute("select set_config('tsp.skip_log', 'on', true)")
            try await tx.execute("update holdings set last_price = 12.5, last_price_date = current_date, price_source = 'AMFI'")
        }
        _ = try await engine.store.undo(batch: batch)
        let count = try await engine.db.scalarInt("select count(*) from holdings")
        XCTAssertEqual(count, 0)
    }

    // MARK: Transfers

    func testRealFamilyTransferIsMarkedAndCanBeUndone() async throws {
        try await addPeople()
        let mine = try await engine.store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "number": "000011112222",
                                                           "person_id": .number(Double(me))], label: "a")
        let hers = try await engine.store.add("accounts", ["kind": "bank", "institution": "Other Bank", "number": "000033334444",
                                                           "person_id": .number(Double(mother))], label: "b")
        try await engine.store.add("transactions", ["account_id": .number(Double(mine)), "date": "2026-10-05",
                                                    "description": "UPI/MEERA TESTKUMAR/x@okaxis/Home", "amount": 5000, "direction": "out",
                                                    "dedup_key": "f1"], label: "t1")
        try await engine.store.add("transactions", ["account_id": .number(Double(hers)), "date": "2026-10-05",
                                                    "description": "UPI/CR/ROHAN TESTKUMAR/y@oksbi", "amount": 5000, "direction": "in",
                                                    "dedup_key": "f2"], label: "t2")
        try await engine.markTransfers()
        var marked = try await engine.db.scalarInt("select count(*) from transactions where is_transfer")
        XCTAssertEqual(marked, 2)
        let b = try await engine.store.batches().first { $0.label.contains("transfers") }!
        _ = try await engine.store.undo(batch: b.id)
        marked = try await engine.db.scalarInt("select count(*) from transactions where is_transfer")
        XCTAssertEqual(marked, 0)
    }

    // MARK: Restore

    func testFailedRestoreLeavesDataAsItWas() async throws {
        try await addPeople()
        let bogus = root.appendingPathComponent("not-a-dump.dump")
        try Data("not a database dump".utf8).write(to: bogus)
        XCTAssertThrowsError(try engine.server.restore(from: bogus))
        let people = try await engine.db.scalarInt("select count(*) from people")
        XCTAssertEqual(people, 2, "data must survive a failed restore")
    }

    // MARK: Mail

    func testSenderTickedLaterIsReadFromTheStart() async throws {
        try await addPeople()
        let box = try await engine.db.insert("mailboxes", ["person_id": .number(Double(me)), "provider": "gmail", "address": "test@example.com",
                                                          "secret_account": "made-up", "status": "active"])
        let sender = try await engine.db.insert("mail_senders", ["mailbox_id": .number(Double(box)), "address": "statements@madeupbank.example", "decision": "skip"])
        // Before the mailbox has been read, ticking needs no catch-up.
        try await engine.mail.setDecision(sender: sender, decision: "keep")
        var pending = try await engine.db.scalarText("select backfill_pending::text from mail_senders where id = $1", [.int(sender)])
        XCTAssertEqual(pending, "false")
        // After reading has begun, a newly ticked sender's earlier mail is read on the next run.
        try await engine.mail.setDecision(sender: sender, decision: "skip")
        try await engine.db.execute("update mailboxes set last_sync_at = now() where id = $1", [.int(box)])
        try await engine.mail.setDecision(sender: sender, decision: "keep")
        pending = try await engine.db.scalarText("select backfill_pending::text from mail_senders where id = $1", [.int(sender)])
        XCTAssertEqual(pending, "true")
    }

    // MARK: Claude stream

    func testMidStreamFallbackKeepsThePartialAnswer() throws {
        var c = StreamCollector()
        let events = [
            #"data: {"type":"message_start","message":{"model":"claude-fable-5-2"}}"#,
            #"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"{\"doc_type\":\"ba"}}"#,
            #"data: {"type":"content_block_start","index":1,"content_block":{"type":"fallback","from":{"model":"claude-fable-5-2"},"to":{"model":"claude-opus-4-8"}}}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"nk_statement\"}"}}"#,
            #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#,
        ]
        for e in events { try c.take(e) }
        XCTAssertEqual(JSONValue.parse(c.answer.text)?["doc_type"]?.string, "bank_statement")

        var refused = StreamCollector()
        try refused.take(#"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#)
        XCTAssertEqual(refused.answer.stopReason, "refusal", "the client turns this into a paid failure")
        XCTAssertEqual(c.answer.fallbackTo, "claude-opus-4-8", "a mid-stream fallback names the model that took over")
    }

    // MARK: Dollar rate

    func testUSHoldingsAreLeftOutRatherThanZeroWithoutARate() {
        let h = Holding(id: 1, accountId: nil, personId: nil, kind: "stock_us", name: "Example", isin: nil, symbol: "EXMPL", plan: nil, metal: nil,
                        units: 2, avgCost: 100, invested: 200, currency: "USD", lastPrice: 150, lastPriceDate: nil, priceSource: nil,
                        statementValue: nil, statementDate: nil, asOf: nil, notSure: false, note: nil, institution: nil, accountNumber: nil)
        XCTAssertNil(Portfolio.rupees(h, fx: nil))
        XCTAssertEqual(Portfolio.rupees(h, fx: 90), 27000)
    }
}

extension ReviewFixTests {
    /// Two different payments of the same amount on the same day stay two payments, even when one has an alert.
    func testDifferentSameAmountPaymentsAreNotMerged() async throws {
        try await addPeople()
        let people = try await engine.store.people()
        func apply(_ x: JSONValue) async throws {
            _ = try await engine.db.batch("probe", source: "upload") { tx in
                try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: []), documentId: nil, documentPerson: self.me, source: "upload").apply(x)
            }
        }
        let alert: JSONValue = ["doc_type": "bank_statement", "institution": "Made Up Bank",
                                "accounts": [["ref": "XXXX1234", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
                                "transactions": [["account_ref": "XXXX1234", "date": "2026-10-05", "description": "UPI debit", "amount": 500,
                                                  "direction": "out", "ref": "412345678901"]]]
        let statement: JSONValue = ["doc_type": "bank_statement", "institution": "Made Up Bank",
                                    "accounts": [["ref": "001234561234", "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
                                    "transactions": [
                                        ["account_ref": "001234561234", "date": "2026-10-05", "description": "UPI/DR/499999999999/SHOP B",
                                         "amount": 500, "direction": "out", "balance_after": 9500],
                                        ["account_ref": "001234561234", "date": "2026-10-05", "description": "UPI/DR/412345678901/SHOP A",
                                         "amount": 500, "direction": "out", "balance_after": 9000]]]
        try await apply(alert)
        try await apply(statement)
        let n = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(n, 2, "shop A (alert and statement) is one payment; shop B is another")
    }
}

extension ReviewFixTests {
    func testSavingAPasswordUnderATakenNameKeepsBoth() async throws {
        try await addPeople()
        _ = try await engine.addPDFPassword(label: "Made Up Bank · Me", secret: "made-up-one")
        _ = try await engine.addPDFPassword(label: "Made Up Bank · Me", secret: "made-up-two")
        XCTAssertEqual(engine.pdfPasswordLabels(), ["Made Up Bank · Me", "Made Up Bank · Me 2"])
    }

    func testRereadingAnFDKeepsKnownDetails() async throws {
        try await addPeople()
        let people = try await engine.store.people()
        func apply(_ x: JSONValue) async throws {
            _ = try await engine.db.batch("probe", source: "upload") { tx in
                try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: []), documentId: nil, documentPerson: self.me, source: "upload").apply(x)
            }
        }
        try await apply(["doc_type": "fd", "fixed_deposits": [["bank": "Made Up Bank", "number_ref": "FD123", "principal": 100000, "rate": 7.1,
                                                              "start_date": "2026-01-01", "maturity_date": "2027-01-01", "maturity_amount": 107300]]])
        try await apply(["doc_type": "fd", "fixed_deposits": [["bank": "Made Up Bank", "number_ref": "FD123", "principal": 100000]]])
        let rate = try await engine.db.scalarDouble("select rate from fixed_deposits")
        XCTAssertEqual(rate, 7.1, "a second read without the rate must not erase it")
    }
}
