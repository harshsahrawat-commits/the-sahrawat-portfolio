import XCTest
@testable import TSPCore

/// Harsh's own labels on bank rows, given in Everyone's view (Harsh, 14 December 2026: "when we are viewing them together
/// as a family, um, we should have the option to attach certain labels to certain recurring money movement or even a
/// one-time movement"). The checks are the ones Harsh approved on 14 December 2026 (plans/fd-and-labels-checks.md), with
/// his answers (a), a label's own line and total under its category, and (b), the assistant may see labels. Made-up
/// people, banks, numbers and amounts only: Meera stands in for the mother and Tara for the sister.
final class LabelTests: XCTestCase {
    var root: URL!
    var engine: Engine!
    var store: Store { engine.store }
    var meera = 0
    var tara = 0

    static let salary = "NEFT CR/N123/MEERA TESTKU/MADE UP EMPLOYER SALARY"
    static let tenant = "NEFT CR/N456/MEERA TESTKU/MADE UP TENANT"
    /// The salary's payer, as Harsh picks it in the label box.
    static let payer = "MADE UP EMPLOYER SALARY"

    override func setUp() async throws {
        root = URL(fileURLWithPath: "/tmp/tspl-\(UUID().uuidString.prefix(6))", isDirectory: true)
        engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        meera = try await store.add("people", ["name": "Meera Testkumar", "label": "Mother", "sort": 1], label: "made up")
        tara = try await store.add("people", ["name": "Tara Testkumar", "label": "Sister", "sort": 2], label: "made up")
    }

    override func tearDown() async throws {
        await engine.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// Reads one made-up statement of Meera's account (or Tara's) the way a read file is saved, then the transfer check
    /// that follows.
    func read(_ rows: [(date: String, words: String, amount: Double, direction: String)], tara forTara: Bool = false) async throws {
        let number = forTara ? "000011112222" : "000033334444"
        let statement: JSONValue = [
            "doc_type": "bank_statement", "institution": "Made Up Bank", "statement_date": .string(rows.last?.date ?? "2026-12-31"),
            "accounts": [["ref": .string(number), "kind": "bank", "institution": "Made Up Bank", "currency": "INR"]],
            "transactions": .array(rows.map { r -> JSONValue in
                ["account_ref": .string(number), "date": .string(r.date), "description": .string(r.words), "amount": .number(r.amount),
                 "direction": .string(r.direction)]
            }),
        ]
        let people = try await store.people()
        let rules = try await engine.db.rows(CategoryRule.self, "select * from category_rules")
        let person = forTara ? tara : meera
        _ = try await engine.db.batch("Read a made-up statement", source: "upload") { tx in
            try await Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: nil,
                               documentPerson: person, source: "upload").apply(statement)
        }
        try await engine.markTransfers()
    }

    func row(_ words: String, on date: String, person: Int? = nil) async throws -> BankTransaction {
        let rows = try await store.transactions(person: person ?? meera)
        return try XCTUnwrap(rows.first { $0.description == words && $0.date.hasPrefix(date) }, "\(words) on \(date)")
    }

    struct LabelRule: Decodable { let label: String }

    func labelRules() async throws -> Int {
        try await engine.db.scalarInt("select count(*)::int from label_rules") ?? -1
    }

    /// The places a label can repeat for leave out the holder's own name that many banks print first on money coming in:
    /// a rule kept for "MEERA TESTKU" would label every payer's row in Meera's account (review of pull request 153).
    func testALabelRepeatsForThePayerNotTheHoldersOwnName() {
        let holder = FamilyTransfers.Member(personId: 1, name: "Meera Testkumar").parts
        XCTAssertEqual(Categorizer.merchantKey(Self.salary), "MEERA TESTKU", "the category key is unchanged")
        XCTAssertEqual(Categorizer.labelParts(Self.salary, holder: holder), ["MADE UP EMPLOYER SALARY"])
        XCTAssertEqual(Categorizer.labelParts(Self.tenant, holder: holder), ["MADE UP TENANT"])
        XCTAssertEqual(Categorizer.labelParts("UPI/MADE UP SHOP/okaxis", holder: holder), ["MADE UP SHOP"])
        XCTAssertEqual(Categorizer.labelParts("NEFT CR/N123/MEERA TESTKU", holder: holder), [], "a row naming only the holder has no place of its own")
        XCTAssertEqual(Categorizer.labelParts(Self.salary, holder: []), ["MEERA TESTKU", "MADE UP EMPLOYER SALARY"],
                       "an account with no owner yet keeps every place")
    }

    /// Review of pull request 156, rounds 1 and 2: the box opens with "every payment from this payer" as the label was
    /// saved. A one-off label beside a repeating one opens off, and saved again it stays on its one row: the kept label's
    /// rows keep theirs (check 3). The kept label opens on, for its payer.
    func testAOneOffLabelSavedAgainStaysOnItsOneRow() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in")])
        let november = try await row(Self.salary, on: "2026-11-01")
        try await engine.setLabel(transaction: november, label: "Meera's salary", repeatFor: Self.payer)
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Bonus month", repeatFor: nil)
        let oneOff = try await row(Self.salary, on: "2026-12-01")
        let place = try await engine.labelPlace(of: oneOff)
        XCTAssertEqual(place?.kept, Engine.KeptLabel(place: Self.payer, label: "Meera's salary"))
        XCTAssertFalse(Engine.LabelPlace.opening(label: oneOff.label, place: place).everyOne, "the one-off label opens off")
        let repeating = try await row(Self.salary, on: "2026-11-01")
        let kept = try await engine.labelPlace(of: repeating)
        let keptOpening = Engine.LabelPlace.opening(label: repeating.label, place: kept)
        XCTAssertTrue(keptOpening.everyOne, "the kept label opens on")
        XCTAssertEqual(keptOpening.payer, Self.payer)

        try await engine.setLabel(transaction: oneOff, label: "Bonus month, December", repeatFor: nil)
        let resaved = try await row(Self.salary, on: "2026-12-01")
        XCTAssertEqual(resaved.label, "Bonus month, December")
        let stillNovember = try await row(Self.salary, on: "2026-11-01")
        XCTAssertEqual(stillNovember.label, "Meera's salary", "the repeating label's row keeps it")
        let rules = try await engine.db.rows(LabelRule.self, "select label from label_rules")
        XCTAssertEqual(rules.map(\.label), ["Meera's salary"], "the kept label still repeats, and nothing is kept for the one-off")
    }

    /// Review of pull request 156, round 2: the switch matches what Save does. Turned off on the label kept for the payer,
    /// Save stops the repeat (rows already labelled keep it). On a row with no label beside a payer that keeps another
    /// label, the box opens off, so saving a new label there leaves the kept one alone.
    func testTheSwitchMatchesWhatSaveDoesWithTheKeptLabel() async throws {
        try await read([("2026-10-01", Self.salary, 50000, "in"), ("2026-11-01", Self.salary, 50000, "in"),
                        ("2026-12-01", Self.salary, 50000, "in")])
        let november = try await row(Self.salary, on: "2026-11-01")
        try await engine.setLabel(transaction: november, label: "Meera's salary", repeatFor: Self.payer)
        // December's row loses its label, the repeat staying, as a cleared one-off leaves it.
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Made up bonus", repeatFor: nil)
        try await engine.setLabel(transaction: try await row(Self.salary, on: "2026-12-01"), label: "", repeatFor: nil)
        let bare = try await row(Self.salary, on: "2026-12-01")
        XCTAssertNil(bare.label)
        let place = try await engine.labelPlace(of: bare)
        XCTAssertFalse(Engine.LabelPlace.opening(label: nil, place: place).everyOne,
                       "a new label beside a payer that keeps another label opens off")
        try await engine.setLabel(transaction: bare, label: "December bonus", repeatFor: nil)
        let october = try await row(Self.salary, on: "2026-10-01")
        XCTAssertEqual(october.label, "Meera's salary", "the kept label's rows keep it")

        // Turned off on the kept label: the repeat stops, the rows already labelled keep theirs.
        let kept = try await row(Self.salary, on: "2026-11-01")
        try await engine.setLabel(transaction: kept, label: "Meera's salary", repeatFor: nil)
        let rules = try await labelRules()
        XCTAssertEqual(rules, 0, "the repeat stopped")
        let seen1 = try await row(Self.salary, on: "2026-10-01")
        XCTAssertEqual(seen1.label, "Meera's salary")
        try await read([("2027-01-01", Self.salary, 50000, "in")])
        let seen2 = try await row(Self.salary, on: "2027-01-01")
        XCTAssertNil(seen2.label, "later statements don't add it")
    }

    /// Review of pull request 156, round 2: the label kept for a payer is looked up in this person's accounts and for
    /// money going this way only. Tara keeps a label for the jeweller, and money back from the jeweller to Meera keeps
    /// one too; Meera's one-off jeweller label still opens off and saving it keeps nothing.
    func testTheKeptLabelIsThisPersonsAndThisDirections() async throws {
        let jeweller = "UPI/MADE UP JEWELLER/okaxis"
        try await read([("2026-11-02", jeweller, 4000, "out")], tara: true)
        try await engine.setLabel(transaction: try await row(jeweller, on: "2026-11-02", person: tara), label: "Diwali gifts",
                                  repeatFor: "MADE UP JEWELLER")
        try await read([("2026-11-05", jeweller, 300, "in"), ("2026-11-06", jeweller, 3000, "out"), ("2026-11-20", jeweller, 900, "out")])
        let refund = try await store.transactions(person: meera).first { $0.direction == "in" }
        try await engine.setLabel(transaction: try XCTUnwrap(refund), label: "Diwali gifts", repeatFor: "MADE UP JEWELLER")

        let mine = try await row(jeweller, on: "2026-11-06")
        let place = try await engine.labelPlace(of: mine)
        XCTAssertNil(place?.kept, "no label is kept for Meera's payments to the jeweller")
        try await engine.setLabel(transaction: mine, label: "Diwali gifts", repeatFor: nil)
        let oneOff = try await row(jeweller, on: "2026-11-06")
        let again = try await engine.labelPlace(of: oneOff)
        XCTAssertFalse(Engine.LabelPlace.opening(label: oneOff.label, place: again).everyOne)
        let seen3 = try await row(jeweller, on: "2026-11-20")
        XCTAssertNil(seen3.label, "her other jeweller payment gets nothing")
    }

    /// Review of pull request 156, finding 3 of round 1: the repeat stays inside its limits. It skips the same payer's
    /// rows in another person's accounts, money going the other way (already read, and read later), and a row with a
    /// label of its own.
    func testTheRepeatStaysWithinItsPersonItsDirectionAndOtherLabels() async throws {
        let office = "QXZ RTVP PLMK UPI CR/MADE UP PAY OFFICE"
        try await read([("2026-11-01", office, 30000, "in"), ("2026-11-02", office, 500, "out"), ("2026-11-03", office, 30000, "in")])
        try await read([("2026-11-01", office, 30000, "in")], tara: true)
        let other = try await row(office, on: "2026-11-03")
        try await engine.setLabel(transaction: other, label: "Arrears", repeatFor: nil)

        let first = try await row(office, on: "2026-11-01")
        let changed = try await engine.setLabel(transaction: first, label: "Meera's pension", repeatFor: "MADE UP PAY OFFICE")
        XCTAssertEqual(changed, 1, "only the row Harsh labelled")
        let arrears = try await row(office, on: "2026-11-03")
        XCTAssertEqual(arrears.label, "Arrears", "a row with a label of its own keeps it")
        let paidOut = try await store.transactions(person: meera).first { $0.direction == "out" }
        XCTAssertNil(paidOut?.label, "money going the other way doesn't get it")
        let taras = try await store.transactions(person: tara).first { $0.description == office }
        XCTAssertNil(taras?.label, "the same payer in Tara's account is her money")

        try await read([("2027-01-01", office, 30000, "in"), ("2027-01-02", office, 600, "out")])
        let january = try await store.transactions(person: meera).filter { $0.date.hasPrefix("2027-01") }
        XCTAssertEqual(january.first { $0.direction == "in" }?.label, "Meera's pension")
        XCTAssertNil(january.first { $0.direction == "out" }?.label, "a later statement's money going out doesn't get it")
    }

    /// Review of pull request 156, finding 2 of round 1: on an account saved as kind "other", the holder's name is still
    /// left out of the places, as the Importer leaves it out, so the repeat reaches the next statement.
    func testALabelRepeatsOnAnAccountOfAnyKind() async throws {
        try await read([("2026-12-01", Self.salary, 50000, "in")])
        _ = try await engine.db.batch("Made-up account kind", source: "manual") { tx in
            try await tx.execute("update accounts set kind = 'other'", [])
        }
        let december = try await row(Self.salary, on: "2026-12-01")
        let place = try await engine.labelPlace(of: december)
        XCTAssertEqual(place?.places, [Self.payer])
        try await engine.setLabel(transaction: december, label: "Meera's salary", repeatFor: Self.payer)
        try await read([("2027-01-01", Self.salary, 50000, "in")])
        let january = try await row(Self.salary, on: "2027-01-01")
        XCTAssertEqual(january.label, "Meera's salary")
    }

    /// Screen check of pull request 156: in one of the family's accounts, money in from every payer starts with the same
    /// garbled bank words, and a label keyed on them reached a pension office's rows and an insurer's alike. Harsh picks
    /// the words that name the payer, so the label repeats for the pay office only, and a payer's note that changes each
    /// month ("rent nov", "rent dec") doesn't stop the repeat (review round 2).
    func testALabelRepeatsForThePayerHarshPicksNotSharedBankWordsOrAChangingNote() async throws {
        let office = "QXZ RTVP PLMK UPI CR/MADE UP PAY OFFICE", insurer = "QXZ RTVP PLMK UPI CR/MADE UP INSURER"
        try await read([("2026-11-01", office, 30000, "in"), ("2026-11-05", insurer, 8000, "in"), ("2026-12-01", office, 30000, "in")])
        let december = try await row(office, on: "2026-12-01")
        let place = try await engine.labelPlace(of: december)
        XCTAssertEqual(place, Engine.LabelPlace(places: ["QXZ RTVP PLMK UPI CR", "MADE UP PAY OFFICE"], kept: nil))
        let twoPayers = Engine.LabelPlace.opening(label: nil, place: place)
        XCTAssertFalse(twoPayers.everyOne, "with two possible payers the box opens off")
        XCTAssertNil(twoPayers.payer, "with none picked")

        let changed = try await engine.setLabel(transaction: december, label: "Meera's pension", repeatFor: "MADE UP PAY OFFICE")
        XCTAssertEqual(changed, 2, "December's and November's rows from the pay office")
        let seen4 = try await row(insurer, on: "2026-11-05")
        XCTAssertNil(seen4.label, "the insurer's row is another payer's")
        try await read([("2027-01-01", office, 30000, "in"), ("2027-01-05", insurer, 8000, "in")])
        let seen5 = try await row(office, on: "2027-01-01")
        XCTAssertEqual(seen5.label, "Meera's pension")
        let seen6 = try await row(insurer, on: "2027-01-05")
        XCTAssertNil(seen6.label, "a later statement's insurer row doesn't get it either")

        // A payer's own note that changes each month.
        let rent = { (month: String) in "UPI/CR/MADE UP TENANT/HDFC/tenant@okhdfcbank/rent \(month)" }
        try await read([("2026-11-07", rent("nov"), 12000, "in"), ("2026-12-07", rent("dec"), 12000, "in")])
        let decRent = try await row(rent("dec"), on: "2026-12-07")
        let rentPlace = try await engine.labelPlace(of: decRent)
        XCTAssertEqual(rentPlace?.places.first, "MADE UP TENANT")
        try await engine.setLabel(transaction: decRent, label: "Rent from the tenant", repeatFor: "MADE UP TENANT")
        let novRent = try await row(rent("nov"), on: "2026-11-07")
        XCTAssertEqual(novRent.label, "Rent from the tenant")
        try await read([("2027-01-07", rent("jan"), 12000, "in")])
        let janRent = try await row(rent("jan"), on: "2027-01-07")
        XCTAssertEqual(janRent.label, "Rent from the tenant", "January's note differs")

        // Words that aren't on the row can't be picked.
        do {
            try await engine.setLabel(transaction: decRent, label: "Rent", repeatFor: "MADE UP PAY OFFICE")
            XCTFail("a payer not on the row should be refused")
        } catch let error as Engine.LabelError {
            XCTAssertEqual(error, .notOnThisRow)
        }
    }

    /// Check 1 and answer (a): "In Everyone's view, Harsh gives Meera's December salary row the label "Meera's salary". The
    /// row shows it beside its category, and the money still counts once, as Salary." On the Income page in Everyone's
    /// view, the label gets its own line with its total under Salary, part of Salary's total and not added to it.
    func testALabelShowsOnTheRowAndTheMoneyStillCountsOnceUnderItsCategory() async throws {
        try await read([("2026-12-01", Self.salary, 50000, "in"), ("2026-12-03", Self.tenant, 12000, "in")])
        let before = try await store.categoryTotals(direction: "in", month: "2026-12", person: nil)
        let december = try await row(Self.salary, on: "2026-12-01")
        XCTAssertEqual(december.category, "Salary")
        XCTAssertNil(december.label, "a new row has no label")

        let changed = try await engine.setLabel(transaction: december, label: "  Meera's salary  ", repeatFor: Self.payer)
        XCTAssertEqual(changed, 1, "only the salary row: the tenant's row is from another payer")
        let labelled = try await row(Self.salary, on: "2026-12-01")
        XCTAssertEqual(labelled.label, "Meera's salary", "saved without the spaces around it")
        XCTAssertEqual(labelled.category, "Salary", "the label changes no category")
        let tenant = try await row(Self.tenant, on: "2026-12-03")
        XCTAssertNil(tenant.label)

        // The money still counts once: the Income page's totals are the same as before.
        let after = try await store.categoryTotals(direction: "in", month: "2026-12", person: nil)
        XCTAssertEqual(after, before)
        XCTAssertEqual(after.first { $0.category == "Salary" }?.total, 50000)
        let labels = try await store.labelTotals(direction: "in", month: "2026-12", person: nil)
        XCTAssertEqual(labels, [Store.LabelTotal(category: "Salary", label: "Meera's salary", total: 50000, count: 1)])
        let spending = try await store.labelTotals(direction: "out", month: "2026-12", person: nil)
        XCTAssertTrue(spending.isEmpty, "a label on money in stays off the Spending page")
    }

    /// Check 2: "With "every one like this" ticked, January's salary from the same employer gets the label when her
    /// statement is read. A row from another payer doesn't." The same employer paying Tara is another person's money, so
    /// her row doesn't get Meera's label either. Rows from the same place already read, without a label, get it at once.
    func testEveryOneLikeThisLabelsNextMonthsSalaryButNotAnotherPayer() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        let changed = try await engine.setLabel(transaction: december, label: "Meera's salary", repeatFor: Self.payer)
        XCTAssertEqual(changed, 2, "December's row and November's, read before")
        let november = try await row(Self.salary, on: "2026-11-01")
        XCTAssertEqual(november.label, "Meera's salary")
        let rules = try await labelRules()
        XCTAssertEqual(rules, 1)

        try await read([("2027-01-01", Self.salary, 52000, "in"), ("2027-01-04", Self.tenant, 12000, "in")])
        let january = try await row(Self.salary, on: "2027-01-01")
        XCTAssertEqual(january.label, "Meera's salary", "January's salary gets the label when her statement is read")
        let tenant = try await row(Self.tenant, on: "2027-01-04")
        XCTAssertNil(tenant.label, "a row from another payer doesn't")

        let forTara = "NEFT CR/N789/TARA TESTKU/MADE UP EMPLOYER SALARY"
        try await read([("2027-01-01", forTara, 30000, "in")], tara: true)
        let taras = try await row(forTara, on: "2027-01-01", person: tara)
        XCTAssertNil(taras.label, "the same employer paying Tara is not Meera's salary")
    }

    /// Check 3: "Without it, the label stays on that one row ("Tara's Diwali gift")."
    func testWithoutTheTickTheLabelStaysOnThatOneRow() async throws {
        let gift = "UPI/MADE UP JEWELLER/okaxis"
        try await read([("2026-11-02", gift, 4000, "out")], tara: true)
        try await read([("2026-11-10", gift, 2500, "out")], tara: true)
        let first = try await row(gift, on: "2026-11-02", person: tara)
        let changed = try await engine.setLabel(transaction: first, label: "Tara's Diwali gift", repeatFor: nil)
        XCTAssertEqual(changed, 1)
        let other = try await row(gift, on: "2026-11-10", person: tara)
        XCTAssertNil(other.label, "the other row from the same place keeps no label")
        let rules = try await labelRules()
        XCTAssertEqual(rules, 0, "nothing is kept for later rows")
        try await read([("2026-12-02", gift, 1000, "out")], tara: true)
        let later = try await row(gift, on: "2026-12-02", person: tara)
        XCTAssertNil(later.label)
        let labelled = try await row(gift, on: "2026-11-02", person: tara)
        XCTAssertEqual(labelled.label, "Tara's Diwali gift")
    }

    /// Check 4: "History shows "Label: Meera's salary", and Undo takes it off and stops the repeat."
    func testHistoryShowsTheLabelAndUndoTakesItOffAndStopsTheRepeat() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Meera's salary", repeatFor: Self.payer)
        let history = try await store.batches()
        let step = try XCTUnwrap(history.first)
        XCTAssertEqual(step.label, "Label: Meera's salary")

        _ = try await store.undo(batch: step.id)
        for date in ["2026-11-01", "2026-12-01"] {
            let r = try await row(Self.salary, on: date)
            XCTAssertNil(r.label, "Undo takes it off \(date)'s row too")
        }
        let rules = try await labelRules()
        XCTAssertEqual(rules, 0)
        try await read([("2027-01-01", Self.salary, 50000, "in")])
        let january = try await row(Self.salary, on: "2027-01-01")
        XCTAssertNil(january.label, "Undo stopped the repeat")
    }

    /// Check 5: "Clearing a row's label takes it off that row and stops the repeat. Rows labelled earlier keep theirs."
    func testClearingALabelStopsTheRepeatAndEarlierRowsKeepTheirs() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Meera's salary", repeatFor: Self.payer)

        let labelled = try await row(Self.salary, on: "2026-12-01")
        let changed = try await engine.setLabel(transaction: labelled, label: "   ", repeatFor: Self.payer)
        XCTAssertEqual(changed, 1)
        let cleared = try await row(Self.salary, on: "2026-12-01")
        XCTAssertNil(cleared.label)
        let november = try await row(Self.salary, on: "2026-11-01")
        XCTAssertEqual(november.label, "Meera's salary", "a row labelled earlier keeps its label")
        let history = try await store.batches()
        XCTAssertEqual(history.first?.label, "Label removed")
        let rules = try await labelRules()
        XCTAssertEqual(rules, 0)
        try await read([("2027-01-01", Self.salary, 50000, "in")])
        let january = try await row(Self.salary, on: "2027-01-01")
        XCTAssertNil(january.label, "clearing stopped the repeat")

        // Undo of the clearing puts the label and its repeat back.
        _ = try await store.undo(batch: try XCTUnwrap(history.first).id)
        let back = try await row(Self.salary, on: "2026-12-01")
        XCTAssertEqual(back.label, "Meera's salary")
        let kept = try await labelRules()
        XCTAssertEqual(kept, 1)
    }

    /// Check 2 again, for a label changed with the box ticked: fixing a spelling changes it on every row it repeated on,
    /// so the Income page shows one line, not the old spelling in earlier months (self-check of the labels change).
    func testChangingARepeatedLabelChangesItOnEveryRowItRepeatedOn() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in"),
                        ("2026-12-03", Self.tenant, 12000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Meera's slary", repeatFor: Self.payer)
        let tenant = try await row(Self.tenant, on: "2026-12-03")
        try await engine.setLabel(transaction: tenant, label: "Made up rent", repeatFor: nil)

        let typo = try await row(Self.salary, on: "2026-12-01")
        let changed = try await engine.setLabel(transaction: typo, label: "Meera's salary", repeatFor: Self.payer)
        XCTAssertEqual(changed, 2)
        for date in ["2026-11-01", "2026-12-01"] {
            let r = try await row(Self.salary, on: date)
            XCTAssertEqual(r.label, "Meera's salary", date)
        }
        let rent = try await row(Self.tenant, on: "2026-12-03")
        XCTAssertEqual(rent.label, "Made up rent", "another place's label is left alone")
        let kept = try await engine.db.scalarText("select label from label_rules")
        XCTAssertEqual(kept, "Meera's salary")
    }

    /// Check 5 again: clearing a one-off label on a row stops nothing else. The salary's repeat stays when a bonus label
    /// given to one salary row, without the box, is cleared (self-check of the labels change).
    func testClearingAOneOffLabelLeavesTheRepeatOfAnotherLabel() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in")])
        let november = try await row(Self.salary, on: "2026-11-01")
        try await engine.setLabel(transaction: november, label: "Meera's salary", repeatFor: Self.payer)
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Made up bonus", repeatFor: nil)
        let bonus = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: bonus, label: "", repeatFor: Self.payer)
        let cleared = try await row(Self.salary, on: "2026-12-01")
        XCTAssertNil(cleared.label)
        let rules = try await labelRules()
        XCTAssertEqual(rules, 1, "the salary's repeat stays")
        try await read([("2027-01-01", Self.salary, 50000, "in")])
        let january = try await row(Self.salary, on: "2027-01-01")
        XCTAssertEqual(january.label, "Meera's salary")
    }

    /// The label box offers the row's places, or none when the row names only the holder, so "every payment from this
    /// payer" is never offered for a row it can't repeat from. A row with one place opens on, for that payer.
    func testTheLabelBoxNamesThePlaceALabelRepeatsFor() async throws {
        let onlyMeera = "NEFT CR/N321/MEERA TESTKU"
        try await read([("2026-12-01", Self.salary, 50000, "in"), ("2026-12-02", onlyMeera, 1000, "in")])
        let salary = try await row(Self.salary, on: "2026-12-01")
        let place = try await engine.labelPlace(of: salary)
        XCTAssertEqual(place, Engine.LabelPlace(places: [Self.payer], kept: nil))
        let onePayer = Engine.LabelPlace.opening(label: nil, place: place)
        XCTAssertTrue(onePayer.everyOne)
        XCTAssertEqual(onePayer.payer, Self.payer)
        let bare = try await row(onlyMeera, on: "2026-12-02")
        let none = try await engine.labelPlace(of: bare)
        XCTAssertNil(none)
    }

    /// Review of pull request 156, round 2: the Needs you list of rows TSP couldn't sort shows a row's label, so its
    /// label box opens with it rather than empty.
    func testTheUnsortedRowsListKeepsTheirLabels() async throws {
        let shop = "UPI/DR/MADE UP STALL/okaxis"
        try await read([("2026-12-04", shop, 200, "out")])
        let stall = try await row(shop, on: "2026-12-04")
        try await engine.setLabel(transaction: stall, label: "Made up chai", repeatFor: nil)
        let unsorted = try await engine.unsortedRows()
        let listed = try XCTUnwrap(unsorted.first { $0.description == shop }, "the stall's row waits in Needs you")
        XCTAssertEqual(listed.label, "Made up chai")
    }

    /// Check 7: "A label is at most 40 letters." Letters are counted as they show, so a 40-letter label in Hindi, where a
    /// letter can take two characters, is kept; one letter over is refused and nothing changes.
    func testALabelIsAtMostFortyLetters() async throws {
        try await read([("2026-12-01", Self.salary, 50000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        do {
            try await engine.setLabel(transaction: december, label: String(repeating: "a", count: Engine.labelLimit + 1), repeatFor: Self.payer)
            XCTFail("a label over 40 letters should be refused")
        } catch let error as Engine.LabelError {
            XCTAssertEqual(error, .tooLong)
        }
        let unchanged = try await row(Self.salary, on: "2026-12-01")
        XCTAssertNil(unchanged.label)
        let rules = try await labelRules()
        XCTAssertEqual(rules, 0)

        // Thirty family emoji are thirty letters, but seven characters each: past the database's bound, so the app
        // refuses them in its own words rather than with a database error.
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        XCTAssertEqual(family.count, 30)
        do {
            try await engine.setLabel(transaction: december, label: family, repeatFor: nil)
            XCTFail("a label past the database's bound should be refused")
        } catch let error as Engine.LabelError {
            XCTAssertEqual(error, .tooLong)
        }

        let hindi = String(repeating: "कि", count: 40)
        XCTAssertEqual(hindi.count, 40)
        try await engine.setLabel(transaction: december, label: hindi, repeatFor: nil)
        let kept = try await row(Self.salary, on: "2026-12-01")
        XCTAssertEqual(kept.label, hindi)
    }

    /// Answer (b): the assistant may see labels, so "how much was Meera's salary this year?" works. find_transactions finds
    /// rows by label and shows each row's label; spending_by_category lists the labels under their category.
    func testTheAssistantFindsRowsByLabelAndSeesThemUnderTheirCategory() async throws {
        try await read([("2026-11-01", Self.salary, 50000, "in"), ("2026-12-01", Self.salary, 50000, "in"),
                        ("2026-12-03", Self.tenant, 12000, "in")])
        let december = try await row(Self.salary, on: "2026-12-01")
        try await engine.setLabel(transaction: december, label: "Meera's salary", repeatFor: Self.payer)

        let runner = ToolRunner(tools: ReadTools.all)
        let context = AgentContext(engine: engine)
        let found = await runner.run("find_transactions", input: ["label": "meera's salary"], context: context)
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: Data(found.content.utf8)) else {
            return XCTFail("not an object: \(found.content)")
        }
        XCTAssertEqual(o["count"], .number(2))
        XCTAssertEqual(o["money_in"], .number(100000))
        guard case .array(let rows)? = o["transactions"] else { return XCTFail("no transactions") }
        XCTAssertEqual(rows.map { $0["label"] }, [.string("Meera's salary"), .string("Meera's salary")])

        let split = await runner.run("spending_by_category", input: ["month": "2026-12", "direction": "in"], context: context)
        guard case .object(let s) = try JSONDecoder().decode(JSONValue.self, from: Data(split.content.utf8)),
              case .array(let cats)? = s["categories"] else { return XCTFail("no categories: \(split.content)") }
        let salary = cats.first { $0["category"] == .string("Salary") }
        XCTAssertEqual(salary?["total"], .number(50000))
        XCTAssertEqual(salary?["labels"], .array([["label": "Meera's salary", "total": .number(50000), "transactions": .number(1)]]))
        XCTAssertEqual(s["month_total"], .number(62000), "a label's total is not added again")
    }
}
