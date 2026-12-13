import Foundation
import Testing
@testable import TSPCore

/// Harsh's named user journeys (the journey map he approved on 13 December 2026). Each test is one scene a person goes
/// through in the app, from a paper arriving to the figure Harsh trusts, told in plain steps. The expected answers come
/// from decisions already recorded, never from the code. They run with the rest of the tests in GitHub's "Checks"
/// (.github/workflows/checks.yml), on made-up papers shaped like the family's real ones (the repository is public, so real
/// papers never go into git), with a stand-in for Claude that answers the way Claude reads those papers. Deposits that
/// must still be running are dated ten years after the day the journey runs, so no journey goes red on its own one day.
@Suite("Harsh's journeys", .serialized)
struct JourneyTests {

    // MARK: Journey 1

    @Test("Mom's bank statement is read once and her balance shows under her, never counted twice")
    func momsBankStatementCountsOnce() async throws {
        try await Household.run { home in
            // Harsh has typed in one fixed deposit of his own, so there is a total to compare against.
            try await home.addDeposit(for: home.harsh, bank: "Test Bank", amount: 100_000, from: "2026-01-01", to: Papers.tenYearsOn)
            #expect(try await home.netWorth(nil) == 100_000)
            #expect(try await home.netWorth(home.mom) == 0)

            // Mom's October statement arrives and is read.
            home.reader.answer = { _ in Papers.momsBankAnswer(Papers.october) }
            let file = try home.paper("mom-sbi-october.pdf", Papers.october.printed)
            let first = await home.engine.upload([file])
            guard case .done(let summary) = first.first?.outcome else {
                Issue.record("Mom's statement wasn't read: \(String(describing: first.first?.outcome))"); return
            }
            #expect(summary.transactions == 3)
            #expect(summary.notSure == 0, "the October statement adds up, so nothing should wait for Harsh")

            // Her account is hers, with the closing balance the bank printed.
            let accounts = try await home.engine.store.accounts()
            #expect(accounts.count == 1)
            #expect(accounts.first?.personId == home.mom)
            #expect(try await home.engine.store.bankAccounts(person: home.mom).first?.balance == 51_500)

            // Everyone's net worth goes up by exactly her balance; Harsh's own stays as it was.
            #expect(try await home.netWorth(nil) == 151_500)
            #expect(try await home.netWorth(home.mom) == 51_500)
            #expect(try await home.netWorth(home.harsh) == 100_000)
            #expect(try await home.cards(.notSure).isEmpty)

            // The same statement printed again (a different file) adds nothing and changes no total.
            let reprint = try home.paper("mom-sbi-october-reprint.pdf", Papers.october.printed + ["Printed again at the branch"])
            let second = await home.engine.upload([reprint])
            guard case .done(let again) = second.first?.outcome else { Issue.record("the reprint wasn't read"); return }
            #expect(again.transactions == 0)
            #expect(again.duplicates == 3)
            #expect(try await home.engine.db.scalarInt("select count(*)::int from transactions") == 3)
            #expect(try await home.netWorth(nil) == 151_500)

            // The very same file again is recognised before anything is sent to be read.
            let readsSoFar = home.reader.asked.count
            let third = await home.engine.upload([file])
            #expect(third.first?.outcome == .duplicate(existingId: first.first?.documentId ?? -1))
            #expect(home.reader.asked.count == readsSoFar)
            #expect(try await home.netWorth(nil) == 151_500)
        }
    }

    // MARK: Journey 2

    @Test("A statement that doesn't add up is read again by the stronger model, and waits in Needs you if it still doesn't")
    func statementThatDoesNotAddUp() async throws {
        try await Household.run { home in
            // November: the quicker model misreads one payment (₹1,500 read as ₹15,000), so the totals are off. The
            // stronger model reads it right, its answer is kept, and nothing waits for Harsh (Harsh, 2026-11-12:
            // statements are read again only when the numbers don't add up).
            home.reader.answer = { model in
                model.id == ModelMix.statementRecheck.id ? Papers.momsBankAnswer(Papers.november)
                    : Papers.momsBankAnswer(Papers.november, misreadLastRowAs: 15_000)
            }
            let november = try home.paper("mom-sbi-november.pdf", Papers.november.printed)
            let read = await home.engine.upload([november])
            guard case .done(let summary) = read.first?.outcome, let id = read.first?.documentId else {
                Issue.record("November wasn't read: \(String(describing: read.first?.outcome))"); return
            }
            #expect(home.reader.asked == [ModelMix.statementFirst.id, ModelMix.statementRecheck.id])
            #expect(summary.notSure == 0)
            let doc = try await home.engine.store.document(id)
            #expect(doc?.status == "done")
            #expect(doc?.readBy?.contains("checked by \(ModelMix.statementRecheck.name)") == true)
            #expect(try await home.engine.store.bankAccounts(person: home.mom).first?.balance == 63_000)
            #expect(try await home.cards(.notSure).isEmpty)

            // December: a page is missing, so even the stronger model's careful read leaves the totals ₹1,500 off.
            // The file is marked "not sure" and one card waits in Needs you, naming the file.
            home.reader.asked = []
            home.reader.answer = { _ in Papers.momsBankAnswer(Papers.december) }
            let december = try home.paper("mom-sbi-december.pdf", Papers.december.printed)
            let second = await home.engine.upload([december])
            guard case .done(let unsure) = second.first?.outcome, let decId = second.first?.documentId else {
                Issue.record("December wasn't read: \(String(describing: second.first?.outcome))"); return
            }
            #expect(home.reader.asked == [ModelMix.statementFirst.id, ModelMix.statementRecheck.id])
            #expect(unsure.notSure == 1)
            #expect(try await home.engine.store.document(decId)?.status == "not_sure")
            let waiting = try await home.cards(.notSure)
            #expect(waiting.count == 1)
            #expect(waiting.first?.title.contains("don't add up") == true)
            #expect(waiting.first?.title.contains("1,500") == true)
            #expect(waiting.first?.detail == "mom-sbi-december.pdf")

            // Harsh looks, presses "Looks right", and the card is gone.
            if let review = waiting.first?.refId { try await home.engine.store.resolveReview(review, status: "ok") }
            #expect(try await home.cards(.notSure).isEmpty)
        }
    }

    // MARK: Journey 8

    @Test("Mom's fixed deposit matures, keeps counting, and Needs you asks whether it was closed or renewed")
    func momsDepositMatures() async throws {
        try await Household.run { home in
            // Mom's deposit summary lists three deposits: two matured on 15 November 2026, one runs ten more years.
            home.reader.answer = { _ in Papers.momsDepositsAnswer }
            let file = try home.paper("mom-sbi-deposits.pdf", Papers.depositsPrinted)
            let read = await home.engine.upload([file])
            guard case .done(let summary) = read.first?.outcome else {
                Issue.record("Mom's deposit summary wasn't read: \(String(describing: read.first?.outcome))"); return
            }
            #expect(summary.others == 3)
            #expect(summary.notSure == 0)
            let deposits = try await home.engine.store.fixedDeposits(person: home.mom)
            #expect(deposits.count == 3)
            let first = try #require(deposits.first { $0.number == "TD-0101" })
            let second = try #require(deposits.first { $0.number == "TD-0102" })

            // A matured deposit not yet marked closed or renewed keeps counting (Harsh, 2026-11-13: "yes i also like
            // option 1"), and each one asks in Needs you; the one still running doesn't.
            #expect(try await home.deposits(home.mom) == 650_000)
            #expect(try await home.netWorth(nil) == 650_000)
            #expect(try await home.cards(.matured).compactMap(\.refId).sorted() == [first.id, second.id].sorted())

            // The first was paid out: Harsh marks it closed. It leaves Mom's deposits and the family's net worth, and its
            // card goes; the second still asks.
            try await home.engine.store.edit("fixed_deposits", id: first.id, ["closed": true], label: "Mark fixed deposit closed")
            #expect(try await home.deposits(home.mom) == 450_000)
            #expect(try await home.netWorth(nil) == 450_000)
            #expect(try await home.cards(.matured).compactMap(\.refId) == [second.id])

            // The second was renewed: Harsh changes its dates on the Fixed deposits page. It keeps counting, and nothing
            // waits for him any more.
            try await home.engine.store.edit("fixed_deposits", id: second.id,
                                             ["start_date": "2026-11-15", "maturity_date": .string(Papers.tenYearsOn)], label: "Edit fixed deposit")
            #expect(try await home.deposits(home.mom) == 450_000)
            #expect(try await home.netWorth(nil) == 450_000)
            #expect(try await home.cards(.matured).isEmpty)
        }
    }
}

// MARK: - The household the journeys run in

/// A throwaway household: its own private database under /tmp, three made-up people (Harsh, his mother and his sister),
/// and a stand-in for Claude. Nothing here touches the real data folder, the keychain or the network.
final class Household: @unchecked Sendable {
    let root: URL
    let reader: StandInReader
    let engine: Engine
    private(set) var harsh = 0, mom = 0, sister = 0

    private init() {
        let folder = URL(fileURLWithPath: "/tmp/tspj-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let standIn = StandInReader()
        root = folder
        reader = standIn
        engine = Engine(paths: AppPaths(root: folder), secrets: MemorySecretStore([SecretService.claudeKey + "\u{1F}x": "made-up-key"]), model: standIn)
    }

    /// Runs one journey in a fresh household, and always clears it away afterwards.
    static func run(_ journey: (Household) async throws -> Void) async throws {
        let home = Household()
        do {
            try await home.engine.start()
            try FileManager.default.createDirectory(at: home.root.appendingPathComponent("papers"), withIntermediateDirectories: true)
            home.harsh = try await home.engine.store.add("people", ["name": "Harsh Testkumar", "label": "Me", "sort": 0], label: "Add person")
            home.mom = try await home.engine.store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "Add person")
            home.sister = try await home.engine.store.add("people", ["name": "Riya Testkumar", "label": "Sister", "sort": 2], label: "Add person")
            // A made-up dollar rate, so the totals never fetch one from the internet.
            try await home.engine.db.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', current_date, 90, 'made up')")
            try await journey(home)
        } catch {
            await home.close()
            throw error
        }
        await home.close()
    }

    private func close() async {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A one-page made-up paper with real text, as a bank would send it.
    func paper(_ name: String, _ lines: [String]) throws -> URL {
        let url = root.appendingPathComponent("papers").appendingPathComponent(name)
        try PipelineTests.makePDF(lines, to: url)
        return url
    }

    func addDeposit(for person: Int, bank: String, amount: Double, from start: String, to end: String) async throws {
        _ = try await engine.store.add("fixed_deposits", ["bank": .string(bank), "principal": .number(amount), "payout": "monthly",
                                                          "start_date": .string(start), "maturity_date": .string(end),
                                                          "person_id": .number(Double(person))], label: "Add fixed deposit")
    }

    /// Net worth as Home shows it: for everyone (nil) or one person.
    func netWorth(_ person: Int?) async throws -> Double {
        try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: person).net
    }

    /// The fixed deposits line on Home for one person.
    func deposits(_ person: Int?) async throws -> Double {
        try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: person).value("fd")
    }

    /// The cards of one kind waiting in Needs you.
    func cards(_ kind: NeedsYou.Kind) async throws -> [NeedsYou] {
        await engine.needsYou().filter { $0.kind == kind }
    }
}

/// Stands in for Claude: answers each read from a script and notes which model was asked, in order.
final class StandInReader: ReadingModel, @unchecked Sendable {
    var asked: [String] = []
    var answer: (ModelChoice) -> JSONValue = { _ in [:] }

    func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
        asked.append(choice.id)
        return ReadResult(value: answer(choice))
    }

    func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        try await read(system: system, user: user, schema: schema, with: ModelMix.statementFirst).value
    }
}

// MARK: - Made-up papers, shaped like the family's real ones

enum Papers {
    struct Row { var date: String; var text: String; var amount: Double; var direction: String; var after: Double }
    struct Statement {
        var start: String, end: String, opening: Double, closing: Double
        var rows: [Row]
        var printed: [String]
    }

    static let account = "001234567890"   // on scripts/made-up-values.txt

    /// Ten years after the day the journey runs, as "yyyy-MM-dd": a deposit that matures then is still running.
    static var tenYearsOn: String { Dates.iso(Dates.calendar.date(byAdding: .year, value: 10, to: Date())!) }

    /// "yyyy-MM-dd" as a bank prints it, "dd/MM/yyyy".
    static func printedDate(_ iso: String) -> String { iso.split(separator: "-").reversed().joined(separator: "/") }

    static func lines(_ period: String, _ opening: String, _ rows: [String], _ closing: String) -> [String] {
        ["State Bank of India", "Statement of Account", "Customer Name : MEERA TESTKUMAR", "Account No: \(account)",
         "Period: \(period)", "Opening Balance \(opening)"] + rows + ["Closing Balance \(closing)"]
    }

    static let october = Statement(
        start: "2026-10-01", end: "2026-10-31", opening: 40_000, closing: 51_500,
        rows: [Row(date: "2026-10-02", text: "PENSION CREDIT", amount: 25_000, direction: "in", after: 65_000),
               Row(date: "2026-10-05", text: "UPI/RENT/okaxis", amount: 12_000, direction: "out", after: 53_000),
               Row(date: "2026-10-11", text: "POS GROCERY STORE", amount: 1_500, direction: "out", after: 51_500)],
        printed: lines("01/10/2026 to 31/10/2026", "40,000.00",
                         ["02/10/2026 PENSION CREDIT 25,000.00 Cr 65,000.00",
                          "05/10/2026 UPI/RENT/okaxis 12,000.00 Dr 53,000.00",
                          "11/10/2026 POS GROCERY STORE 1,500.00 Dr 51,500.00"], "51,500.00"))

    static let november = Statement(
        start: "2026-11-01", end: "2026-11-30", opening: 51_500, closing: 63_000,
        rows: [Row(date: "2026-11-02", text: "PENSION CREDIT", amount: 25_000, direction: "in", after: 76_500),
               Row(date: "2026-11-05", text: "UPI/RENT/okaxis", amount: 12_000, direction: "out", after: 64_500),
               Row(date: "2026-11-14", text: "POS MEDICAL STORE", amount: 1_500, direction: "out", after: 63_000)],
        printed: lines("01/11/2026 to 30/11/2026", "51,500.00",
                         ["02/11/2026 PENSION CREDIT 25,000.00 Cr 76,500.00",
                          "05/11/2026 UPI/RENT/okaxis 12,000.00 Dr 64,500.00",
                          "14/11/2026 POS MEDICAL STORE 1,500.00 Dr 63,000.00"], "63,000.00"))

    /// Page 2 is missing: a ₹1,500 payment that took the balance from 76,000 to 74,500 isn't in the file.
    static let december = Statement(
        start: "2026-12-01", end: "2026-12-31", opening: 63_000, closing: 74_500,
        rows: [Row(date: "2026-12-02", text: "PENSION CREDIT", amount: 25_000, direction: "in", after: 88_000),
               Row(date: "2026-12-05", text: "UPI/RENT/okaxis", amount: 12_000, direction: "out", after: 76_000)],
        printed: lines("01/12/2026 to 31/12/2026", "63,000.00",
                         ["02/12/2026 PENSION CREDIT 25,000.00 Cr 88,000.00",
                          "05/12/2026 UPI/RENT/okaxis 12,000.00 Dr 76,000.00",
                          "Page 1 of 2"], "74,500.00"))

    /// What Claude returns for one of Mom's statements. `misreadLastRowAs` makes the quicker model's mistake.
    static func momsBankAnswer(_ s: Statement, misreadLastRowAs misread: Double? = nil) -> JSONValue {
        var rows = s.rows
        if let misread { rows[rows.count - 1].amount = misread }
        return [
            "doc_type": "bank_statement", "institution": "State Bank of India", "holder": "MEERA TESTKUMAR",
            "statement_date": .string(s.end), "period_start": .string(s.start), "period_end": .string(s.end), "statement_total": nil,
            "accounts": [["ref": .string(account), "kind": "bank", "institution": "State Bank of India", "name": "Savings",
                          "holder": "MEERA TESTKUMAR", "opening_balance": .number(s.opening), "closing_balance": .number(s.closing), "currency": "INR"]],
            "transactions": .array(rows.map { r -> JSONValue in
                ["account_ref": .string(account), "date": .string(r.date), "description": .string(r.text), "amount": .number(r.amount),
                 "direction": .string(r.direction), "balance_after": .number(r.after), "ref": nil]
            }),
            "holdings": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
        ]
    }

    static var depositsPrinted: [String] {
        ["State Bank of India", "Term Deposit Summary", "Depositor : MEERA TESTKUMAR", "As on 01/12/2026",
         "Deposit TD-0101 amount 2,00,000.00 at 7.00% from 15/11/2023 to 15/11/2026, interest paid quarterly",
         "Deposit TD-0102 amount 1,50,000.00 at 7.10% from 15/11/2024 to 15/11/2026, interest paid quarterly",
         "Deposit TD-0103 amount 3,00,000.00 at 7.25% from 31/03/2026 to \(printedDate(tenYearsOn)), interest paid quarterly"]
    }

    static var momsDepositsAnswer: JSONValue {
        func deposit(_ ref: String, _ amount: Double, _ rate: Double, _ start: String, _ end: String) -> JSONValue {
            ["bank": "State Bank of India", "number_ref": .string(ref), "principal": .number(amount), "rate": .number(rate),
             "start_date": .string(start), "maturity_date": .string(end), "maturity_amount": nil, "payout": "quarterly"]
        }
        return [
            "doc_type": "fd", "institution": "State Bank of India", "holder": "MEERA TESTKUMAR", "statement_date": "2026-12-01",
            "period_start": nil, "period_end": nil, "statement_total": nil, "accounts": [], "transactions": [],
            "fixed_deposits": [deposit("TD-0101", 200_000, 7.0, "2023-11-15", "2026-11-15"),
                               deposit("TD-0102", 150_000, 7.1, "2024-11-15", "2026-11-15"),
                               deposit("TD-0103", 300_000, 7.25, "2026-03-31", tenYearsOn)],
            "holdings": [], "investment_transactions": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
        ]
    }
}
