import Foundation

/// One item on the "Needs you" list.
public struct NeedsYou: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case notSure, locked, failed, mailbox, sender, prices, key, backup, people, matured, spending, pausedMonth, pausedDay, newsBrief, newsItem, newsFailed, lookAgain, owner }
    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String?
    public var refId: Int?
    /// For "Who owns this?": the table the item is in (refId is its row).
    public var table: String? = nil
}

/// Starts the private database and wires every part together. The app talks only to this.
public final class Engine: @unchecked Sendable {
    public let paths: AppPaths
    public let secrets: SecretStore
    public let server: PostgresServer
    public private(set) var db: DB!
    public private(set) var store: Store!
    public private(set) var reader: DocumentReader!
    public private(set) var mail: MailService!
    public private(set) var prices: PriceUpdater!
    public private(set) var backup: BackupManager!
    /// The weekly half-price reading of uploaded files; nil where files are read at once (tests, the sample family).
    public private(set) var weekly: WeeklyReader?
    /// The agent's long-term memory; nil while it is unavailable (it couldn't be set up, or a restore is running). A
    /// restore replaces it while the assistant may be reading it, so it is read and replaced under a lock.
    public var memory: MemoryStore? { memoryLock.withLock { memoryStore } }
    public var memoryAvailable: Bool { memory != nil }
    private let memoryLock = NSLock()
    private var memoryStore: MemoryStore?
    /// True while a restore runs, under the same lock.
    private var isRestoring = false
    let model: ReadingModel
    let batches: BatchReading?
    /// Set only for the made-up sample family: its mailboxes are folders of made-up emails, never real ones.
    public let sampleMail: URL?
    public var isSample: Bool { sampleMail != nil }

    /// The real app reads uploads weekly through Claude's batch service; a stand-in reader (tests, the sample family)
    /// reads at once unless a stand-in batch service is given too.
    public init(paths: AppPaths = .standard(), secrets: SecretStore = Keychain(), model: ReadingModel? = nil, sampleMail: URL? = nil,
                batches: BatchReading? = nil) {
        self.paths = paths
        self.secrets = secrets
        self.server = PostgresServer(paths: paths)
        self.model = model ?? ClaudeClient(secrets: secrets)
        self.sampleMail = sampleMail
        self.batches = batches ?? (model == nil ? ClaudeBatchClient(secrets: secrets) : nil)
    }

    public func start() async throws {
        try paths.prepare()
        AppLog.shared.configure(paths)
        try server.start()
        db = DB(socketPath: server.socketPath, user: server.user, database: server.databaseName)
        try await Schema.migrate(db)
        let started = await MemorySchema.start(db, paths: paths)
        memoryLock.withLock { memoryStore = started }
        store = Store(db: db)
        reader = DocumentReader(db: db, paths: paths, secrets: secrets, model: model)
        mail = MailService(db: db, secrets: secrets, reader: reader, sampleMail: sampleMail)
        prices = PriceUpdater(db: db)
        backup = BackupManager(server: server, paths: paths, secrets: secrets)
        weekly = batches.map { WeeklyReader(db: db, store: store, reader: reader, batches: $0) }
        backup.clearLeftovers()
        AppLog.shared.note("started")
    }

    /// Replaces everything with a backup, brought up to date, then sets memory up again and deletes anything forgotten
    /// since that backup.
    public func restore(from image: URL, passphrase: String) async throws {
        try await restoring { try await backup.restore(from: image, passphrase: passphrase) { dump in try await self.restoreDatabase(from: dump) } }
    }

    /// Puts a backup's database in place, brought up to date first (issue #56): it is restored into a separate database
    /// and upgraded there, and swapped in only when both worked. A backup that can't be brought up to date changes
    /// nothing: the staged copy is dropped and everything is as it was, so the app keeps working and Harsh can try
    /// another backup.
    func restoreDatabase(from dump: URL) async throws {
        try server.stage(from: dump)
        let staged = DB(socketPath: server.socketPath, user: server.user, database: server.stagedName)
        do {
            try await Schema.migrate(staged)
        } catch {
            await staged.close()
            server.dropStaged()
            AppLog.shared.note("restore: the backup couldn't be brought up to date, so nothing was restored")
            throw RestoreError.couldNotUpgrade
        }
        await staged.close()
        try server.swapInStaged()
    }

    /// A restore that fails part-way may already have swapped the database in, so memory is set up again either way.
    /// Memory is away for the whole restore: the restored database can hold notes forgotten since the backup until
    /// MemorySchema.start deletes them again, so the old store is closed first and the new one is put in place only
    /// after that. One restore runs at a time: Settings can close and open again while one runs, and a second would drop
    /// the separate copy the first is about to swap in. It is refused before it touches anything.
    func restoring(_ restore: () async throws -> Void) async throws {
        try memoryLock.withLock {
            guard !isRestoring else { throw RestoreError.alreadyRestoring }
            isRestoring = true
        }
        defer { memoryLock.withLock { isRestoring = false } }
        // Any restore, even one that ends up changing nothing (a backup that can't be brought up to date, or pg_restore
        // failing part-way), first writes the backup's notes into PostgreSQL's change journal (WAL). So afterwards the
        // clean-up always runs when any note was ever forgotten (review round 2 of #86). The mark written here only
        // covers the app quitting mid-restore; after a restore the clean-up is forced, so neither a mark that couldn't
        // be saved nor a forget finishing its own clean-up at the same moment can skip it.
        try? MemoryStore(db: db, paths: paths).markCleanUpBeforeRestore()
        memoryLock.withLock {
            memoryStore?.close()
            memoryStore = nil
        }
        var failure: Error?
        do { try await restore() } catch { failure = error }
        // A separate copy left behind would keep the backup's notes in its own files, out of the clean-up's reach.
        if server.stagedLeftOver { server.dropStaged() }
        let started: MemoryStore?
        if server.stagedLeftOver {
            AppLog.shared.note("memory unavailable: a restore's separate copy couldn't be removed")
            started = nil
        } else {
            started = await MemorySchema.start(db, paths: paths, afterRestore: true)
        }
        memoryLock.withLock { memoryStore = started }
        if let failure { throw failure }
    }

    public enum RestoreError: Error, LocalizedError, Equatable {
        /// The backup couldn't be brought up to date, so nothing was restored and everything is as it was.
        case couldNotUpgrade
        /// Another restore is still running; this one touched nothing.
        case alreadyRestoring
        public var errorDescription: String? {
            switch self {
            case .couldNotUpgrade: return "That backup couldn't be brought up to date, so nothing was restored and everything is as it was. Try a newer backup."
            case .alreadyRestoring: return "A restore is already running, so this one didn't start. Wait for it to finish, then try again."
            }
        }
    }

    public func stop() async {
        await db?.close()
        server.stop()
    }

    public var hasClaudeKey: Bool { Self.hasClaudeKey(secrets) }

    /// Whether the Claude key is there. The real keychain is asked without reading the key (CLAUDE.md); the made-up
    /// stores used in tests and sample mode are simply read.
    public static func hasClaudeKey(_ secrets: SecretStore) -> Bool {
        if let k = secrets as? Keychain { return k.exists(service: SecretService.claudeKey) }
        return secrets.read(service: SecretService.claudeKey, account: nil)?.isEmpty == false
    }

    // MARK: - Upload

    public struct UploadResult: Sendable {
        public var fileName: String
        public var documentId: Int?
        public var outcome: ReadOutcome
    }

    public func upload(_ urls: [URL], person: Int? = nil) async -> [UploadResult] {
        var results: [UploadResult] = []
        for url in urls {
            do {
                let added = try await reader.add(fileAt: url, source: "upload", personId: person)
                if !added.isNew, let doc = try await store.document(added.id), !["locked", "failed", "undone"].contains(doc.status) {
                    results.append(.init(fileName: url.lastPathComponent, documentId: added.id, outcome: .duplicate(existingId: added.id)))
                    continue
                }
                // Weekly reading on: the file waits for Sunday (opened now, so a locked PDF asks for its password at once).
                let outcome = weekly != nil ? await reader.queue(added.id) : await reader.read(added.id)
                results.append(.init(fileName: url.lastPathComponent, documentId: added.id, outcome: outcome))
            } catch {
                results.append(.init(fileName: url.lastPathComponent, documentId: nil, outcome: .failed(error.localizedDescription)))
            }
        }
        try? await markTransfers()
        return results
    }

    /// Saves a PDF password typed by Harsh (keychain only) and retries every locked file.
    public func addPDFPassword(label: String, secret: String) async throws -> Int {
        try secrets.write(service: SecretService.pdfPassword, account: uniquePasswordLabel(label), value: secret)
        let locked = try await db.rows(DocumentRow.self, "select * from documents where status = 'locked'")
        var opened = 0
        for d in locked {
            // An email's file is read at once; an uploaded file joins the weekly run.
            if weekly != nil && d.source != "email" {
                if case .waiting = await reader.queue(d.id) { opened += 1 }
            } else if case .done = await reader.read(d.id) { opened += 1 }
        }
        try? await markTransfers()
        return opened
    }

    public func pdfPasswordLabels() -> [String] { secrets.accounts(service: SecretService.pdfPassword) }

    /// "SBI · Me" if free, else "SBI · Me 2", "SBI · Me 3"…, so a saved password is never silently replaced.
    public func uniquePasswordLabel(_ label: String) -> String {
        let taken = Set(pdfPasswordLabels())
        guard taken.contains(label) else { return label }
        var n = 2
        while taken.contains("\(label) \(n)") { n += 1 }
        return "\(label) \(n)"
    }

    public func removePDFPassword(label: String) throws { try secrets.delete(service: SecretService.pdfPassword, account: label) }

    /// "Read this now": reads a waiting file at once, at the normal price.
    public func readNow(document id: Int) async -> ReadOutcome { await retry(document: id) }

    /// Collects finished weekly runs and, after Sunday 7 PM, sends the waiting files.
    public func runWeekly(now: Date = Date()) async -> WeeklyReader.Summary? {
        guard let weekly else { return nil }
        let s = await weekly.tick(now: now)
        if s.saved > 0 { try? await markTransfers() }
        return s
    }

    public func retry(document id: Int) async -> ReadOutcome {
        // A fresh start for the weekly run's count of errors, so a later weekly error doesn't fail the file at once.
        try? await db.execute("update documents set weekly_errors = 0 where id = $1", [.int(id)])
        let r = await reader.read(id)
        try? await markTransfers()
        return r
    }

    // MARK: - Spending categories

    /// Changes a transaction's category and remembers it for similar ones.
    public func setCategory(transaction t: BankTransaction, category: String, rememberSimilar: Bool) async throws -> Int {
        let (count, _) = try await db.batch("Category: \(category)", source: "manual") { tx in
            try await Self.applyCategory([t], category: category, rememberSimilar: rememberSimilar, in: tx)
        }
        return count
    }

    /// The transactions a category change touches: these, and with `rememberSimilar` the others from the same places
    /// going the same way that Harsh hasn't set himself. The candidates are read once for each direction, so a change to
    /// many transactions doesn't read them all again for each one. The assistant counts these before changing many.
    static func categoryTargets(_ rows: [BankTransaction], rememberSimilar: Bool, in db: SQLRunner) async throws -> Set<Int> {
        var targets = Set(rows.map(\.id))
        guard rememberSimilar else { return targets }
        for direction in Set(rows.map(\.direction)) {
            let keys = Set(rows.filter { $0.direction == direction }.map { Categorizer.merchantKey($0.description) }.filter { !$0.isEmpty })
            guard !keys.isEmpty else { continue }
            let others = try await db.rows(BankTransaction.self, """
            select t.*, null as institution, null as person_id from transactions t
            where t.direction = $1 and coalesce(t.category_by, '') <> 'you'
            """, [.text(direction)])
            targets.formUnion(others.filter { keys.contains(Categorizer.merchantKey($0.description)) }.map(\.id))
        }
        return targets
    }

    /// Sets the category inside the caller's batch: on the transactions, and with `rememberSimilar` as a rule for each
    /// place and on the similar ones. `targets`, when already worked out in the same transaction, saves reading the
    /// candidates again. A place seen going both ways is remembered for both. Returns how many transactions changed.
    @discardableResult
    static func applyCategory(_ rows: [BankTransaction], category: String, rememberSimilar: Bool, targets known: Set<Int>? = nil,
                              in tx: Tx) async throws -> Int {
        var targets = known ?? []
        if known == nil { targets = try await categoryTargets(rows, rememberSimilar: rememberSimilar, in: tx) }
        if rememberSimilar {
            var directions: [String: Set<String>] = [:]
            for t in rows {
                let key = Categorizer.merchantKey(t.description)
                if !key.isEmpty { directions[key, default: []].insert(t.direction) }
            }
            for (key, ways) in directions.sorted(by: { $0.key < $1.key }) {
                try await tx.execute("""
                insert into category_rules(pattern, category, direction, from_you) values ($1, $2, $3, true)
                on conflict (pattern) do update set category = excluded.category, direction = excluded.direction
                """, [.text(key), .text(category), .opt(ways.count == 1 ? ways.first : nil)])
            }
        }
        for id in targets.sorted() {
            try await tx.update("transactions", id: id, ["category": .string(category), "category_by": "you",
                                                         "is_transfer": .bool(category == "Transfer")])
        }
        return targets.count
    }

    /// Money moved between two family accounts is a transfer, not income or spending. A pair counts only when
    /// the amounts match, the dates are within two days, and one side names the other: "self", the other
    /// account's last four digits, or the other account owner's name. Ambiguous pairs are left alone.
    /// The change is one undoable step in History.
    public func markTransfers() async throws {
        struct Row: Decodable {
            let id: Int; let accountId: Int; let date: String; let description: String; let amount: Double
            let direction: String; let personId: Int?; let number: String?
        }
        let rows = try await db.rows(Row.self, """
        select t.id, t.account_id, t.date::text as date, t.description, t.amount::float8 as amount, t.direction, a.person_id, a.number
        from transactions t join accounts a on a.id = t.account_id
        where not t.is_transfer and coalesce(t.category_by, '') <> 'you'
        """)
        let people = try await store.people()

        func names(_ personId: Int?) -> [[String]] {
            guard let p = people.first(where: { $0.id == personId }) else { return [] }
            return [p.name.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 }]
        }
        func mentions(_ t: Row, _ other: Row) -> Bool {
            let d = t.description.uppercased()
            if d.contains("SELF") || d.contains("OWN ACCOUNT") || d.contains("OWN A/C") { return true }
            let last4 = String((other.number ?? "").filter(\.isNumber).suffix(4))
            if last4.count == 4 && d.contains(last4) { return true }
            let words = Set(d.split(whereSeparator: { !$0.isLetter }).map(String.init))
            return names(other.personId).contains { parts in
                guard let first = parts.first, words.contains(first) else { return false }
                return parts.count == 1 || parts.dropFirst().contains(where: words.contains)
            }
        }
        func partners(_ t: Row) -> [Row] {
            rows.filter { o in
                o.id != t.id && o.accountId != t.accountId && o.direction != t.direction && abs(o.amount - t.amount) < 0.005 &&
                abs(Dates.daysBetween(t.date, o.date) ?? 99) <= 2 && (mentions(t, o) || mentions(o, t))
            }
        }
        var ids: Set<Int> = []
        for t in rows where t.direction == "out" {
            let ps = partners(t)
            guard ps.count == 1, let o = ps.first, partners(o).map(\.id) == [t.id] else { continue }
            ids.insert(t.id)
            ids.insert(o.id)
        }
        guard !ids.isEmpty else { return }
        _ = try await db.batch("Marked transfers between family accounts", source: "manual") { tx in
            for id in ids {
                try await tx.update("transactions", id: id, ["is_transfer": true, "category": "Transfer", "category_by": "rule"])
            }
        }
    }

    // MARK: - Daily work

    public struct DailyResult: Sendable {
        public var prices: PriceUpdater.Result?
        public var mail: MailService.SyncResult?
        public var ranAt: Date
    }

    /// Prices, mail and the day's net worth point. Runs when the app opens and then about hourly;
    /// it only does real work once a day unless forced.
    public func runDaily(force: Bool = false) async -> DailyResult? {
        let last = (try? await store.setting("daily.last_run")).flatMap(Timestamp.parse)
        if !force, let last, Dates.calendar.isDateInToday(last) { return nil }
        let backfill = Int((try? await store.setting("mail.backfill_days")) ?? "") ?? 90
        let p = await prices.updateAll()
        let m = await mail.syncAll(backfillDays: backfill)
        try? await markTransfers()
        await recordNetWorth()
        try? await store.setSetting("daily.last_run", ISO8601DateFormatter().string(from: Date()))
        return DailyResult(prices: p, mail: m, ranAt: Date())
    }

    public func recordNetWorth() async {
        let people = (try? await store.people()) ?? []
        for person in [nil] + people.map({ Optional($0.id) }) {
            if let s = try? await Portfolio.snapshot(store: store, prices: prices, person: person) {
                try? await store.recordNetWorth(person: person, assets: s.assets, liabilities: s.loans)
            }
        }
    }

    // MARK: - Needs you

    public func needsYou() async -> [NeedsYou] {
        var items: [NeedsYou] = []
        let people = (try? await store.people()) ?? []
        if people.isEmpty {
            items.append(.init(id: "people", kind: .people, title: "Add the family", detail: "So the app can tell whose statement is whose", refId: nil))
        }
        // A stand-in reader (the sample family, a check run on the family's figures) needs no key.
        if model is ClaudeClient && !hasClaudeKey {
            items.append(.init(id: "key", kind: .key, title: "Claude key missing", detail: "Files can't be read yet", refId: nil))
        }
        for d in (try? await db.rows(DocumentRow.self, "select * from documents where status in ('locked','failed') order by added_at desc limit 20")) ?? [] {
            items.append(.init(id: "doc\(d.id)", kind: d.status == "locked" ? .locked : .failed,
                               title: d.status == "locked" ? "Locked file" : "Couldn't read", detail: d.fileName, refId: d.id))
        }
        for r in (try? await store.openReviews()) ?? [] {
            items.append(.init(id: "rev\(r.id)", kind: .notSure, title: r.message, detail: r.fileName, refId: r.id))
        }
        // Every item has an owner (issue #27, option A): one without asks here until Harsh says whose it is.
        for u in (try? await Ownership.unowned(db)) ?? [] {
            items.append(.init(id: "owner-\(u.table)-\(u.id)", kind: .owner, title: "Who owns this?", detail: u.words, refId: u.id, table: u.table))
        }
        for m in (try? await store.mailboxes()) ?? [] where ["reconnect", "choose", "error"].contains(m.status) {
            let title = m.status == "choose" ? "Pick money senders" : (m.status == "reconnect" ? "Sign in again" : "Mailbox problem")
            items.append(.init(id: "mb\(m.id)", kind: .mailbox, title: title, detail: m.address, refId: m.id))
        }
        let asking = (try? await store.sendersAsking()) ?? []
        if !asking.isEmpty {
            items.append(.init(id: "senders", kind: .sender, title: "\(asking.count) new money sender\(asking.count == 1 ? "" : "s")",
                               detail: asking.prefix(2).map { $0.displayName ?? $0.address }.joined(separator: ", "), refId: asking.first?.mailboxId))
        }
        if let stale = try? await db.scalarText("select min(last_price_date)::text from holdings where units > 0 and kind in ('mutual_fund','stock_in','stock_us')"),
           let days = Dates.daysBetween(stale, Dates.today()), days > 5 {
            items.append(.init(id: "prices", kind: .prices, title: "Some prices are \(days) days old", detail: "Tap to fetch again", refId: nil))
        }
        // A deposit past its maturity date keeps counting until it's marked closed or renewed (Harsh, 2026-11-13:
        // "yes i also like option 1"), so it asks here.
        for f in (try? await store.fixedDeposits(person: nil)) ?? [] where f.hasMatured() {
            items.append(.init(id: "fd\(f.id)", kind: .matured, title: "\(f.bank) fixed deposit has matured",
                               detail: "\(Money.full(f.maturityAmount ?? f.principal)) on \(Dates.short(f.maturityDate ?? "")). Mark it closed or renewed.",
                               refId: f.id))
        }
        // The assistant's spending guards (build plan, section 7): a warning at three quarters of the month's guard, and
        // a card with the button that lets it carry on once a guard is reached.
        if let m = try? await Spending(db: db).meter() {
            if m.monthReached {
                items.append(.init(id: "spend-month-\(m.month)", kind: .pausedMonth, title: "The assistant is paused for this month",
                                   detail: "It has cost \(Money.dollars(m.spent)) of the \(Money.dollars(m.limit, cents: false)) allowed. Statement reading carries on.",
                                   refId: nil))
            } else if m.nearLimit {
                items.append(.init(id: "spend-near-\(m.month)", kind: .spending,
                                   title: "The assistant has used \(Money.dollars(m.spent)) of \(Money.dollars(m.limit, cents: false)) this month",
                                   detail: "\(Money.dollars(m.left)) is left. You can change the limit in Settings.", refId: nil))
            }
            if m.dayReached && !m.monthReached {
                items.append(.init(id: "spend-day", kind: .pausedDay, title: "The assistant is paused for today",
                                   detail: "It has cost \(Money.dollars(m.today)) today, past the \(Money.dollars(Spending.dayLimit, cents: false)) a day guard.",
                                   refId: nil))
            }
        }
        let lastBackup = (try? await store.setting("backup.last")).flatMap(Timestamp.parse)
        let anyData = ((try? await db.scalarInt("select count(*) from documents")) ?? 0) > 0
        if anyData && !isSample && (lastBackup == nil || Date().timeIntervalSince(lastBackup!) > 30 * 86400) {
            items.append(.init(id: "backup", kind: .backup, title: lastBackup == nil ? "No backup yet" : "Backup is over a month old",
                               detail: "Plug in the pen drive", refId: nil))
        }
        // The daily news (build step 8) comes first, as the day's freshest: today's brief until it is read, each
        // important item until it is hidden, and a card when today's news couldn't be prepared. Then any note whose
        // day to look again has come (memory step 4).
        return await DailyNews.cards(db) + LookAgain.cards(memory, db: db) + items
    }
}
