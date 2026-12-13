import XCTest
import AppKit
import PDFKit
@testable import TSPCore

/// End-to-end reading with made-up statements and made-up passwords. Claude is replaced by a stand-in
/// that reads the text it is sent, so the test also shows exactly what would go to Claude.
final class PipelineTests: XCTestCase {
    var engine: Engine!
    var root: URL!
    var model: ScriptedModel!

    /// A stand-in for Claude: builds its answer from the text it receives, and records everything it was sent
    /// (instructions, text and answer format), so a password sent by any route would show up.
    final class ScriptedModel: ReadingModel, @unchecked Sendable {
        var seen: [String] = []
        var script: (String) -> JSONValue
        init(_ script: @escaping (String) -> JSONValue) { self.script = script }
        func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
            seen.append(system + "\n" + user + "\n" + schema.encodedString())
            return script(user)
        }
    }

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspp-\(UUID().uuidString.prefix(6))", isDirectory: true)
        model = ScriptedModel { _ in [:] }
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore([SecretService.claudeKey + "\u{1F}x": "made-up-key"]), model: model)
        try await engine.start()
        try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "Add person")
        try await engine.store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "Add person")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Writes a one-page PDF with real (extractable) text.
    static func makePDF(_ lines: [String], to url: URL, password: String? = nil) throws {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = NSMutableData()
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        var y: CGFloat = 800
        for line in lines {
            NSAttributedString(string: line, attributes: [.font: NSFont(name: "Helvetica", size: 10)!]).draw(at: CGPoint(x: 40, y: y))
            y -= 16
        }
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        if let password {
            let doc = PDFDocument(data: data as Data)!
            XCTAssertTrue(doc.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: password + "-owner"]))
        } else {
            try (data as Data).write(to: url)
        }
    }

    static let statementLines = [
        "State Bank of India",
        "Statement of Account",
        "Customer Name : ROHAN TESTKUMAR",
        "Account No: 001234567890",
        "PAN: ABCDE1234F   Mobile: 9876543210",
        "Period: 01/10/2026 to 31/10/2026",
        "Opening Balance 10,000.00",
        "02/10/2026 PENSION CREDIT PCDA 25,000.00 Cr 35,000.00",
        "05/10/2026 UPI/ANAND KRISHNAN/okaxis/Rent 12,000.00 Dr 23,000.00",
        "09/10/2026 POS SWIGGY BANGALORE 500.00 Dr 22,500.00",
        "Closing Balance 22,500.00",
    ]

    func bankAnswer(_ text: String) -> JSONValue {
        // Statements go to Claude as they are (option A), so the stand-in copies the printed account number and names.
        let acct = text.range(of: #"\b\d{12}\b"#, options: .regularExpression).map { String(text[$0]) } ?? "unknown"
        let holder: JSONValue = text.contains("ROHAN TESTKUMAR") ? "ROHAN TESTKUMAR" : .null
        let payee = text.contains("ANAND KRISHNAN") ? "ANAND KRISHNAN" : "someone"
        return [
            "doc_type": "bank_statement", "institution": "SBI", "holder": holder, "statement_date": "2026-10-31",
            "period_start": "2026-10-01", "period_end": "2026-10-31", "statement_total": nil,
            "accounts": [["ref": .string(acct), "kind": "bank", "institution": "SBI", "name": "Savings", "holder": holder,
                          "opening_balance": 10000, "closing_balance": 22500, "currency": "INR"]],
            "holdings": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
            "transactions": [
                ["account_ref": .string(acct), "date": "2026-10-02", "description": "PENSION CREDIT PCDA", "amount": 25000, "direction": "in", "balance_after": 35000, "ref": nil],
                ["account_ref": .string(acct), "date": "2026-10-05", "description": .string("UPI/\(payee)/okaxis/Rent"), "amount": 12000, "direction": "out", "balance_after": 23000, "ref": nil],
                ["account_ref": .string(acct), "date": "2026-10-09", "description": "POS SWIGGY BANGALORE", "amount": 500, "direction": "out", "balance_after": 22500, "ref": nil],
            ],
        ]
    }

    func testBankStatementIsReadCheckedAndUndoable() async throws {
        model.script = bankAnswer
        let file = root.appendingPathComponent("sbi-october.pdf")
        try Self.makePDF(Self.statementLines, to: file)

        let results = await engine.upload([file])
        guard case .done(let summary) = results.first?.outcome else { return XCTFail("not read: \(String(describing: results.first?.outcome))") }
        XCTAssertEqual(summary.transactions, 3)
        XCTAssertEqual(summary.notSure, 0, "totals should add up")

        // The statement goes to Claude as it is (Harsh, 2026-11-12, option A).
        let sent = model.seen.joined()
        for printed in ["001234567890", "ABCDE1234F", "9876543210", "25,000.00", "ROHAN TESTKUMAR"] {
            XCTAssertTrue(sent.contains(printed), "\(printed) should go as printed")
        }

        // Saved as printed.
        let accounts = try await engine.store.accounts()
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.number, "001234567890")
        XCTAssertEqual(accounts.first?.personId, 1)
        let banks = try await engine.store.bankAccounts(person: nil)
        XCTAssertEqual(banks.first?.balance, 22500)
        let txns = try await engine.store.transactions(person: nil)
        XCTAssertEqual(txns.count, 3)
        XCTAssertTrue(txns.contains { $0.description.contains("ANAND KRISHNAN") }, "payee kept")
        XCTAssertEqual(txns.first { $0.description.contains("PENSION") }?.category, "Pension")
        XCTAssertEqual(txns.first { $0.description.contains("SWIGGY") }?.category, "Food")

        // The same statement again (a different file) adds nothing new.
        let again = root.appendingPathComponent("sbi-october-printed.pdf")
        try Self.makePDF(Self.statementLines + [" "], to: again)
        let second = await engine.upload([again])
        guard case .done(let s2) = second.first?.outcome else { return XCTFail("second read failed") }
        XCTAssertEqual(s2.transactions, 0)
        XCTAssertEqual(s2.duplicates, 3)
        let count = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(count, 3)

        // The exact same file is recognised before reading.
        let third = await engine.upload([file])
        XCTAssertEqual(third.first?.outcome, .duplicate(existingId: results.first!.documentId!))

        // Undo the first read.
        let batch = try await engine.store.batches().first { $0.label.contains("sbi-october.pdf") }!
        _ = try await engine.store.undo(batch: batch.id)
        let left = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(left, 0)
    }

    func testStatementThatDoesNotAddUpIsMarkedNotSure() async throws {
        model.script = { text in
            var a = self.bankAnswer(text).object!
            var accounts = a["accounts"]!.array!
            var acct = accounts[0].object!
            acct["closing_balance"] = 99999
            accounts[0] = .object(acct)
            a["accounts"] = .array(accounts)
            return .object(a)
        }
        let file = root.appendingPathComponent("odd.pdf")
        try Self.makePDF(Self.statementLines, to: file)
        let r = await engine.upload([file])
        guard case .done(let s) = r.first?.outcome else { return XCTFail() }
        XCTAssertGreaterThan(s.notSure, 0)
        let doc = try await engine.store.document(r.first!.documentId!)
        XCTAssertEqual(doc?.status, "not_sure")
        let reviews = try await engine.store.openReviews()
        XCTAssertTrue(reviews.contains { $0.message.contains("don't add up") })
    }

    func testLockedPDFOpensWithKeychainPasswordOnly() async throws {
        model.script = bankAnswer
        let file = root.appendingPathComponent("locked.pdf")
        try Self.makePDF(Self.statementLines, to: file, password: "made-up-pass-1")
        XCTAssertTrue(TextExtractor.isLocked(file))

        let first = await engine.upload([file])
        XCTAssertEqual(first.first?.outcome, .locked)
        XCTAssertTrue(model.seen.isEmpty, "nothing is sent for a locked file")

        // A wrong made-up password leaves it locked; the right one opens it.
        _ = try await engine.addPDFPassword(label: "Wrong one", secret: "nope")
        var doc = try await engine.store.document(first.first!.documentId!)
        XCTAssertEqual(doc?.status, "locked")
        let opened = try await engine.addPDFPassword(label: "SBI · Me", secret: "made-up-pass-1")
        XCTAssertEqual(opened, 1)
        doc = try await engine.store.document(first.first!.documentId!)
        XCTAssertEqual(doc?.status, "done")
        XCTAssertEqual(doc?.passwordLabel, "SBI · Me")

        // The password is nowhere in the database.
        let dump = try await engine.db.jsonText("select string_agg(to_jsonb(d)::text, ' ')::text from documents d", [])
        XCTAssertFalse(dump.contains("made-up-pass-1"))
        let logs = try await engine.db.jsonText("select coalesce(string_agg(to_jsonb(c)::text, ' '), '')::text from change_log c", [])
        XCTAssertFalse(logs.contains("made-up-pass-1"))
        // The check can fail: the stand-in recorded the statement's own text, so a password sent by any route would be seen.
        XCTAssertTrue(model.seen.joined().contains("PENSION CREDIT PCDA"), "the recorder saw the text")
        XCTAssertFalse(model.seen.joined().contains("made-up-pass-1"))
    }

    /// The accepted exception (Harsh, 2026-11-12: "I don't think this is an issue."): when a statement's password is a number
    /// printed in it, such as the PAN on a CAS, that number goes to Claude as printed, with the rest of the text.
    func testAPasswordPrintedInTheStatementGoesAsPrinted() async throws {
        model.script = bankAnswer
        let file = root.appendingPathComponent("pan-locked.pdf")
        // A made-up customer id printed only in the added line, and also the file's password.
        XCTAssertFalse(Self.statementLines.joined().contains("CUST778899"), "the number appears only in the added line")
        try Self.makePDF(Self.statementLines + ["Customer ID: CUST778899"], to: file, password: "CUST778899")
        _ = try await engine.addPDFPassword(label: "SBI · Me", secret: "CUST778899")
        let r = await engine.upload([file])
        guard case .done? = r.first?.outcome else { return XCTFail("\(String(describing: r.first?.outcome))") }
        XCTAssertTrue(model.seen.joined().contains("Customer ID: CUST778899"), "printed in the statement, so it goes as printed")
    }

    /// A policy, loan, PPF or FD number written with slashes one month and without the next is one item, not two.
    func testNumbersWrittenTwoWaysAreOneItem() async throws {
        func answer(_ policy: String, _ loan: String, _ ppf: String, _ fd: String, _ date: String, fdAmount: Double = 100000, fdStart: String = "2026-01-15") -> JSONValue {
            ["doc_type": "insurance", "institution": "Test Life", "holder": "Rohan Testkumar", "statement_date": .string(date),
             "accounts": [], "holdings": [], "transactions": [], "investment_transactions": [], "unsure": [],
             "insurance_policies": [["insurer": "Test Life", "kind": "term", "number_ref": .string(policy), "sum_assured": 5000000]],
             "loans": [["lender": "Test Bank", "kind": "home", "number_ref": .string(loan), "outstanding": 900000, "as_of": .string(date)]],
             "ppf_accounts": [["institution": "Test Bank", "number_ref": .string(ppf), "balance": 150000, "as_of": .string(date)]],
             "fixed_deposits": [["bank": "Test Bank", "number_ref": .string(fd), "principal": .number(fdAmount), "start_date": .string(fdStart)]]]
        }
        let file1 = root.appendingPathComponent("september.txt"), file2 = root.appendingPathComponent("october.txt")
        try Data("Made-up policy, loan, PPF and FD advice for September".utf8).write(to: file1)
        try Data("Made-up policy, loan, PPF and FD advice for October".utf8).write(to: file2)
        model.script = { _ in answer("P/161114/01/2026/003456", "HL-0042-77", "PPF 1234 5678", "FD/99/01", "2026-09-30") }
        _ = await engine.upload([file1])
        // The FD's amount and start date differ too, so only the number can match it.
        model.script = { _ in answer("P161114012026003456", "HL004277", "PPF12345678", "fd9901", "2026-10-31", fdAmount: 100750, fdStart: "2026-01-20") }
        _ = await engine.upload([file2])
        let policies = try await engine.db.scalarInt("select count(*)::int from insurance_policies")
        let loans = try await engine.db.scalarInt("select count(*)::int from loans")
        let ppf = try await engine.db.scalarInt("select count(*)::int from ppf_accounts")
        let fds = try await engine.db.scalarInt("select count(*)::int from fixed_deposits")
        XCTAssertEqual([policies, loans, ppf, fds], [1, 1, 1, 1])
        XCTAssertNil(Importer.numberKey(" / "), "no letters or digits is no number")

        // A "number" that is only punctuation is saved as no number, so the next read finds the same policy.
        let file3 = root.appendingPathComponent("november.txt"), file4 = root.appendingPathComponent("december.txt")
        try Data("Made-up policy advice for November".utf8).write(to: file3)
        try Data("Made-up policy advice for December".utf8).write(to: file4)
        model.script = { _ in answer("-", "HL004277", "PPF12345678", "fd9901", "2026-11-30") }
        _ = await engine.upload([file3])
        model.script = { _ in answer("//", "HL004277", "PPF12345678", "fd9901", "2026-12-31") }
        _ = await engine.upload([file4])
        let dashes = try await engine.db.scalarInt("select count(*)::int from insurance_policies where number is null")
        XCTAssertEqual(dashes, 1)
    }

    /// A long statement with no account number printed, read in two parts, gives two half entries for one account; the
    /// totals check still runs on the first opening and the last closing balance.
    func testHalfEntriesForOneAccountKeepBothTotals() async throws {
        func row(_ date: String, _ amount: Double, _ balance: Double) -> JSONValue {
            ["account_ref": "", "date": .string(date), "description": "UPI made up", "amount": .number(amount), "direction": "out", "balance_after": .number(balance)]
        }
        func answer(closing: Double) -> JSONValue {
            ["doc_type": "bank_statement", "institution": "Test Bank", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
             "accounts": [["ref": "", "kind": "bank", "institution": "Test Bank", "opening_balance": 1000, "closing_balance": nil, "currency": "INR"],
                          ["ref": "", "kind": "bank", "institution": "Test Bank", "opening_balance": nil, "closing_balance": .number(closing), "currency": "INR"]],
             "holdings": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
             "transactions": [row("2026-10-03", 100, 900), row("2026-10-20", 200, 700)]]
        }
        let ok = root.appendingPathComponent("long-ok.txt"), off = root.appendingPathComponent("long-off.txt")
        try Data("A long made-up statement with no account number, adds up".utf8).write(to: ok)
        try Data("A long made-up statement with no account number, doesn't add up".utf8).write(to: off)
        model.script = { _ in answer(closing: 700) }
        guard case .done(let good)? = await engine.upload([ok]).first?.outcome else { return XCTFail() }
        XCTAssertEqual(good.notSure, 0, "first opening + rows = last closing")
        model.script = { _ in answer(closing: 650) }
        guard case .done(let bad)? = await engine.upload([off]).first?.outcome else { return XCTFail() }
        XCTAssertGreaterThan(bad.notSure, 0, "the opening balance from the first part is kept, so the gap is caught")
    }

    /// Two accounts whose refs have no letters or digits ("", "-") are never merged into one.
    func testBlankRefsDontMergeAccounts() {
        let merged = DocumentReader.merge([
            ["accounts": [["ref": "", "kind": "bank", "institution": "A Bank"]]],
            ["accounts": [["ref": "-", "kind": "card", "institution": "B Bank"]]],
        ])
        XCTAssertEqual(merged["accounts"]?.array?.count, 2)
    }

    func testCASThenPurchaseThenOlderCASIsChecked() async throws {
        // A made-up CAS with one fund in a folio.
        func cas(units: Double, date: String) -> JSONValue {
            [
                "doc_type": "cas", "institution": "CDSL", "holder": "Rohan Testkumar", "statement_date": .string(date), "period_start": nil,
                "period_end": .string(date), "statement_total": .number(units * 50),
                "accounts": [["ref": "99887766/12", "kind": "folio", "institution": "Test AMC", "name": nil, "holder": "Rohan Testkumar",
                              "opening_balance": nil, "closing_balance": nil, "currency": "INR"]],
                "holdings": [["account_ref": "99887766/12", "kind": "mutual_fund", "name": "Test Gold Fund - Direct Growth", "isin": "INF000T01GD1",
                              "symbol": nil, "plan": "direct", "metal": "gold", "units": .number(units), "price": 50, "value": .number(units * 50),
                              "invested": nil, "avg_cost": nil, "currency": "INR", "as_of": .string(date)]],
                "transactions": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
            ]
        }
        let lines = ["CDSL Consolidated Account Statement", "Folio No: 99887766/12", "Rohan Testkumar", "Test Gold Fund INF000T01GD1"]

        model.script = { _ in cas(units: 100, date: "2026-09-30") }
        let f1 = root.appendingPathComponent("cas-sep.pdf"); try Self.makePDF(lines + ["Sep"], to: f1)
        _ = await engine.upload([f1])
        var h = try await engine.store.holdings(person: nil)
        XCTAssertEqual(h.first?.units, 100)
        XCTAssertEqual(h.first?.metal, "gold")
        XCTAssertEqual(h.first?.personId, 1)

        // A purchase confirmation email after the CAS adds units.
        model.script = { _ in [
            "doc_type": "fund_confirmation", "institution": "Test AMC", "holder": "Rohan Testkumar", "statement_date": "2026-10-15",
            "period_start": nil, "period_end": nil, "statement_total": nil, "accounts": [], "holdings": [], "transactions": [],
            "investment_transactions": [["account_ref": nil, "date": "2026-10-15", "type": "sip", "name": "Test Gold Fund - Direct Growth",
                                         "isin": "INF000T01GD1", "symbol": nil, "kind": "mutual_fund", "units": 10, "price": 50, "amount": 500, "ref": "TXN1"]],
            "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
        ] }
        let f2 = root.appendingPathComponent("sip.pdf"); try Self.makePDF(["Units allotted SIP", "Test Gold Fund"], to: f2)
        _ = await engine.upload([f2])
        h = try await engine.store.holdings(person: nil)
        XCTAssertEqual(h.first?.units, 110)

        // The same purchase seen again in another email is not counted twice.
        let f3 = root.appendingPathComponent("sip-copy.pdf"); try Self.makePDF(["Units allotted SIP copy", "Test Gold Fund"], to: f3)
        _ = await engine.upload([f3])
        h = try await engine.store.holdings(person: nil)
        XCTAssertEqual(h.first?.units, 110)

        // An older-dated statement that disagrees is flagged instead of overwriting newer units.
        model.script = { _ in cas(units: 95, date: "2026-10-01") }
        let f4 = root.appendingPathComponent("cas-oct1.pdf"); try Self.makePDF(lines + ["Oct"], to: f4)
        _ = await engine.upload([f4])
        h = try await engine.store.holdings(person: nil)
        XCTAssertEqual(h.first?.units, 110)
        let reviews = try await engine.store.openReviews()
        XCTAssertTrue(reviews.contains { $0.message.contains("expected") }, "\(reviews.map(\.message))")

        // Gold funds show on the Gold and silver page and count once.
        let metalFunds = try await engine.store.metalFunds(person: nil)
        XCTAssertEqual(metalFunds.count, 1)
        let snap = try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: nil)
        XCTAssertEqual(snap.value("mutual_fund"), 110 * 50, accuracy: 0.01)
        XCTAssertEqual(snap.value("metal"), 0)
    }

    func testCategoryCorrectionIsRemembered() async throws {
        model.script = bankAnswer
        let file = root.appendingPathComponent("s.pdf"); try Self.makePDF(Self.statementLines, to: file)
        _ = await engine.upload([file])
        let rent = try await engine.store.transactions(person: nil).first { $0.description.contains("Rent") }!
        _ = try await engine.setCategory(transaction: rent, category: "Rent", rememberSimilar: true)
        let updated = try await engine.store.transactions(person: nil).first { $0.id == rent.id }!
        XCTAssertEqual(updated.category, "Rent")
        XCTAssertEqual(updated.categoryBy, "you")
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        XCTAssertEqual(rules.count, 1)
    }

    func testBackupRoundTripWithMadeUpPassphrase() async throws {
        model.script = bankAnswer
        let file = root.appendingPathComponent("s.pdf"); try Self.makePDF(Self.statementLines, to: file)
        _ = await engine.upload([file])
        try engine.backup.setPassphrase("made-up-backup-phrase")
        let drive = root.appendingPathComponent("pen-drive", isDirectory: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let image = try engine.backup.backUp(to: drive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
        // The image is encrypted: its bytes don't contain the made-up name or account number.
        let bytes = try Data(contentsOf: image)
        XCTAssertNil(bytes.range(of: Data("001234567890".utf8)))

        // Wrong passphrase is refused; the right one restores.
        do {
            try await engine.restore(from: image, passphrase: "wrong")
            XCTFail("a wrong passphrase restored")
        } catch {}
        try await engine.db.execute("delete from transactions")
        try await engine.restore(from: image, passphrase: "made-up-backup-phrase")
        let count = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(count, 3)
    }
}
