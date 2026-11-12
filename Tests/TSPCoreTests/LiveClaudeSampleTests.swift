import XCTest
@testable import TSPCore

/// Reads four made-up sample files with the real Claude key and compares the answers with what the sample
/// expects. Runs only with TSP_LIVE_CLAUDE=1. Only made-up text is sent, prepared exactly as real files are (as printed, Redactor.prepare).
/// macOS asks once before the test may use the key in the keychain; the key itself is never printed.
final class LiveClaudeSampleTests: XCTestCase {
    func testRealClaudeReadsMadeUpFiles() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TSP_LIVE_CLAUDE"] == "1",
                          "set TSP_LIVE_CLAUDE=1 to read four made-up files with the real Claude key")
        let book = try SampleBook(today: Date())
        let client = ClaudeClient(secrets: Keychain())
        let family = SampleHousehold.members.enumerated().map { Redactor.FamilyMember(personId: $0.offset + 1, name: $0.element.name) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-live-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A locked bank statement, the CAS, the phone-scanned FD receipt and the Excel statement.
        for n in [2, 4, 6, 1] {
            let upload = book.uploads.first { $0.number == n }!
            let url = dir.appendingPathComponent(upload.fileName)
            try upload.data.write(to: url)
            let text = try TextExtractor.extract(url, passwords: SampleHousehold.savedPasswords).text
            let redaction = Redactor.prepare(text, family: family)
            let guess = Classifier.guess(text: text, fileName: upload.fileName)
            let started = Date()
            let raw = try await client.extract(system: ReadingSchema.system,
                                               user: ReadingSchema.userMessage(text: redaction.text, guess: guess, source: "an uploaded file"),
                                               schema: ReadingSchema.schema)
            // Both in the app's own shape: the format's shared other_items list expanded, as the app does before saving.
            let got = ReadingSchema.expandOtherItems(redaction.restore(DocumentReader.emptyToNull(raw)))
            let want = ReadingSchema.expandOtherItems(DocumentReader.emptyToNull(book.answers[n]!))
            let seconds = Int(Date().timeIntervalSince(started))
            compare(got, want, file: upload.fileName)
            print("LIVE \(upload.fileName): \(got["doc_type"]?.string ?? "?") in \(seconds)s, unsure: \(got["unsure"]?.array?.map { $0["what"]?.string ?? "" } ?? [])")
        }
    }

    func compare(_ got: JSONValue, _ want: JSONValue, file: String) {
        XCTAssertEqual(got["doc_type"], want["doc_type"], file)
        for list in ["transactions", "holdings", "fixed_deposits"] {
            XCTAssertEqual(got[list]?.array?.count ?? 0, want[list]?.array?.count ?? 0, "\(file): \(list)")
        }
        // Bank statements: the same balances and the same money in and out.
        if let w = want["accounts"]?.array?.first, w["kind"]?.string == "bank", let g = got["accounts"]?.array?.first {
            XCTAssertEqual(g["opening_balance"]?.double ?? 0, w["opening_balance"]?.double ?? 0, accuracy: 0.01, "\(file): opening")
            XCTAssertEqual(g["closing_balance"]?.double ?? 0, w["closing_balance"]?.double ?? 0, accuracy: 0.01, "\(file): closing")
            func net(_ v: JSONValue) -> Double {
                (v["transactions"]?.array ?? []).reduce(0) { $0 + ($1["direction"]?.string == "in" ? 1 : -1) * ($1["amount"]?.double ?? 0) }
            }
            XCTAssertEqual(net(got), net(want), accuracy: 0.01, "\(file): money in minus money out")
        }
        // Holdings: the same funds and shares with the same units.
        let wantUnits = Dictionary(uniqueKeysWithValues: (want["holdings"]?.array ?? []).compactMap { h in
            (h["isin"]?.string ?? h["symbol"]?.string).map { ($0, h["units"]?.double ?? 0) }
        })
        for h in got["holdings"]?.array ?? [] {
            guard let key = h["isin"]?.string ?? h["symbol"]?.string else { XCTFail("\(file): a holding without ISIN or symbol"); continue }
            XCTAssertEqual(h["units"]?.double ?? -1, wantUnits[key] ?? -2, accuracy: 0.001, "\(file): \(key)")
        }
        if let total = want["statement_total"]?.double {
            XCTAssertEqual(got["statement_total"]?.double ?? 0, total, accuracy: 0.01, "\(file): total")
        }
        // The scanned FD receipt: amount, rate and dates, and the smudged maturity value flagged rather than guessed.
        if let w = want["fixed_deposits"]?.array?.first, let g = got["fixed_deposits"]?.array?.first {
            XCTAssertEqual(g["principal"]?.double, w["principal"]?.double, file)
            XCTAssertEqual(g["rate"]?.double, w["rate"]?.double, file)
            XCTAssertEqual(g["maturity_date"]?.string, w["maturity_date"]?.string, file)
            XCTAssertNil(g["maturity_amount"]?.double, "\(file): the smudged value should not be guessed")
        }
    }
}
