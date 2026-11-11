import XCTest
@testable import TSPCore

/// Third review of stage 1 (after commit d7860e8). Made-up names, numbers and places only.
final class ReviewRound3Tests: XCTestCase {
    var engine: Engine!
    var root: URL!
    var me = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspr3-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore([SecretService.claudeKey + "\u{1F}x": "made-up-key"]),
                        model: PipelineTests.ScriptedModel { _ in [:] })
        try await engine.start()
        me = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "Add person")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func apply(_ x: JSONValue) async throws {
        let people = try await engine.store.people()
        _ = try await engine.db.batch("probe", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: []), documentId: nil, documentPerson: me, source: "upload").apply(x)
        }
    }

    func statement(_ rows: [(balance: Double, description: String)]) -> JSONValue {
        ["doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": "2026-10-31",
         "accounts": [["ref": "001234561234", "kind": "bank", "institution": "Made Up Bank", "currency": "INR",
                       "opening_balance": 30000, "closing_balance": .number(rows.last!.balance)]],
         "transactions": .array(rows.map { r in
             ["account_ref": "001234561234", "date": "2026-10-08", "description": .string(r.description), "amount": 5000,
              "direction": "out", "balance_after": .number(r.balance)]
         })]
    }

    /// Two SIP debits of the same amount on the same day through one mandate are two payments.
    func testSameDayDebitsSharingAMandateNumberAreBothKept() async throws {
        try await apply(statement([(25000, "ACH D- BSE LIMITED-1234567890"), (20000, "ACH D- BSE LIMITED-1234567890")]))
        let n = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(n, 2, "the second SIP debit was merged into the first")
    }

    /// The same statement read twice still adds nothing the second time.
    func testSameRowsReadTwiceAreKeptOnce() async throws {
        let s = statement([(25000, "ACH D- BSE LIMITED-1234567890"), (20000, "ACH D- BSE LIMITED-1234567890")])
        try await apply(s)
        try await apply(s)
        let n = try await engine.db.scalarInt("select count(*) from transactions")
        XCTAssertEqual(n, 2)
    }
}
