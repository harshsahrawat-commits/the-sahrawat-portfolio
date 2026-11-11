import Foundation

/// A made-up family for trying the whole app without real statements or real mailboxes.
///
/// Sample data lives in its own folder with its own database ("TSP Sample" next to "TSP"), so it never mixes with
/// real data, and removing it is one step: the folder is deleted. Its files go through the same reading steps as real
/// ones (opening locked PDFs, reading scans, cleaning out personal details, checking totals, skipping duplicates),
/// except that the answers come from a script instead of Claude, so trying it costs nothing.
public enum SampleHousehold {
    public struct Member: Sendable { public let name: String; public let label: String }
    public static let members = [Member(name: "Kabir Sample", label: "Me"), Member(name: "Lata Sample", label: "Mother"),
                                 Member(name: "Riya Sample", label: "Sister")]

    /// Made-up passwords that are already "saved" in sample mode, so two locked sample files open by themselves.
    public static let savedPasswords: [(label: String, secret: String)] = [("SBI · Mother", "sbi-sample-1958"), ("CAMS · Mother", "cams-sample-2026")]
    /// One locked sample file's password is not saved, so the locked-file steps can be tried. It is made up.
    public static let lockedFilePassword = "canara-sample-11"

    /// "~/Library/Application Support/TSP Sample" beside the real "TSP" folder.
    public static func paths(beside real: AppPaths) -> AppPaths {
        AppPaths(root: real.root.deletingLastPathComponent().appendingPathComponent(real.root.lastPathComponent + " Sample", isDirectory: true))
    }

    /// A file only the sample writes, in a folder it made itself. Removal needs it.
    static let markerName = ".tsp-sample-folder"

    /// An engine on the sample folder: made-up passwords in memory only, scripted reading, made-up mailboxes.
    public static func engine(paths: AppPaths) -> Engine {
        markIfNew(paths)
        let secrets = MemorySecretStore()
        for p in savedPasswords { try? secrets.write(service: SecretService.pdfPassword, account: p.label, value: p.secret) }
        let reader = SampleReader(answersFile: paths.root.appendingPathComponent("sample-answers.json"))
        return Engine(paths: paths, secrets: secrets, model: reader, sampleMail: paths.root.appendingPathComponent("sample-mail", isDirectory: true))
    }

    /// Marks a folder as the sample's own, but only when the sample is creating it (missing or empty).
    static func markIfNew(_ paths: AppPaths) {
        let fm = FileManager.default
        let contents = (try? fm.contentsOfDirectory(atPath: paths.root.path)) ?? []
        guard contents.isEmpty || contents == [markerName] else { return }
        try? fm.createDirectory(at: paths.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data("Made by The Sahrawat Portfolio for the made-up sample family.\n".utf8).write(to: paths.root.appendingPathComponent(markerName))
    }

    /// Deletes the sample folder and everything in it, only if the sample made it. The real data folder is never touched.
    public static func remove(_ paths: AppPaths) throws {
        let fm = FileManager.default
        let refuse = DatabaseError.message("That folder wasn't made by the sample family, so it is left alone.")
        guard paths.root.lastPathComponent.hasSuffix(" Sample") else { throw refuse }
        guard fm.fileExists(atPath: paths.root.path) else { return }
        guard fm.fileExists(atPath: paths.root.appendingPathComponent(markerName).path) else { throw refuse }
        try fm.removeItem(at: paths.root)
    }

    public struct Report: Sendable {
        public var files: [(name: String, outcome: ReadOutcome)] = []
        public var mail: [(address: String, documents: Int, problems: [String])] = []
    }

    /// Fills an empty sample engine: the family, every sample file read through the normal steps, two mailboxes read
    /// and one left for Harsh to pick senders, the things people type in by hand, and a year of net worth history.
    @discardableResult
    public static func load(into engine: Engine, today: Date = Date()) async throws -> Report {
        guard engine.isSample, let mailRoot = engine.sampleMail else { throw DatabaseError.message("Sample data only goes into the sample folder.") }
        let db = engine.db!
        guard (try await db.scalarInt("select count(*) from people") ?? 0) == 0 else { return Report() }
        let book = try SampleBook(today: today)
        var report = Report()

        // The scripted answers, kept on disk so mail picked later can still be read.
        let answers = JSONValue.object(Dictionary(uniqueKeysWithValues: book.answers.map { (String($0.key), $0.value) }))
        try Data(answers.encodedString().utf8).write(to: engine.paths.root.appendingPathComponent("sample-answers.json"), options: .atomic)

        var people: [Int] = []
        _ = try await db.batch("Sample family (made up)", source: "setup") { tx in
            for (i, m) in members.enumerated() {
                people.append(try await tx.insert("people", ["name": .string(m.name), "label": .string(m.label), "sort": .number(Double(i))]))
            }
        }
        try await engine.store.setSetting("sample.made", Dates.iso(today))

        // Files dropped on Upload, oldest statements first.
        let folder = engine.paths.root.appendingPathComponent("sample-files", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for u in book.uploads {
            let url = folder.appendingPathComponent(u.fileName)
            try u.data.write(to: url, options: .atomic)
            urls.append(url)
        }
        for r in await engine.upload(urls) { report.files.append((r.fileName, r.outcome)) }

        // Mailboxes: every one is scanned for senders; two are read, one waits for Harsh to pick senders.
        for (i, box) in book.mailboxes.enumerated() {
            let dir = mailRoot.appendingPathComponent(box.account, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for e in book.emails where e.mailbox == i { try e.data.write(to: dir.appendingPathComponent(e.fileName), options: .atomic) }
            let id = try await db.insert("mailboxes", ["person_id": .number(Double(people[box.person.rawValue])), "provider": .string(box.provider),
                                                       "address": .string(box.address), "secret_account": .string(box.account), "status": "new"])
            guard let mailbox = try await db.row(Mailbox.self, "select * from mailboxes where id = $1", [.int(id)]) else { continue }
            try await engine.mail.scan(mailbox)
            if box.leaveForHarsh { continue }
            try await engine.mail.confirmSenders(id)
            if let active = try await db.row(Mailbox.self, "select * from mailboxes where id = $1", [.int(id)]) {
                let r = try await engine.mail.sync(active, backfillDays: 90)
                report.mail.append((box.address, r.documents, r.problems))
            }
        }
        try? await engine.markTransfers()

        // What people type in by hand: property and gold at home.
        let typed = book.typed
        _ = try await db.batch("Sample property and gold (made up)", source: "manual") { tx in
            for p in typed.properties {
                let id = try await tx.insert("properties", p.values)
                for (who, share) in p.owners {
                    try await tx.insert("property_owners", ["property_id": .number(Double(id)), "person_id": .number(Double(people[who.rawValue])),
                                                            "share": .number(share)])
                }
            }
            for (who, values) in typed.metals {
                var v = values
                v["person_id"] = .number(Double(people[who.rawValue]))
                try await tx.insert("metals", v)
            }
            // The home loan belongs to the Noida flat.
            try await tx.execute("update loans set property_id = (select id from properties where name = 'Flat in Noida'), emi_day = 5 where lower(lender) = 'canara bank'")
        }

        // A dollar rate for the US shares until the first live price check, then a year of net worth history.
        try await db.execute("insert into fx_rates(pair, date, rate, source) values ('USDINR', $1::date, 93.69, 'sample') on conflict do nothing",
                             [.text(Dates.iso(today))])
        try await netWorthHistory(engine, today: today, people: people)
        return report
    }

    /// Made-up month-end points for the net worth chart, ending at today's real total of the sample data.
    static func netWorthHistory(_ engine: Engine, today: Date, people: [Int]) async throws {
        for person in [nil] + people.map(Optional.some) {
            let now = try await Portfolio.snapshot(store: engine.store, prices: engine.prices, person: person)
            try await engine.db.transaction { tx in
                for i in stride(from: 360, through: 30, by: -30) {
                    let f = 0.84 + 0.16 * Double(360 - i) / 360 + sin(Double(i) / 45) * 0.012
                    try await tx.execute("""
                    insert into networth_daily(date, person_id, assets, liabilities) values ($1::date - $2::int, $3, $4, $5) on conflict do nothing
                    """, [.text(Dates.iso(today)), .int(i), .int(person ?? 0), .double(now.assets * f),
                          .double(now.loans * (1.12 - 0.12 * Double(360 - i) / 360))])
                }
            }
        }
        await engine.recordNetWorth()
    }
}

/// Reads sample files by script. Each sample file says "(sample NN)"; the answer is what a careful reader would
/// return for it. Any other file is refused in plain words, so sample mode never calls Claude or costs anything.
final class SampleReader: ReadingModel, @unchecked Sendable {
    let answersFile: URL
    private var answers: [String: JSONValue]?
    private let lock = NSLock()
    /// Every text it was sent, so tests can check that no personal detail reached it.
    private(set) var seen: [String] = []

    init(answersFile: URL) { self.answersFile = answersFile }

    static let notSample = "In sample mode only the sample files can be read. Remove the sample data to read your own files."

    func read(system: String, user: String, schema: JSONValue, with choice: ModelChoice) async throws -> ReadResult {
        ReadResult(value: try await extract(system: system, user: user, schema: schema), answeredBy: "the sample script")
    }

    func extract(system: String, user: String, schema: JSONValue) async throws -> JSONValue {
        let all: [String: JSONValue] = lock.withLock {
            seen.append(user)
            if answers == nil, let data = try? Data(contentsOf: answersFile) { answers = JSONValue.parse(String(decoding: data, as: UTF8.self))?.object }
            return answers ?? [:]
        }
        guard let number = Self.marker(in: user), let answer = all[String(number)] else { throw DatabaseError.message(Self.notSample) }
        return answer
    }

    /// Finds "(sample 07)"; scans can turn a 0 into an O, so that is allowed for.
    static func marker(in text: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: #"(?i)\(\s*sample\s+([0-9oO]{2})\s*\)"#),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return Int(text[r].replacingOccurrences(of: "o", with: "0").replacingOccurrences(of: "O", with: "0"))
    }
}

/// Made-up mailboxes: a folder of .eml files stands in for the mail server. Nothing goes over the network.
final class SampleMailSource: MailSource, @unchecked Sendable {
    let folder: URL
    init(folder: URL) { self.folder = folder }

    func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "eml" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func header(_ url: URL) -> MailHeader? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let h = MIME.parseHeaders(data)
        return MailHeader(id: url.lastPathComponent, from: h.from, address: h.address.lowercased(), subject: h.subject, date: h.date)
    }

    func allHeaders(progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> [MailHeader] {
        let all = files().compactMap(header)
        await progress(all.count, all.count)
        return all
    }

    func headers(since: Date, from senders: [String]?) async throws -> [MailHeader] {
        let wanted = senders.map { Set($0.map { $0.lowercased() }) }
        return files().compactMap(header).filter { h in
            (h.date ?? .distantPast) >= since.addingTimeInterval(-86400) && (wanted == nil || wanted!.contains(h.address))
        }
    }

    func raw(id: String) async throws -> Data { try Data(contentsOf: folder.appendingPathComponent(id)) }
    func close() async {}
}

/// Switching between the real data and the sample family. Whatever goes wrong with the sample, the app ends up on the
/// real data with a plain note, never stuck on an error screen.
public enum SampleSwitch {
    public struct Outcome {
        public let engine: Engine
        public let sample: Bool
        public let note: String?
    }

    /// The sample folder can be used if it doesn't exist yet, is empty, or was made by the sample.
    public static func canUse(_ paths: AppPaths) -> Bool {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: paths.root.path) else { return true }
        return contents.isEmpty || contents.contains(SampleHousehold.markerName)
    }

    /// Opens the sample family (making it if needed). If it can't, the real data opens and the note says why.
    public static func enter(sample makeSample: () -> Engine, real makeReal: () -> Engine, samplePaths: AppPaths) async throws -> Outcome {
        guard canUse(samplePaths) else {
            return try await backToReal(makeReal, note: "A folder named \(samplePaths.root.lastPathComponent) already exists and wasn't made by the sample family, so it was left alone. Your own data is open.")
        }
        let sample = makeSample()
        do {
            try await sample.start()
            if (try await sample.db.scalarInt("select count(*) from people") ?? 0) == 0 { try await SampleHousehold.load(into: sample) }
            return Outcome(engine: sample, sample: true, note: nil)
        } catch {
            await sample.stop()
            try? SampleHousehold.remove(samplePaths)   // only a folder the sample made
            return try await backToReal(makeReal, note: "The sample family couldn't be made (\(error.localizedDescription)). Your own data is open.")
        }
    }

    /// Leaves the sample family: deletes its folder if the sample made it, otherwise leaves it in place and says so.
    /// Either way the real data opens.
    public static func leave(_ current: Engine, real makeReal: () -> Engine, samplePaths: AppPaths) async throws -> Outcome {
        await current.stop()
        var note: String?
        do { try SampleHousehold.remove(samplePaths) } catch {
            note = "The sample folder couldn't be deleted, so it was left in place at \(samplePaths.root.path). Your own data is open."
        }
        return try await backToReal(makeReal, note: note)
    }

    static func backToReal(_ makeReal: () -> Engine, note: String?) async throws -> Outcome {
        let real = makeReal()
        try await real.start()
        return Outcome(engine: real, sample: false, note: note)
    }
}
