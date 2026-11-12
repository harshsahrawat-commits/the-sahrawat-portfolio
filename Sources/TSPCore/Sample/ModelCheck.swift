import Foundation

/// A repeatable test of the model mix on the made-up household's files, whose right answers are known.
///
/// Each file is opened and prepared exactly as the app does for real files, then read by each model. Every answer is
/// scored field by field against the right answer (transactions, amounts, dates, balances, units, deposit and policy
/// details), checked with the app's own checks (which decide a re-read), and costed from the tokens used.
/// The mix's result is worked out from the single-model reads, so it costs no extra calls.
public enum ModelCheck {
    public struct Case: Sendable {
        public var name: String
        public var email: Bool
        public var text: String        // the text as sent to Claude (as printed)
        public var guess: Classifier.Guess
        public var expected: JSONValue
    }

    public struct Score: Sendable {
        public var fields = 0
        public var right = 0
        public var misses: [String] = []
        public var fraction: Double { fields == 0 ? 1 : Double(right) / Double(fields) }
        public var perfect: Bool { right == fields }
    }

    public struct Run: Sendable {
        public var caseName: String
        public var email: Bool
        public var model: ModelChoice
        public var answer: JSONValue?
        public var score: Score?
        public var problems: [String] = []   // the app's own checks; any problem means the mix re-reads
        public var usage: TokenUsage?
        public var seconds: Double = 0
        public var error: String?
        /// Whether the app would hand a failed read to the stronger model (DocumentReader.worthAStrongerTry).
        public var strongerMayTry = false
        public var answeredBy: String?
        /// Priced at the rates of the model that actually answered (a server-side fallback may have). A failed read
        /// that still used tokens (cut off, declined, not understood) counts too.
        public var cost: Double = 0
    }

    /// How many reads a run makes: each statement on three models, each email on two.
    public static func readCount(_ cases: [Case]) -> Int { cases.reduce(0) { $0 + ($1.email ? 2 : 3) } }

    /// The quick set: one of each kind of statement and the money emails (readCount says how many reads).
    public static let quickStatements: Set<Int> = [1, 2, 3, 4, 6, 22]

    // MARK: Cases

    /// The made-up files and emails, opened and prepared the way the app does it.
    public static func cases(quick: Bool = true, today: Date = Date()) throws -> [Case] {
        let book = try SampleBook(today: today)
        let family = SampleHousehold.members.enumerated().map { Redactor.FamilyMember(personId: $0.offset + 1, name: $0.element.name) }
        let passwords = SampleHousehold.savedPasswords + [("Canara · Mother", SampleHousehold.lockedFilePassword)]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tsp-check-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func statement(_ name: String, _ data: Data, _ number: Int) throws -> Case? {
            guard let expected = book.answers[number] else { return nil }
            let url = dir.appendingPathComponent(name)
            try data.write(to: url)
            let text = try TextExtractor.extract(url, passwords: passwords).text
            return Case(name: name, email: false, text: Redactor.prepare(text, family: family).text,
                        guess: Classifier.guess(text: text, fileName: name), expected: expected)
        }

        var out: [Case] = []
        for u in book.uploads where !quick || quickStatements.contains(u.number) {
            if let c = try statement(u.fileName, u.data, u.number) { out.append(c) }
        }
        for e in book.emails {
            let mail = MIME.parse(e.data)
            // Attachments are read like uploaded statements.
            for a in mail.attachments where a.fileName.lowercased().hasSuffix(".pdf") {
                let url = dir.appendingPathComponent(a.fileName)
                try a.data.write(to: url)
                let text = (try? TextExtractor.extract(url, passwords: passwords).text) ?? ""
                guard let n = SampleReader.marker(in: text), !quick || quickStatements.contains(n),
                      let c = try statement(a.fileName, a.data, n) else { continue }
                out.append(c)
            }
            // Email text the app reads as an email (the same text MailService builds). Covering notes are left out.
            guard mail.attachments.isEmpty, let n = SampleReader.marker(in: mail.text), let expected = book.answers[n] else { continue }
            let content = "From: \(mail.from)\nSubject: \(mail.subject)\nDate: \(mail.date.map { Dates.iso($0) } ?? "")\n\n\(mail.text)"
            let name = "Email \(String(format: "%02d", n)): \(mail.subject)"
            out.append(Case(name: name, email: true, text: Redactor.prepare(content, family: family).text,
                            guess: Classifier.guess(text: content, fileName: "email.txt"), expected: expected))
        }
        return out
    }

    // MARK: Reading

    /// Reads every case with each model that matters for it: statements with Haiku, Sonnet and Fable; emails with
    /// Haiku and Sonnet. Four reads at a time.
    public static func run(_ cases: [Case], reader: ReadingModel, schema: JSONValue = ReadingSchema.schema,
                           progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async -> [Run] {
        let jobs: [(Case, ModelChoice)] = cases.flatMap { c in
            (c.email ? [ModelMix.emailFirst, ModelMix.emailRecheck] : [ModelMix.haiku, ModelMix.statementFirst, ModelMix.statementRecheck])
                .map { (c, $0) }
        }
        let total = jobs.count
        var runs: [Run] = []
        await withTaskGroup(of: Run.self) { group in
            var next = 0
            func add() {
                guard next < jobs.count else { return }
                let (c, m) = jobs[next]
                next += 1
                group.addTask { await read(c, with: m, reader: reader, schema: schema) }
            }
            for _ in 0..<min(4, jobs.count) { add() }
            while let r = await group.next() {
                runs.append(r)
                await progress(runs.count, total)
                add()
            }
        }
        return runs
    }

    static func read(_ c: Case, with m: ModelChoice, reader: ReadingModel, schema: JSONValue = ReadingSchema.schema) async -> Run {
        var run = Run(caseName: c.name, email: c.email, model: m)
        let started = Date()
        do {
            let r = try await reader.read(system: ReadingSchema.system,
                                          user: ReadingSchema.userMessage(text: c.text, guess: c.guess, source: c.email ? "an email" : "an uploaded file"),
                                          schema: schema, with: m)
            let answer = ReadingSchema.expandOtherItems(DocumentReader.emptyToNull(r.value))
            run.answer = answer
            run.usage = r.usage
            run.answeredBy = r.answeredBy
            run.cost = ModelMix.cost(of: r, chosen: m)
            run.problems = ReadingCheck.problems(answer)
            run.score = score(answer, ReadingSchema.expandOtherItems(DocumentReader.emptyToNull(c.expected)))
        } catch {
            run.error = error.localizedDescription
            run.strongerMayTry = DocumentReader.worthAStrongerTry(error)
            run.cost = ModelMix.cost(of: error, chosen: m)
        }
        run.seconds = Date().timeIntervalSince(started)
        return run
    }

    // MARK: Scoring

    /// Field-by-field comparison with the right answer. Account references are not scored: the app matches them
    /// by number, and Claude sees placeholders for them.
    public static func score(_ got: JSONValue, _ want: JSONValue) -> Score {
        var s = Score()
        func check(_ ok: Bool, _ miss: @autoclosure () -> String) { s.fields += 1; if ok { s.right += 1 } else { s.misses.append(miss()) } }
        func num(_ v: JSONValue?) -> Double? { v?.double }
        func same(_ a: JSONValue?, _ b: JSONValue?, _ tol: Double = 0.01) -> Bool {
            switch (num(a), num(b)) {
            case (nil, nil): return true
            case let (x?, y?): return abs(x - y) <= tol
            default: return false
            }
        }
        func day(_ v: JSONValue?) -> String? { v?.string.flatMap(Dates.normalize) }

        check(got["doc_type"]?.string == want["doc_type"]?.string, "type: \(got["doc_type"]?.string ?? "none") instead of \(want["doc_type"]?.string ?? "")")

        let gotAccounts = got["accounts"]?.array ?? []
        for a in want["accounts"]?.array ?? [] where a["opening_balance"]?.double != nil || a["closing_balance"]?.double != nil {
            let g = gotAccounts.first { same($0["closing_balance"], a["closing_balance"]) } ?? gotAccounts.first
            check(same(g?["opening_balance"], a["opening_balance"]), "opening balance")
            check(same(g?["closing_balance"], a["closing_balance"]), "closing balance")
        }

        // Transactions: each right one found once (same date, direction and amount); extra ones count as wrong.
        var pool = got["transactions"]?.array ?? []
        var missing = 0
        for t in want["transactions"]?.array ?? [] {
            if let i = pool.firstIndex(where: { day($0["date"]) == day(t["date"]) && $0["direction"]?.string == t["direction"]?.string && same($0["amount"], t["amount"]) }) {
                pool.remove(at: i)
                s.fields += 1; s.right += 1
            } else {
                s.fields += 1; missing += 1
            }
        }
        if missing > 0 { s.misses.append("\(missing) transaction\(missing == 1 ? "" : "s") missing or wrong") }
        if !pool.isEmpty { s.fields += pool.count; s.misses.append("\(pool.count) extra transaction\(pool.count == 1 ? "" : "s")") }

        let gotHoldings = got["holdings"]?.array ?? []
        func key(_ h: JSONValue) -> String {
            (h["isin"]?.string ?? h["symbol"]?.string ?? h["name"]?.string ?? "").uppercased()
        }
        for h in want["holdings"]?.array ?? [] {
            let g = gotHoldings.first { key($0) == key(h) }
            check(same(g?["units"], h["units"], 0.001), "\(h["name"]?.string ?? "holding"): units")
            if h["value"]?.double != nil { check(same(g?["value"], h["value"], 0.5), "\(h["name"]?.string ?? "holding"): value") }
        }
        // A purchase confirmation may also list the balance it leaves; that isn't a mistake. Match by ISIN or by name.
        let bought = want["investment_transactions"]?.array ?? []
        func sameSecurity(_ a: JSONValue, _ b: JSONValue) -> Bool {
            if let x = a["isin"]?.string, let y = b["isin"]?.string { return x.uppercased() == y.uppercased() }
            return Importer.norm(a["name"]?.string) == Importer.norm(b["name"]?.string) || key(a) == key(b)
        }
        let extras = gotHoldings.filter { g in !(want["holdings"]?.array ?? []).contains { key($0) == key(g) } && !bought.contains { sameSecurity($0, g) } }
        if !extras.isEmpty { check(false, "\(extras.count) extra holdings") }

        let gotInv = got["investment_transactions"]?.array ?? []
        for t in want["investment_transactions"]?.array ?? [] {
            // The amount may be written with or without charges (net or gross): within half a percent counts.
            let ok = gotInv.contains { g in
                let amountOK: Bool = {
                    guard let w = t["amount"]?.double else { return true }
                    guard let a = g["amount"]?.double else { return false }
                    return abs(a - w) <= max(0.01, abs(w) * 0.005)
                }()
                return day(g["date"]) == day(t["date"]) && g["type"]?.string == t["type"]?.string && same(g["units"], t["units"], 0.001) && amountOK
            }
            check(ok, "\(t["name"]?.string ?? "purchase") on \(t["date"]?.string ?? "")")
        }

        func firstOf(_ list: String) -> JSONValue? { got[list]?.array?.first }
        for f in want["fixed_deposits"]?.array ?? [] {
            let g = firstOf("fixed_deposits")
            check(same(g?["principal"], f["principal"]), "deposit amount")
            check(same(g?["rate"], f["rate"]), "deposit rate")
            check(day(g?["start_date"]) == day(f["start_date"]), "deposit start date")
            check(day(g?["maturity_date"]) == day(f["maturity_date"]), "maturity date")
            check(same(g?["maturity_amount"], f["maturity_amount"], 1), f["maturity_amount"]?.double == nil ? "guessed a maturity value it couldn't read" : "maturity value")
        }
        for p in want["insurance_policies"]?.array ?? [] {
            let g = firstOf("insurance_policies")
            check(g?["kind"]?.string == p["kind"]?.string, "policy kind")
            check(same(g?["premium"], p["premium"]), "premium")
            check(same(g?["sum_assured"], p["sum_assured"]), "sum assured")
            check(day(g?["next_due"]) == day(p["next_due"]), "next premium date")
        }
        for l in want["loans"]?.array ?? [] {
            let g = firstOf("loans")
            check(same(g?["outstanding"], l["outstanding"]), "loan outstanding")
            check(same(g?["emi"], l["emi"]), "EMI")
            check(same(g?["rate"], l["rate"]), "loan rate")
            check(day(g?["end_date"]) == day(l["end_date"]), "loan end date")
        }
        for p in want["ppf_accounts"]?.array ?? [] {
            let g = firstOf("ppf_accounts")
            check(same(g?["balance"], p["balance"]), "PPF balance")
            check(day(g?["maturity_date"]) == day(p["maturity_date"]), "PPF maturity date")
            check(same(g?["deposited_this_year"], p["deposited_this_year"]), "PPF deposits this year")
        }
        if want["statement_total"]?.double != nil { check(same(got["statement_total"], want["statement_total"], 0.5), "statement total") }
        if !(want["unsure"]?.array ?? []).isEmpty { check(!(got["unsure"]?.array ?? []).isEmpty, "didn't flag what it couldn't read") }
        return s
    }

    // MARK: Whole test

    /// Where reports are kept: "model-tests" in the app's folder. They hold only made-up figures and costs.
    public static func reportURL(_ paths: AppPaths = .standard(), date: Date = Date()) -> URL {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = Dates.india; f.dateFormat = "yyyy-MM-dd-HHmm"
        return paths.root.appendingPathComponent("model-tests", isDirectory: true).appendingPathComponent("model-test-\(f.string(from: date)).md")
    }

    /// Opens and cleans the made-up files, reads them with each model, and returns the reads and the report.
    public static func runAll(full: Bool = false, cases built: [Case]? = nil, reader: ReadingModel, schema: JSONValue = ReadingSchema.schema,
                              progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async throws -> (runs: [Run], report: String) {
        let all = try built ?? cases(quick: !full)
        let runs = await run(all, reader: reader, schema: schema, progress: progress)
        return (runs, report(runs, cases: all))
    }

    /// Whether Claude's API accepts an answer format (it compiles each format into a grammar and refuses ones that
    /// are too large). Sends one tiny made-up request to Haiku 5.5; a refused format is not charged.
    public static func formatCheck(_ schema: JSONValue, reader: ReadingModel, model: ModelChoice = ModelMix.haiku) async -> String {
        var probe = model
        probe.effort = "low"
        do {
            _ = try await reader.read(system: "Return an answer with every list empty and every text empty.", user: "A made-up test with nothing in it.",
                                      schema: schema, with: probe)
            return "accepted"
        } catch let e where e.claudeError == .tooLong {
            return "accepted (answer cut short, which is fine for this check)"
        } catch {
            return "refused: \(error.localizedDescription)"
        }
    }

    /// The real Claude reader for one test run. Up front it only checks that the key is there, without reading it;
    /// the first read takes the key from the keychain once for the whole run (so macOS shows at most one box), and it
    /// stays in memory only until the run ends.
    public static func claudeReader(_ secrets: SecretStore = Keychain()) throws -> ReadingModel {
        guard Engine.hasClaudeKey(secrets) else { throw ClaudeError.noKey }
        return ClaudeClient(secrets: OneKeyRead(secrets))
    }

    // MARK: Report

    public struct Summary: Sendable {
        public var name: String
        public var files = 0
        public var fields = 0
        public var right = 0
        public var perfect = 0
        public var failed = 0
        public var cost = 0.0
        public var seconds = 0.0
        public var rereads: [String] = []
        public var accuracy: Double { fields == 0 ? 0 : Double(right) / Double(fields) }
    }

    /// The mix, decided by ReReadRule exactly as the app decides it: the first model's read; the stronger model's read
    /// when the first failed outright, or when the rule asks for a second read and the second read may be kept.
    /// Its cost includes both reads. `doubts` overrides the rule for a comparison (nil = what the app does).
    public static func mix(_ runs: [Run], email: Bool, doubts: Bool? = nil) -> Summary {
        let withDoubts = doubts ?? email
        var s = Summary(name: (email ? "Mix: Haiku 5.5, then Sonnet 5.5" : "Mix: Sonnet 5.5, then Fable 5.2")
                        + (withDoubts ? " when unsure or numbers don't add up" : " when numbers don't add up")
                        + (doubts == nil ? " (as the app does)" : ""))
        let first = ModelMix.first(forEmail: email), second = ModelMix.recheck(forEmail: email)
        for name in Set(runs.filter { $0.email == email }.map(\.caseName)).sorted() {
            guard let a = runs.first(where: { $0.caseName == name && $0.model == first }) else { continue }
            let b = runs.first { $0.caseName == name && $0.model == second }
            var pick: Run? = a
            s.cost += a.cost
            s.seconds += a.seconds
            if let answer = a.answer {
                let reasons = ReReadRule.reasons(answer, email: email, doubts: doubts)
                if !reasons.isEmpty, let b {
                    s.cost += b.cost
                    s.seconds += b.seconds
                    s.rereads.append("\(name) (\(reasons[0]))")
                    if let second = b.answer, ReReadRule.keepSecond(first: answer, second: second, email: email, doubts: doubts) { pick = b }
                }
            } else if a.strongerMayTry {
                // The first model's answer couldn't be used: the app tries the stronger one.
                pick = b
                if let b { s.cost += b.cost; s.seconds += b.seconds }
                s.rereads.append("\(name) (\(first.name) failed)")
            } else {
                pick = nil   // no key, a network failure or a cancel: the app marks the file failed
            }
            s.files += 1
            if let sc = pick?.score { s.fields += sc.fields; s.right += sc.right; if sc.perfect { s.perfect += 1 } } else { s.failed += 1 }
        }
        return s
    }

    public static func single(_ runs: [Run], model: ModelChoice, email: Bool) -> Summary {
        var s = Summary(name: "\(model.name) only")
        for r in runs where r.email == email && r.model == model {
            s.files += 1
            s.cost += r.cost
            s.seconds += r.seconds
            if let sc = r.score { s.fields += sc.fields; s.right += sc.right; if sc.perfect { s.perfect += 1 } } else { s.failed += 1 }
        }
        return s
    }

    /// Every answer with its score, for looking into a result. Made-up data only.
    public static func answersJSON(_ runs: [Run]) -> String {
        JSONValue.array(runs.map { r in
            ["file": .string(r.caseName), "model": .string(r.model.name), "answer": r.answer ?? .null,
             "problems": .array(r.problems.map { .string($0) }), "misses": .array((r.score?.misses ?? []).map { .string($0) }),
             "error": .from(r.error), "cost": .number(r.cost), "seconds": .number(r.seconds)]
        }).encodedString()
    }

    /// A short report in plain words, with the details underneath.
    public static func report(_ runs: [Run], cases: [Case] = [], date: Date = Date()) -> String {
        func pct(_ v: Double) -> String { String(format: "%.1f%%", v * 100) }
        func dollars(_ v: Double) -> String { v < 0.01 ? String(format: "$%.4f", v) : String(format: "$%.3f", v) }
        func row(_ s: Summary) -> String {
            guard s.files > 0 else { return "" }
            return "| \(s.name) | \(pct(s.accuracy)) | \(s.perfect) of \(s.files)\(s.failed > 0 ? " (\(s.failed) failed)" : "") | \(dollars(s.cost / Double(s.files))) | \(Int((s.seconds / Double(s.files)).rounded())) s |\n"
        }
        var out = "# Model test on the made-up household\n\n\(Dates.dayLabel(date)) \(Dates.iso(date).prefix(4)). Made-up files only, sent the same way as real ones (as printed).\n\n"
        for email in [false, true] {
            let mine = runs.filter { $0.email == email }
            guard !mine.isEmpty else { continue }
            let files = Set(mine.map(\.caseName)).count
            out += email ? "## Emails (\(files))\n\n" : "## Statements (\(files))\n\n"
            out += "| Reader | Right answers | Fully right files | Cost per file | Time per file |\n|---|---|---|---|---|\n"
            let m = mix(runs, email: email)
            let other = mix(runs, email: email, doubts: !email)
            out += row(m)
            out += row(other)
            for model in email ? [ModelMix.emailFirst, ModelMix.emailRecheck] : [ModelMix.haiku, ModelMix.statementFirst, ModelMix.statementRecheck] {
                out += row(single(runs, model: model, email: email))
            }
            out += "\nRead again as the app does: \(m.rereads.count) of \(m.files)" + (m.rereads.isEmpty ? ".\n" : ": " + m.rereads.joined(separator: "; ") + ".\n")
            out += "Read again \(email ? "only when numbers don't add up" : "also on doubts"): \(other.rereads.count) of \(other.files)"
                + (other.rereads.isEmpty ? ".\n" : ": " + other.rereads.joined(separator: "; ") + ".\n")
            out += "\n"
        }
        out += "## Where answers were wrong\n\n"
        let wrong = runs.filter { $0.error != nil || !($0.score?.perfect ?? true) }.sorted { ($0.caseName, $0.model.name) < ($1.caseName, $1.model.name) }
        if wrong.isEmpty { out += "Nowhere: every read was fully right.\n" }
        for r in wrong {
            out += "- \(r.model.name), \(r.caseName): " + (r.error ?? r.score!.misses.joined(separator: "; ")) + "\n"
        }
        // Doubts the readers raised on files they got fully right: the ones to make unnecessary over time.
        out += "\n## Doubts\n\n"
        for model in [ModelMix.haiku, ModelMix.sonnet, ModelMix.fable] {
            let mine = runs.filter { $0.model == model && $0.answer != nil }
            guard !mine.isEmpty else { continue }
            let doubts = mine.flatMap { r in r.problems.filter { $0.hasPrefix("unsure:") }.map { (r, $0) } }
            // Needless: raised on an answer that was fully right, about a file with nothing really unclear in it
            // (the smudged scan's doubt is the right one to raise).
            let unclear = Set(cases.filter { !($0.expected["unsure"]?.array ?? []).isEmpty }.map(\.name))
            let needless = doubts.filter { ($0.0.score?.perfect ?? false) && !unclear.contains($0.0.caseName) }
            out += "- \(model.name): \(doubts.count) doubt\(doubts.count == 1 ? "" : "s") on \(mine.count) files, \(needless.count) of them on answers that were fully right.\n"
        }
        let total = runs.map(\.cost).reduce(0, +)
        out += "\nThis test made \(runs.count) reads and cost about \(dollars(total)) at list prices.\n"
        return out
    }
}
