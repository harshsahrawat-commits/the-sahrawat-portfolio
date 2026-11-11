import XCTest
@testable import TSPCore

/// The whole app, end to end, on the made-up household: every sample file goes through opening (locked PDFs and a
/// scan included), cleaning, reading, checking and saving; three made-up mailboxes go through sender picking and
/// reading; then every screen's numbers are checked. Only the reading step is scripted, so nothing is sent to Claude.
final class SampleHouseholdTests: XCTestCase {
    var paths: AppPaths!
    var engine: Engine!
    var report: SampleHousehold.Report!

    override func setUp() async throws {
        paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tsps-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true))
        engine = SampleHousehold.engine(paths: paths)
        try await engine.start()
        report = try await SampleHousehold.load(into: engine)
    }

    override func tearDown() async throws {
        await engine.stop()
        try? SampleHousehold.remove(paths)
    }

    var reader: SampleReader { engine.model as! SampleReader }

    func person(_ label: String) async throws -> Int { try await engine.store.people().first { $0.label == label }!.id }

    func testEveryFileIsReadAndEveryScreenAddsUp() async throws {
        let store = engine.store!
        let book = try SampleBook(today: Date())

        // Every uploaded file: read, except the one whose made-up password isn't saved.
        XCTAssertEqual(report.files.count, 11)
        for f in report.files {
            if f.name.hasPrefix("Canara_Bank_Statement") {
                XCTAssertEqual(f.outcome, .locked, f.name)
            } else if case .done = f.outcome {} else {
                XCTFail("\(f.name): \(f.outcome)")
            }
        }
        // The two read mailboxes found their documents; the third waits for senders to be picked.
        XCTAssertEqual(report.mail.count, 2)
        for m in report.mail { XCTAssertTrue(m.problems.isEmpty, "\(m.address): \(m.problems)") }

        // Banks: balances equal the statements' closing balances.
        let me = try await person("Me"), mum = try await person("Mother"), sis = try await person("Sister")
        let banks = try await store.bankAccounts(person: nil)
        XCTAssertEqual(banks.count, 3, banks.map(\.institution).description)
        let expected: [(String, Double, Int)] = [("Kotak", book.kotakLedger.closing, me), ("State Bank", book.sbiLedger.closing, mum),
                                                  ("HDFC", book.hdfcLedger.closing, sis)]
        for (name, closing, owner) in expected {
            let b = banks.first { $0.institution.contains(name) }
            XCTAssertEqual(b?.balance ?? 0, closing, accuracy: 0.01, name)
            XCTAssertEqual(b?.personId, owner, name)
        }

        // Every statement row is kept once.
        let txCount = try await engine.db.scalarInt("select count(*) from transactions") ?? 0
        XCTAssertEqual(txCount, book.kotakLedger.rows.count + book.sbiLedger.rows.count + book.hdfcLedger.rows.count)

        // Money moved between the family is a transfer, not income or spending.
        let transfers = try await engine.db.scalarInt("select count(*) from transactions where is_transfer") ?? 0
        let household = book.kotakLedger.rows.filter { $0.txn.description.contains("LATA SAMPLE") }.count
        XCTAssertEqual(transfers, household * 2 + 2, "household money from Kabir and the Diwali gift to Riya")

        // Spending is sorted into categories.
        struct Cat: Decodable { let category: String; let total: Double }
        let cats = try await engine.db.rows(Cat.self, """
        select coalesce(category, 'Other') as category, sum(amount)::float8 as total from transactions where direction = 'out' and not is_transfer group by 1
        """)
        let names = Set(cats.map(\.category))
        for c in ["Groceries", "Food"] { XCTAssertTrue(names.contains(c), "no \(c) in \(names)") }
        let other = cats.first { $0.category == "Other" }?.total ?? 0
        let all = cats.map(\.total).reduce(0, +)
        print("SAMPLE spending categories:", cats.sorted { $0.total > $1.total }.map { "\($0.category) \(Int($0.total))" })
        XCTAssertLessThan(other / all, 0.25, "too much spending left as Other")

        // Holdings: the CAS, the share bought by contract note and the SIP by email, all in one place.
        let holdings = try await store.holdings(person: nil)
        let infy = holdings.filter { $0.isin == "INE009A01021" }
        XCTAssertEqual(infy.count, 1, "the contract note's share should join the CAS holding: \(infy.map { "\($0.name) \($0.units) acct \($0.accountId ?? -1)" })")
        XCTAssertEqual(infy.map(\.units).reduce(0, +), 35, accuracy: 0.001)
        let ppfas = holdings.first { $0.isin == "INF879O01027" }
        XCTAssertEqual(ppfas?.units ?? 0, 2_412.381 + (15_000 / 93.412 * 1000).rounded() / 1000, accuracy: 0.001)
        XCTAssertEqual(holdings.first { $0.isin == "INF204KB17I5" }?.metal, "gold")
        XCTAssertEqual(holdings.filter { $0.currency == "USD" }.count, 3)
        XCTAssertEqual(holdings.filter { $0.personId == sis }.count, 2)
        XCTAssertTrue(holdings.allSatisfy { $0.personId != nil }, "every holding has an owner")

        // Deposits, PPF, insurance, loans, property and gold.
        let fds = try await store.fixedDeposits(person: nil)
        XCTAssertEqual(fds.count, 2)
        XCTAssertEqual(Set(fds.compactMap(\.personId)), [mum, sis])
        let ppf = try await store.ppfAccounts(person: nil)
        XCTAssertEqual(ppf.count, 1)
        let policies = try await store.insurance(person: nil)
        XCTAssertEqual(Set(policies.map(\.kind)), ["life", "health", "term"])
        let loans = try await store.loans(person: nil)
        XCTAssertEqual(loans.count, 1)
        XCTAssertNotNil(loans.first?.propertyId, "the home loan is linked to its flat")
        let properties = try await store.properties()
        XCTAssertEqual(properties.count, 3)
        let metals = try await store.metals(person: nil)
        XCTAssertEqual(metals.count, 3)

        // Only the smudged scan needs a second look; nothing else is flagged.
        let reviews = try await store.openReviews()
        XCTAssertEqual(reviews.map(\.message), ["Maturity value: it is smudged on the scan"], reviews.map(\.message).description)

        // "Needs you": the locked file, the smudged scan, and the mailbox waiting for its senders. No key or backup nagging.
        let needs = await engine.needsYou()
        let kinds = needs.map(\.kind)
        XCTAssertTrue(kinds.contains(.locked), "\(needs)")
        XCTAssertTrue(kinds.contains(.notSure), "\(needs)")
        XCTAssertTrue(kinds.contains(.mailbox), "\(needs)")
        XCTAssertFalse(kinds.contains(.key))
        XCTAssertFalse(kinds.contains(.backup))
        XCTAssertFalse(kinds.contains(.failed), "\(needs.filter { $0.kind == .failed })")

        // Senders that aren't about money are left unticked; OTP mail from a kept bank is skipped.
        let boxes = try await store.mailboxes()
        let kabirBox = boxes.first { $0.address.hasPrefix("kabir") }!
        let senders = try await store.senders(mailbox: kabirBox.id)
        XCTAssertEqual(senders.first { $0.address == "news@weekendtrips.example" }?.decision, "skip")
        XCTAssertEqual(senders.first { $0.address == "rohan.friend@example.com" }?.decision, "skip")
        XCTAssertEqual(senders.first { $0.address == "donotreply@camsonline.com" }?.decision, "keep")
        let otp = try await engine.db.scalarText("select result from mail_messages where subject like 'OTP%'")
        XCTAssertEqual(otp, "skipped")

        // Net worth and every screen's query.
        let snap = try await Portfolio.snapshot(store: store, prices: engine.prices, person: nil)
        XCTAssertGreaterThan(snap.net, 0)
        print("SAMPLE net worth:", Money.full(snap.net), "assets", Money.full(snap.assets), "loans", Money.full(snap.loans),
              snap.lines.map { "\($0.label) \(Money.short($0.value))" })
        for p in [nil, me, mum, sis] {
            _ = try await Portfolio.snapshot(store: store, prices: engine.prices, person: p)
            let months = try await store.monthlyTotals(direction: "out", months: 12, person: p)
            XCTAssertEqual(months.count, 12)
            _ = try await store.categoryTotals(direction: "out", month: Dates.monthKey(Date()), person: p)
            _ = try await store.netWorthHistory(person: p)
        }
        let income = try await store.monthlyTotals(direction: "in", months: 12, person: nil)
        XCTAssertGreaterThan(income.suffix(2).first?.total ?? 0, 0, "last month's income shows")
        _ = try await store.metalFunds(person: nil)
        _ = try await store.batches()
        let history = try await store.netWorthHistory(person: nil)
        XCTAssertGreaterThan(history.count, 10)
    }

    func testNoPersonalDetailReachedTheReader() async throws {
        let sent = reader.seen.joined(separator: "\n")
        XCTAssertFalse(sent.isEmpty)
        let secrets = [
            "ABCPS1234K", "AQWPS5678L", "BNMPS9012R",                                         // PAN
            "4512309876", "31234567890", "50100234567891", "1208160012345678", "7781234567",  // accounts
            "12345678/90", "79912345678", "910101234567", "477712345678", "21345678", "9876543/21",  // folios, policy
            "1726678001234", "32123456789", "512345678", "P/161114/01/2026/003456",           // loan, PPF, policies
            "98110 23456", "98120 45678", "99100 67890",                                       // phones
            "kabir.sample@example.com", "lata.sample@example.com", "riya.sample@example.com",   // emails
            "PALM RESIDENCY", "GREEN PARK EXTENSION", "122003", "124001", "110016",              // addresses
            "416021XXXXXX1234", "XXXXX67890",                                                  // cards, masked accounts
        ]
        for s in secrets { XCTAssertFalse(sent.contains(s), "\"\(s)\" reached the reader") }
        // What the reader needs is still there.
        for keep in ["KABIR SAMPLE", "Parag Parikh Flexi Cap Fund", "INE009A01021", "SWIGGY", "58,400.00", "148500.00"] {
            XCTAssertTrue(sent.contains(keep), "lost \(keep)")
        }
        // The made-up passwords never left the Mac either.
        for p in SampleHousehold.savedPasswords { XCTAssertFalse(sent.contains(p.secret)) }
    }

    func testLockedFileThenMailboxThenUndoThenRemove() async throws {
        let store = engine.store!
        let mum = try await person("Mother")

        // The same files again are recognised and skipped.
        let folder = paths.root.appendingPathComponent("sample-files")
        let again = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix("Canara_Bank") }
        for r in await engine.upload(again) {
            if case .duplicate = r.outcome {} else { XCTFail("\(r.fileName) read twice: \(r.outcome)") }
        }

        // Typing the locked file's made-up password opens it.
        let opened = try await engine.addPDFPassword(label: "Canara · Mother", secret: SampleHousehold.lockedFilePassword)
        XCTAssertEqual(opened, 1)
        let canara = try await store.bankAccounts(person: mum).first { $0.institution.contains("Canara") }
        XCTAssertNotNil(canara?.balance)

        // Mother's mailbox: pick senders (the defaults) and read. Its locked fund statement opens with the saved password,
        // the alert for a payment already in the statement is not counted twice, and the newer alert is added.
        let box = try await store.mailboxes().first { $0.address.hasPrefix("lata") }!
        XCTAssertEqual(box.status, "choose")
        let senders = try await store.senders(mailbox: box.id)
        XCTAssertEqual(senders.first { $0.address == "info@communitycentre.example" }?.decision, "skip")
        let before = try await engine.db.scalarInt("select count(*) from transactions") ?? 0
        try await engine.mail.confirmSenders(box.id)
        let active = try await store.mailboxes().first { $0.id == box.id }!
        let result = try await engine.mail.sync(active, backfillDays: 90)
        XCTAssertTrue(result.problems.isEmpty, result.problems.description)
        let after = try await engine.db.scalarInt("select count(*) from transactions") ?? 0
        XCTAssertEqual(after - before, 1, "only the newer alert is new")
        let mumFunds = try await store.holdings(kinds: ["mutual_fund"], person: mum)
        XCTAssertEqual(mumFunds.count, 3, mumFunds.map(\.name).description)
        XCTAssertEqual(mumFunds.first { $0.name.contains("Regular") }?.plan, "regular")
        let accounts = try await engine.db.scalarInt("select count(*) from accounts where kind = 'bank'") ?? 0
        XCTAssertEqual(accounts, 4, "the SBI alerts join the SBI account, not a new one")

        // The latest read can be undone from History.
        let last = try await store.batches().first { $0.label.hasPrefix("Read Canara_Bank") }!
        _ = try await store.undo(batch: last.id)
        let gone = try await store.bankAccounts(person: mum).first { $0.institution.contains("Canara") }
        XCTAssertNil(gone)

        // Removing the sample is one step and leaves nothing behind.
        await engine.stop()
        try SampleHousehold.remove(paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.root.path))
        engine = SampleHousehold.engine(paths: paths)
        try await engine.start()
    }

    func testOnlySampleFilesCanBeReadInSampleMode() async throws {
        let file = paths.root.appendingPathComponent("my-own.csv")
        try Data("Date,Narration,Amount\n01/11/26,SOMETHING REAL,100.00\n02/11/26,ANOTHER REAL ROW,250.00\n".utf8).write(to: file)
        let r = await engine.upload([file])
        XCTAssertEqual(r.first?.outcome, .failed(SampleReader.notSample))
        await XCTAssertThrowsErrorAsync(try await engine.mail.addYahoo(person: 1, address: "someone@yahoo.com", appPassword: "made-up"))
    }

    /// If the sample folder can't be deleted, the app still ends on the real data, with a plain note, not stuck.
    func testLeavingTheSampleAlwaysEndsOnTheRealData() async throws {
        let realRoot = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: realRoot) }
        // The marker is gone (as if it couldn't be written), so the folder isn't recognised as the sample's.
        try FileManager.default.removeItem(at: paths.root.appendingPathComponent(SampleHousehold.markerName))
        let outcome = try await SampleSwitch.leave(engine, real: { Engine(paths: AppPaths(root: realRoot), secrets: MemorySecretStore()) }, samplePaths: paths)
        defer { Task { await outcome.engine.stop() } }
        XCTAssertFalse(outcome.sample)
        XCTAssertTrue(outcome.note?.contains("left in place") ?? false, outcome.note ?? "no note")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.root.path), "the folder is left alone")
        let people = try await outcome.engine.store.people()
        XCTAssertTrue(people.isEmpty, "the real (empty) data is open")
        await outcome.engine.stop()
        engine = SampleHousehold.engine(paths: paths)   // for tearDown
        try await engine.start()
    }

    /// A folder with the sample's name that the sample didn't make is never opened as the sample.
    func testEnteringRefusesAFolderTheSampleDidntMake() async throws {
        let other = AppPaths(root: URL(fileURLWithPath: "/tmp/tsps-own-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true))
        try FileManager.default.createDirectory(at: other.root, withIntermediateDirectories: true)
        try Data("someone's own file".utf8).write(to: other.root.appendingPathComponent("notes.txt"))
        let realRoot = URL(fileURLWithPath: "/tmp/tspr-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: other.root); try? FileManager.default.removeItem(at: realRoot) }
        let outcome = try await SampleSwitch.enter(sample: { SampleHousehold.engine(paths: other) },
                                                   real: { Engine(paths: AppPaths(root: realRoot), secrets: MemorySecretStore()) }, samplePaths: other)
        XCTAssertFalse(outcome.sample)
        XCTAssertTrue(outcome.note?.contains("wasn't made by the sample") ?? false, outcome.note ?? "no note")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: other.root.path), ["notes.txt"], "nothing was added to it")
        await outcome.engine.stop()
    }

    func testRemovingRefusesAnyOtherFolder() throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.root.appendingPathComponent(SampleHousehold.markerName).path))
        // A folder that merely ends in " Sample" but wasn't made by the sample is left alone.
        let other = URL(fileURLWithPath: "/tmp/tsps-other-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("someone's own file".utf8).write(to: other.appendingPathComponent("taxes.pdf"))
        defer { try? FileManager.default.removeItem(at: other) }
        XCTAssertThrowsError(try SampleHousehold.remove(AppPaths(root: other)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.appendingPathComponent("taxes.pdf").path))
        // Nor does making an engine there claim it.
        _ = SampleHousehold.engine(paths: AppPaths(root: other))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent(SampleHousehold.markerName).path))
        XCTAssertThrowsError(try SampleHousehold.remove(AppPaths(root: URL(fileURLWithPath: "/tmp/TSP", isDirectory: true))))
    }
}

func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await expression(); XCTFail("no error", file: file, line: line) } catch {}
}
