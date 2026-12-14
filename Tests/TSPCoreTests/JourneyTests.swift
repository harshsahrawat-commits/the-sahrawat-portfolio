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

            // Her November savings statement shows the first deposit's money coming back, the third one's interest, a
            // new deposit opened and her groceries. The money coming back and the new deposit show as the deposit moving
            // and count on neither Spending nor Income; the interest stays her income (Harsh, 14 December 2026: "it is not
            // a spending ... when an FD matures, it is not an income", issue #143).
            try await home.read("mom-sbi-deposit-moves.pdf", Papers.depositMoves.printed, answer: Papers.momsBankAnswer(Papers.depositMoves))
            let back = try #require(try await home.row("FD CLOSURE PROCEEDS TD-0101"))
            #expect(Categorizer.shown(back.category, direction: back.direction) == "Fixed deposit matured")
            #expect(back.isTransfer)
            let opened = try #require(try await home.row("TRF TO FD TD-0104"))
            #expect(Categorizer.shown(opened.category, direction: opened.direction) == "Fixed deposit opened")
            #expect(opened.isTransfer)
            let interest = try #require(try await home.row("INT PD ON FD TD-0103"))
            #expect(interest.category == "Interest")
            #expect(!interest.isTransfer)
            #expect(try await home.flow("out", "2026-11", home.mom) == 1_500, "her spending is the groceries alone")
            #expect(try await home.flow("in", "2026-11", home.mom) == 5_400, "her income is the interest alone")
        }
    }

    // MARK: Journey 9

    @Test("Mom's loan statement raises what the family owes and lowers net worth, counted once as it is paid down")
    func momsLoanRaisesWhatIsOwed() async throws {
        try await Household.run { home in
            try await home.addDeposit(for: home.harsh, bank: "Test Bank", amount: 100_000, from: "2026-01-01", to: Papers.tenYearsOn)
            try await home.read("mom-sbi-october.pdf", Papers.october.printed, answer: Papers.momsBankAnswer(Papers.october))
            #expect(try await home.netWorth(nil) == 151_500)

            // Mom's loan statement for October: ₹3,00,000 still owed.
            try await home.read("mom-loan-october.pdf", Papers.loanPrinted("31/10/2026", "3,00,000.00"),
                                answer: Papers.momsLoanAnswer(asOf: "2026-10-31", owed: 300_000))
            #expect(try await home.owed(nil) == 300_000)
            #expect(try await home.owed(home.mom) == 300_000)
            #expect(try await home.owed(home.harsh) == 0)
            #expect(try await home.netWorth(home.mom) == 51_500 - 300_000)
            #expect(try await home.netWorth(nil) == 151_500 - 300_000)
            #expect(try await home.netWorth(home.harsh) == 100_000)

            // November's statement: she has paid it down to ₹2,92,000. It is still one loan, not a second one.
            try await home.read("mom-loan-november.pdf", Papers.loanPrinted("30/11/2026", "2,92,000.00"),
                                answer: Papers.momsLoanAnswer(asOf: "2026-11-30", owed: 292_000))
            #expect(try await home.engine.store.loans(person: nil).count == 1)
            #expect(try await home.owed(nil) == 292_000)
            #expect(try await home.netWorth(nil) == 151_500 - 292_000)

            // An older statement found later (September, ₹3,08,000) changes nothing: what's owed is today's figure.
            try await home.read("mom-loan-september.pdf", Papers.loanPrinted("30/09/2026", "3,08,000.00"),
                                answer: Papers.momsLoanAnswer(asOf: "2026-09-30", owed: 308_000))
            #expect(try await home.engine.store.loans(person: nil).count == 1)
            #expect(try await home.owed(nil) == 292_000)
            #expect(try await home.netWorth(nil) == 151_500 - 292_000)
        }
    }

    // MARK: Journey 16

    @Test("Everyone's view is Harsh's, Mom's and his sister's views added together, and anything with no owner waits in Needs you until Harsh says whose it is")
    func everyoneAddsUpFromEachPerson() async throws {
        try await Household.run { home in
            // Harsh: a deposit typed in, and half of the family flat. Mom: her bank statement, her loan, the other half
            // of the flat. His sister: a deposit typed in. No property papers yet, so the flat's figure is made up
            // (Harsh, 2026-12-13: simulate numbers where no paper exists). The flat is added with its two owners, as
            // every item has an owner (issue #27, option A).
            try await home.addDeposit(for: home.harsh, bank: "Test Bank", amount: 100_000, from: "2026-01-01", to: Papers.tenYearsOn)
            try await home.addDeposit(for: home.sister, bank: "Other Bank", amount: 75_000, from: "2026-02-01", to: Papers.tenYearsOn)
            try await home.read("mom-sbi-october.pdf", Papers.october.printed, answer: Papers.momsBankAnswer(Papers.october))
            try await home.read("mom-loan-october.pdf", Papers.loanPrinted("31/10/2026", "3,00,000.00"),
                                answer: Papers.momsLoanAnswer(asOf: "2026-10-31", owed: 300_000))
            _ = try await home.engine.store.addProperty(["name": "Family flat", "kind": "flat", "value": 8_000_000],
                                                        owners: [PropertyOwner(personId: home.harsh, share: 50), PropertyOwner(personId: home.mom, share: 50)],
                                                        label: "Add property")
            #expect(try await home.cards(.owner).isEmpty)

            let everyone = try await home.snapshot(nil)
            let people = try await [home.snapshot(home.harsh), home.snapshot(home.mom), home.snapshot(home.sister)]
            for kind in ["bank", "fd", "property"] {
                #expect(everyone.value(kind) == people.map { $0.value(kind) }.reduce(0, +), "\(kind) should add up across the family")
            }
            #expect(everyone.loans == people.map(\.loans).reduce(0, +))
            #expect(everyone.net == people.map(\.net).reduce(0, +))

            // The figures each person sees.
            #expect(everyone.net == 7_926_500)
            #expect(people[0].net == 100_000 + 4_000_000)
            #expect(people[1].net == 51_500 + 4_000_000 - 300_000)
            #expect(people[2].net == 75_000)
            // Mom's view shows none of Harsh's or his sister's deposits.
            #expect(people[1].value("fd") == 0)

            // A gold coin from before every item needed an owner (or from a paper whose holder TSP couldn't match) counts
            // under Everyone but in nobody's own view, so the views stop adding up and Needs you asks "Who owns this?"
            // (Harsh, 13 December 2026, issue #27: option A).
            let coin = try await home.engine.store.add("metals", ["metal": "gold", "form": "coin", "description": "Gold coin", "value": 200_000],
                                                       label: "A gold coin saved before owners were needed")
            let asking = try await home.cards(.owner)
            #expect(asking.map(\.refId) == [coin])
            #expect(asking.first?.title == "Who owns this?")
            #expect(asking.first?.detail == "Gold coin, worth ₹2,00,000")
            #expect(try await home.netWorth(nil) == 7_926_500 + 200_000)
            #expect(try await home.netWorth(home.mom) == people[1].net)

            // Harsh presses Mother on the card: the coin is hers, the card goes, and the views add up again.
            try await home.engine.store.setOwner("metals", id: coin, person: home.mom, words: asking.first?.detail)
            #expect(try await home.cards(.owner).isEmpty)
            let after = try await [home.snapshot(home.harsh), home.snapshot(home.mom), home.snapshot(home.sister)]
            #expect(after[1].net == people[1].net + 200_000)
            #expect(try await home.netWorth(nil) == after.map(\.net).reduce(0, +))
        }
    }

    // MARK: Journey 18

    @Test("Harsh undoes a mistake from History and everything goes back, then the statement can be read again")
    func undoFromHistory() async throws {
        try await Household.run { home in
            try await home.addDeposit(for: home.harsh, bank: "Test Bank", amount: 100_000, from: "2026-01-01", to: Papers.tenYearsOn)
            let file = try await home.read("mom-sbi-october.pdf", Papers.october.printed, answer: Papers.momsBankAnswer(Papers.october))
            #expect(try await home.netWorth(nil) == 151_500)

            // A typing slip: Harsh's deposit saved as ₹10,00,000. He undoes that edit from History.
            let deposit = try #require(try await home.engine.store.fixedDeposits(person: home.harsh).first)
            try await home.engine.store.edit("fixed_deposits", id: deposit.id, ["principal": 1_000_000], label: "Edit fixed deposit")
            #expect(try await home.netWorth(nil) == 1_051_500)
            let slip = try #require(try await home.change("Edit fixed deposit"))
            _ = try await home.engine.store.undo(batch: slip.id)
            #expect(try await home.engine.store.fixedDeposits(person: home.harsh).first?.principal == 100_000)
            #expect(try await home.netWorth(nil) == 151_500)

            // Mom's statement turns out to be the wrong one: he undoes its reading. Her rows, her account and her
            // balance all go, and the totals are back to before it arrived.
            let read = try #require(try await home.change("Read mom-sbi-october.pdf"))
            _ = try await home.engine.store.undo(batch: read.id)
            #expect(try await home.engine.db.scalarInt("select count(*)::int from transactions") == 0)
            #expect(try await home.engine.store.bankAccounts(person: home.mom).isEmpty)
            #expect(try await home.netWorth(nil) == 100_000)
            #expect(try await home.netWorth(home.mom) == 0)
            #expect(try await home.change("Read mom-sbi-october.pdf")?.undoneAt != nil)

            // Undoing it a second time is refused, and nothing changes.
            do {
                _ = try await home.engine.store.undo(batch: read.id)
                Issue.record("undoing the same change twice should be refused")
            } catch {
                #expect(error.localizedDescription == "This change was already undone.")
            }
            #expect(try await home.netWorth(nil) == 100_000)

            // The very same file uploaded again is read again (not turned away as already known) and counts once.
            try await home.upload(file, answer: Papers.momsBankAnswer(Papers.october))
            #expect(try await home.engine.db.scalarInt("select count(*)::int from transactions") == 3)
            #expect(try await home.netWorth(nil) == 151_500)
        }
    }

    // MARK: Money moved between the family

    @Test("Mom sends Harsh money: it shows as transferred money between family members and counts as neither her spending nor his income")
    func momSendsHarshMoney() async throws {
        try await Household.run { home in
            // Mom's December statement arrives first: her pension, groceries, and money she sent Harsh.
            try await home.read("mom-sbi-december.pdf", Papers.momSendsMoney.printed, answer: Papers.momsBankAnswer(Papers.momSendsMoney))
            let sent = try #require(try await home.row("NEFT TO HARSH TESTKUMAR"))
            #expect(sent.isTransfer)
            #expect(FamilyTransfers.shown(sent.category) == "Transferred money between family members")
            // Her spending is the groceries alone and her income the pension alone, before Harsh's statement is in TSP.
            #expect(try await home.flow("out", "2026-12", home.mom) == 1_500)
            #expect(try await home.flow("in", "2026-12", home.mom) == 25_000)
            #expect(try await home.flow("in", "2026-12", home.harsh) == 0)

            // Harsh's statement arrives: the money from Mom, her name cut short by his bank, and the same amount from a
            // friend on the same day. Each row is told by its own words, never paired by amount.
            try await home.read("harsh-kotak-december.pdf", Papers.harshGetsMoney.printed, answer: Papers.harshsBankAnswer(Papers.harshGetsMoney))
            #expect(try await home.row("NEFT CR/MEERA TESTKU/SBIN/family")?.isTransfer == true)
            #expect(try await home.row("UPI/CR/RAMU KUMAR/okaxis")?.isTransfer == false)
            #expect(try await home.flow("in", "2026-12", home.harsh) == 10_000, "the friend's money is Harsh's income")

            // The bank's words don't say what the friend's money was, so Needs you asks, and it counts under Other income
            // until Harsh picks (Harsh, 14 December 2026: "We can just keep using that list so that TSP can send any other
            // doubts or confusions it may have."). The money from Mom never asks: it is the family's own.
            #expect(try await home.cards(.unsorted).map(\.title) == ["What was this bank row?"])
            #expect(try await home.engine.unsortedRows().map(\.description) == ["UPI/CR/RAMU KUMAR/okaxis"])
            let friend = try #require(try await home.row("UPI/CR/RAMU KUMAR/okaxis"))
            #expect(friend.category == "Other income")
            _ = try await home.engine.setCategory(transaction: friend, category: "Gifts and family", rememberSimilar: true)
            #expect(try await home.cards(.unsorted).isEmpty, "nothing left to ask")
            #expect(try await home.row("UPI/CR/RAMU KUMAR/okaxis")?.category == "Gifts and family")

            // Everyone's Spending and Income count the money from outside the family once; the move between them, never.
            #expect(try await home.flow("out", "2026-12", nil) == 1_500)
            #expect(try await home.flow("in", "2026-12", nil) == 35_000)
            // Net worth is the two balances: the move changes where the money is, not how much the family has.
            #expect(try await home.netWorth(nil) == 116_500)
            #expect(try await home.netWorth(home.mom) == 76_500)
            #expect(try await home.netWorth(home.harsh) == 40_000)

            // Harsh notes what the money from the made-up mother was for. The note stays on his row, and the figures don't move.
            let received = try #require(try await home.row("NEFT CR/MEERA TESTKU/SBIN/family"))
            try await home.engine.store.setTransferNote(received.id, note: "Made up: share of the house rent")
            #expect(try await home.row("NEFT CR/MEERA TESTKU/SBIN/family")?.note == "Made up: share of the house rent")
            #expect(try await home.flow("in", "2026-12", home.harsh) == 10_000)
            #expect(try await home.netWorth(nil) == 116_500)

            // In Everyone's view he labels Mom's pension with her first name. The label shows on the row and gets its own
            // line under Pension on the Income page, and the pension still counts once.
            let pension = try #require(try await home.row("PENSION CREDIT"))
            try await home.engine.setLabel(transaction: pension, label: "Meera's pension", repeatFor: "PENSION CREDIT")
            #expect(try await home.row("PENSION CREDIT")?.label == "Meera's pension")
            #expect(try await home.engine.store.labelTotals(direction: "in", month: "2026-12", person: nil)
                    == [Store.LabelTotal(category: "Pension", label: "Meera's pension", total: 25_000, count: 1)])
            #expect(try await home.flow("in", "2026-12", nil) == 35_000)
            #expect(try await home.netWorth(nil) == 116_500)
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

    /// Uploads one made-up paper that the stand-in reads as `answer`, checks it was read with nothing to check, and
    /// returns the file so the very same file can be uploaded again.
    @discardableResult
    func read(_ name: String, _ lines: [String], answer: JSONValue) async throws -> URL {
        let file = try paper(name, lines)
        try await upload(file, answer: answer)
        return file
    }

    func upload(_ file: URL, answer: JSONValue) async throws {
        reader.answer = { _ in answer }
        let result = await engine.upload([file])
        guard case .done(let summary) = result.first?.outcome else {
            Issue.record("\(file.lastPathComponent) wasn't read: \(String(describing: result.first?.outcome))"); return
        }
        #expect(summary.notSure == 0, "\(file.lastPathComponent) should add up")
    }

    /// What Home shows for everyone (nil) or one person.
    func snapshot(_ person: Int?) async throws -> PortfolioSnapshot {
        try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: person)
    }

    /// Net worth as Home shows it: for everyone (nil) or one person.
    func netWorth(_ person: Int?) async throws -> Double { try await snapshot(person).net }

    /// What is owed (loans), as Home shows it.
    func owed(_ person: Int?) async throws -> Double { try await snapshot(person).loans }

    /// The fixed deposits line on Home for one person.
    func deposits(_ person: Int?) async throws -> Double { try await snapshot(person).value("fd") }

    /// The newest change in History with this label.
    func change(_ label: String) async throws -> ChangeBatch? {
        try await engine.store.batches().first { $0.label == label }
    }

    /// A bank row by its words, as the account pages list it.
    func row(_ words: String) async throws -> BankTransaction? {
        try await engine.store.transactions(person: nil).first { $0.description == words }
    }

    /// What the Spending ("out") or Income ("in") page adds up for one month, for everyone (nil) or one person.
    func flow(_ direction: String, _ month: String, _ person: Int?) async throws -> Double {
        try await engine.store.categoryTotals(direction: direction, month: month, person: person).map(\.total).reduce(0, +)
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

    /// Mom's December: her pension, groceries, and money she sends Harsh.
    static let momSendsMoney = Statement(
        start: "2026-12-01", end: "2026-12-31", opening: 63_000, closing: 76_500,
        rows: [Row(date: "2026-12-02", text: "PENSION CREDIT", amount: 25_000, direction: "in", after: 88_000),
               Row(date: "2026-12-05", text: "NEFT TO HARSH TESTKUMAR", amount: 10_000, direction: "out", after: 78_000),
               Row(date: "2026-12-11", text: "POS GROCERY STORE", amount: 1_500, direction: "out", after: 76_500)],
        printed: lines("01/12/2026 to 31/12/2026", "63,000.00",
                         ["02/12/2026 PENSION CREDIT 25,000.00 Cr 88,000.00",
                          "05/12/2026 NEFT TO HARSH TESTKUMAR 10,000.00 Dr 78,000.00",
                          "11/12/2026 POS GROCERY STORE 1,500.00 Dr 76,500.00"], "76,500.00"))

    /// Mom's November: the first deposit paid out, the third one's interest, a new deposit and groceries.
    static let depositMoves = Statement(
        start: "2026-11-01", end: "2026-11-30", opening: 10_000, closing: 113_900,
        rows: [Row(date: "2026-11-16", text: "FD CLOSURE PROCEEDS TD-0101", amount: 200_000, direction: "in", after: 210_000),
               Row(date: "2026-11-17", text: "INT PD ON FD TD-0103", amount: 5_400, direction: "in", after: 215_400),
               Row(date: "2026-11-20", text: "TRF TO FD TD-0104", amount: 100_000, direction: "out", after: 115_400),
               Row(date: "2026-11-25", text: "POS GROCERY STORE", amount: 1_500, direction: "out", after: 113_900)],
        printed: lines("01/11/2026 to 30/11/2026", "10,000.00",
                         ["16/11/2026 FD CLOSURE PROCEEDS TD-0101 2,00,000.00 Cr 2,10,000.00",
                          "17/11/2026 INT PD ON FD TD-0103 5,400.00 Cr 2,15,400.00",
                          "20/11/2026 TRF TO FD TD-0104 1,00,000.00 Dr 1,15,400.00",
                          "25/11/2026 POS GROCERY STORE 1,500.00 Dr 1,13,900.00"], "1,13,900.00"))

    static let harshsAccount = "000011112222"   // on scripts/made-up-values.txt

    /// Harsh's December: the money from Mom, her name cut short by his bank, and the same amount from a friend that day.
    static let harshGetsMoney = Statement(
        start: "2026-12-01", end: "2026-12-31", opening: 20_000, closing: 40_000,
        rows: [Row(date: "2026-12-05", text: "NEFT CR/MEERA TESTKU/SBIN/family", amount: 10_000, direction: "in", after: 30_000),
               Row(date: "2026-12-05", text: "UPI/CR/RAMU KUMAR/okaxis", amount: 10_000, direction: "in", after: 40_000)],
        printed: ["Kotak Mahindra Bank", "Statement of Account", "Customer Name : HARSH TESTKUMAR", "Account No: \(harshsAccount)",
                  "Period: 01/12/2026 to 31/12/2026", "Opening Balance 20,000.00",
                  "05/12/2026 NEFT CR/MEERA TESTKU/SBIN/family 10,000.00 Cr 30,000.00",
                  "05/12/2026 UPI/CR/RAMU KUMAR/okaxis 10,000.00 Cr 40,000.00", "Closing Balance 40,000.00"])

    /// What Claude returns for Harsh's statement.
    static func harshsBankAnswer(_ s: Statement) -> JSONValue {
        [
            "doc_type": "bank_statement", "institution": "Kotak Mahindra Bank", "holder": "HARSH TESTKUMAR",
            "statement_date": .string(s.end), "period_start": .string(s.start), "period_end": .string(s.end), "statement_total": nil,
            "accounts": [["ref": .string(harshsAccount), "kind": "bank", "institution": "Kotak Mahindra Bank", "name": "Savings",
                          "holder": "HARSH TESTKUMAR", "opening_balance": .number(s.opening), "closing_balance": .number(s.closing), "currency": "INR"]],
            "transactions": .array(s.rows.map { r -> JSONValue in
                ["account_ref": .string(harshsAccount), "date": .string(r.date), "description": .string(r.text), "amount": .number(r.amount),
                 "direction": .string(r.direction), "balance_after": .number(r.after), "ref": nil]
            }),
            "holdings": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "loans": [], "ppf_accounts": [], "unsure": [],
        ]
    }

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

    static func loanPrinted(_ date: String, _ owed: String) -> [String] {
        ["State Bank of India", "Loan Account Statement", "Borrower : MEERA TESTKUMAR", "Loan LN-2201, personal loan",
         "Statement as on \(date)", "Amount sanctioned 5,00,000.00 at 9.50% a year", "Monthly instalment 12,000.00",
         "Principal outstanding \(owed)"]
    }

    static func momsLoanAnswer(asOf: String, owed: Double) -> JSONValue {
        [
            "doc_type": "loan", "institution": "State Bank of India", "holder": "MEERA TESTKUMAR", "statement_date": .string(asOf),
            "period_start": nil, "period_end": nil, "statement_total": nil, "accounts": [], "transactions": [],
            "loans": [["lender": "State Bank of India", "kind": "personal", "number_ref": "LN-2201", "principal": 500_000,
                       "outstanding": .number(owed), "as_of": .string(asOf), "rate": 9.5, "emi": 12_000,
                       "start_date": "2023-01-01", "end_date": "2028-12-31"]],
            "holdings": [], "investment_transactions": [], "fixed_deposits": [], "insurance_policies": [], "ppf_accounts": [], "unsure": [],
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
