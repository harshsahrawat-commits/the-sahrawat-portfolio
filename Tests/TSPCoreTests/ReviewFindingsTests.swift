import XCTest
@testable import TSPCore

/// Problems found in the stage 1 review, written as tests that should pass once fixed.
/// Made-up names, numbers and funds only. Each test fails on the code as reviewed.
final class ReviewFindingsTests: XCTestCase {
    var engine: Engine!
    var root: URL!
    var me = 0, mother = 0

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore([SecretService.claudeKey + "\u{1F}x": "made-up-key"]),
                        model: PipelineTests.ScriptedModel { _ in [:] })
        try await engine.start()
        me = try await engine.store.add("people", ["name": "Rohan Testkumar", "label": "Me", "sort": 0], label: "Add person")
        mother = try await engine.store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "Add person")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func apply(_ x: JSONValue, person: Int?) async throws {
        let ppl = try await engine.store.people()
        _ = try await engine.db.batch("probe", source: "upload") { tx in
            try await Importer(tx: tx, people: ppl, categorizer: Categorizer(rules: []), documentId: nil, documentPerson: person, source: "upload").apply(x)
        }
    }

    /// Undoing an older change must not wipe a newer change to the same row.
    func testUndoOlderChangeKeepsNewerChange() async throws {
        let id = try await engine.store.add("holdings", ["kind": "mutual_fund", "name": "Made Up Index Fund", "units": 100,
                                                         "person_id": .number(Double(me))], label: "add")
        try await engine.store.edit("holdings", id: id, ["units": 110], label: "edit A")
        try await engine.store.edit("holdings", id: id, ["note": "later note"], label: "edit B")
        let a = try await engine.store.batches().first { $0.label == "edit A" }!
        _ = try await engine.store.undo(batch: a.id)
        let units = try await engine.db.scalarDouble("select units from holdings where id = $1", [.int(id)])
        let note = try await engine.db.scalarText("select note from holdings where id = $1", [.int(id)])
        XCTAssertEqual(units, 100, "edit A should be undone")
        XCTAssertEqual(note, "later note", "undoing edit A also wiped the later edit B")
    }

    /// Two family members with the same SIP (same fund, date, amount and units) must both be kept.
    func testSameSIPForTwoPeopleIsKeptTwice() async throws {
        func sip(_ folio: String, _ holder: String) -> JSONValue {
            ["doc_type": "fund_confirmation", "holder": .string(holder),
             "accounts": [["ref": .string(folio), "kind": "folio", "institution": "Made Up AMC", "currency": "INR"]],
             "investment_transactions": [["account_ref": .string(folio), "date": "2026-10-05", "type": "sip", "name": "Made Up Index Fund Direct Growth",
                                          "isin": "INF000X01AB1", "kind": "mutual_fund", "units": 12.345, "price": 405.02, "amount": 5000,
                                          "ref": .string("REF-" + folio)]]]
        }
        try await apply(sip("11112222", "Rohan Testkumar"), person: me)
        try await apply(sip("33334444", "Meera Testkumar"), person: mother)
        let n = try await engine.db.scalarInt("select count(*) from investment_txns")
        XCTAssertEqual(n, 2, "the mother's SIP was dropped as a duplicate of the first one")
    }

    /// A statement for one person must not take over another person's holding of the same fund.
    func testStatementDoesNotTakeOverAnotherPersonsHolding() async throws {
        let mothers = try await engine.store.add("holdings", ["kind": "mutual_fund", "name": "Made Up Index Fund", "isin": "INF000X01AB1",
                                                              "units": 50, "person_id": .number(Double(mother))], label: "add by hand")
        let cas: JSONValue = ["doc_type": "cas", "holder": "Rohan Testkumar", "statement_date": "2026-10-31",
                              "accounts": [["ref": "99990000", "kind": "folio", "institution": "Made Up AMC", "currency": "INR"]],
                              "holdings": [["account_ref": "99990000", "kind": "mutual_fund", "name": "Made Up Index Fund", "isin": "INF000X01AB1",
                                            "units": 80, "price": 400, "value": 32000, "currency": "INR"]]]
        try await apply(cas, person: me)
        let units = try await engine.db.scalarDouble("select units from holdings where id = $1", [.int(mothers)])
        XCTAssertEqual(units, 50, "the mother's holding was overwritten by my statement")
    }

    /// Unrelated payments of the same amount in two family accounts are not transfers.
    func testUnrelatedSameAmountsAreNotTransfers() async throws {
        let a = try await engine.store.add("accounts", ["kind": "bank", "institution": "Made Up Bank", "person_id": .number(Double(me))], label: "a")
        let b = try await engine.store.add("accounts", ["kind": "bank", "institution": "Other Made Up Bank", "person_id": .number(Double(mother))], label: "b")
        try await engine.store.add("transactions", ["account_id": .number(Double(a)), "date": "2026-10-05", "description": "UPI/SWIGGY/food",
                                                    "amount": 500, "direction": "out", "dedup_key": "p1"], label: "t1")
        try await engine.store.add("transactions", ["account_id": .number(Double(b)), "date": "2026-10-06", "description": "UPI/FROM A NEIGHBOUR",
                                                    "amount": 500, "direction": "in", "dedup_key": "p2"], label: "t2")
        try await engine.markTransfers()
        let n = try await engine.db.scalarInt("select count(*) from transactions where is_transfer")
        XCTAssertEqual(n, 0, "an unrelated food payment and an unrelated credit were both marked as transfers")
    }

    /// Payee names and UPI ids in bank narrations go to Claude as they are (Harsh's decisions of 2026-11-11);
    /// the long reference numbers beside them stay hidden.
    func testPayeeNamesAndUPIIdsGoAsTheyAre() {
        let text = """
        06/10/2026 UPI/CR/412345678902/PRIYA/HDFC/priya.s@oksbi/dinner 800.00
        07/10/2026 UPI-SUNITA DEVI-sunita@ybl-SBIN0001234-412345678903-Payment 300.00
        09/10/2026 TO TRANSFER-UPI/DR/412345678904/Ramesh/PUNB/ramesh1@okhdfcbank 250.00
        10/10/2026 UPI/DR/412345678905/SWIGGY/YESB/swiggy@ybl/food 450.00
        """
        let out = Redactor(family: [.init(personId: 1, name: "Rohan Testkumar")]).redact(text).text
        for kept in ["priya.s@oksbi", "sunita@ybl", "ramesh1@okhdfcbank", "swiggy@ybl", "PRIYA", "SUNITA DEVI", "Ramesh"] {
            XCTAssertTrue(out.contains(kept), "lost \(kept)\n\(out)")
        }
        for gone in ["412345678902", "412345678903", "412345678904", "412345678905"] {
            XCTAssertFalse(out.contains(gone), "\(gone) would be sent to Claude\n\(out)")
        }
        XCTAssertTrue(out.contains("SWIGGY"), "merchant names should stay so spending can be categorised")
    }
}
