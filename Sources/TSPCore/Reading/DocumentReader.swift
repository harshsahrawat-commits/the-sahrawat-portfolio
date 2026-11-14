import Foundation

public enum ReadOutcome: Sendable, Equatable {
    case done(ImportSummary)
    /// Saved, opened and checked on the Mac; read in the weekly run (or at once with "Read this now").
    case waiting
    case locked
    case duplicate(existingId: Int)
    case failed(String)
}

/// The whole path for one file: keep a copy on the Mac, open it (with a keychain password if locked), have Claude read
/// its text (as it is; see Redactor.hideBeforeReading), check the answer, and save it in one undoable batch.
public final class DocumentReader: @unchecked Sendable {
    let db: DB
    let paths: AppPaths
    let secrets: SecretStore
    let model: ReadingModel

    public init(db: DB, paths: AppPaths, secrets: SecretStore, model: ReadingModel) {
        self.db = db; self.paths = paths; self.secrets = secrets; self.model = model
    }

    public struct Added: Sendable { public let id: Int; public let isNew: Bool }

    /// Copies a file into the app's folder. The same file twice is recognised by its fingerprint.
    public func add(fileAt url: URL, source: String, mailboxId: Int? = nil, messageId: Int? = nil, personId: Int? = nil,
                    docType: String? = nil) async throws -> Added {
        let data = try Data(contentsOf: url)
        return try await add(data: data, fileName: url.lastPathComponent, source: source, mailboxId: mailboxId,
                             messageId: messageId, personId: personId, docType: docType)
    }

    public func add(data: Data, fileName: String, source: String, mailboxId: Int? = nil, messageId: Int? = nil,
                    personId: Int? = nil, docType: String? = nil) async throws -> Added {
        let sha = TextExtractor.sha256(data)
        if let existing = try await db.scalarInt("select id from documents where sha256 = $1", [.text(sha)]) {
            return Added(id: existing, isNew: false)
        }
        let ext = (fileName as NSString).pathExtension.lowercased()
        let stored = sha + (ext.isEmpty ? "" : "." + ext)
        let dest = paths.documents.appendingPathComponent(stored)
        try paths.prepare()
        if !FileManager.default.fileExists(atPath: dest.path) {
            try data.write(to: dest, options: [.atomic])
        }
        let kind = FileKind.of(URL(fileURLWithPath: fileName)).rawValue
        let id = try await db.insert("documents", [
            "sha256": .string(sha), "file_name": .string(fileName), "stored_name": .string(stored), "kind": .string(kind),
            "size_bytes": .number(Double(data.count)), "source": .string(source), "mailbox_id": .from(mailboxId),
            "mail_message_id": .from(messageId), "person_id": .from(personId), "doc_type": .from(docType),
            "status": .string(docType == "paper" ? "stored" : "new"),
        ])
        return Added(id: id, isNew: true)
    }

    public func storedURL(_ doc: DocumentRow) -> URL { paths.documents.appendingPathComponent(doc.storedName) }

    /// Saved PDF passwords, best guesses first. Values stay in memory only for this read.
    func passwords(preferring words: [String]) -> [(label: String, secret: String)] {
        let labels = secrets.accounts(service: SecretService.pdfPassword)
        let lowered = words.map { $0.lowercased() }
        let sorted = labels.sorted { a, b in
            let sa = lowered.filter { a.lowercased().contains($0) }.count
            let sb = lowered.filter { b.lowercased().contains($0) }.count
            return sa > sb
        }
        return sorted.compactMap { label in secrets.read(service: SecretService.pdfPassword, account: label).map { (label, $0) } }
    }

    func setStatus(_ id: Int, _ status: String, note: String? = nil) async {
        try? await db.execute("update documents set status = $2, status_note = $3 where id = $1", [.int(id), .text(status), .opt(note)])
    }

    /// Reads one stored document. Safe to call again after a password is added.
    /// A file opened on the Mac and ready to send: its text, who's in the family, and the app's own guess.
    struct Prepared {
        let id: Int
        let doc: DocumentRow
        let extracted: ExtractedText
        let redaction: Redaction
        let guess: Classifier.Guess
        let people: [Person]
        var isEmail: Bool { doc.kind == "email" }
        var source: String { doc.source == "email" ? "an email" : "an uploaded file" }
    }
    enum Preparation { case ready(Prepared), stopped(ReadOutcome) }

    /// Steps 1 and 2: the text out of the file, on the Mac (a locked file stops here and asks for its password), and
    /// the family's names, which are needed to tell whose statement this is. `marking` is the status shown meanwhile.
    func prepare(_ id: Int, extraText: String? = nil, marking: String? = "reading") async -> Preparation {
        guard let doc = try? await db.row(DocumentRow.self, "select * from documents where id = $1", [.int(id)]) else {
            return .stopped(.failed("The file is missing."))
        }
        if let marking { await setStatus(id, marking) }
        let url = storedURL(doc)

        // 1. Text out of the file, on the Mac.
        let extracted: ExtractedText
        do {
            if doc.kind == "email" {
                let body = try extraText ?? String(contentsOf: url, encoding: .utf8)
                extracted = ExtractedText(text: body, pages: 1, usedOCR: false)
            } else {
                let people = (try? await db.rows(Person.self, "select * from people")) ?? []
                var hints = people.map { $0.name.split(separator: " ").first.map(String.init) ?? "" }
                hints += [doc.institution ?? "", Classifier.institution(forEmail: doc.fileName) ?? ""]
                hints += doc.fileName.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                extracted = try TextExtractor.extract(url, passwords: passwords(preferring: hints.filter { !$0.isEmpty }))
            }
        } catch ExtractError.locked {
            await setStatus(id, "locked", note: "Needs its password")
            return .stopped(.locked)
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            return .stopped(.failed(error.localizedDescription))
        }
        let text = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 30 else {
            await setStatus(id, "failed", note: "No readable text found")
            return .stopped(.failed("No readable text found."))
        }

        // 2. The text goes to Claude as it is (Harsh, 2026-11-12, option A); Redactor.hideBeforeReading would clean it first.
        // The family's names are needed first, so the app can tell whose statement this is.
        let people = (try? await db.rows(Person.self, "select * from people")) ?? []
        guard !people.isEmpty else {
            await setStatus(id, "failed", note: "Add the family's names first, then try again")
            return .stopped(.failed("Add the family's names first, so the app can tell whose statement this is."))
        }
        let redaction = Redactor.prepare(text, family: people.map { .init(personId: $0.id, name: $0.name) })
        // A file that came by email: the sender's address names the bank more surely than words in the text.
        let sender = try? await db.scalarText("select m.sender from mail_messages m join documents d on d.mail_message_id = m.id where d.id = $1", [.int(id)])
        let guess = Classifier.guess(text: text, fileName: doc.fileName, sender: sender ?? nil)
        return .ready(Prepared(id: id, doc: doc, extracted: extracted, redaction: redaction, guess: guess, people: people))
    }

    /// Saves the file to be read in the weekly run: opened and checked on the Mac now (so a locked PDF asks for its
    /// password straight away), read on Sunday at half price, or at once with "Read this now".
    public func queue(_ id: Int) async -> ReadOutcome {
        if case .stopped(let outcome) = await prepare(id, marking: nil) { return outcome }
        await setStatus(id, "waiting", note: "Waiting for Sunday's reading")
        return .waiting
    }

    public func read(_ id: Int, extraText: String? = nil) async -> ReadOutcome {
        let p: Prepared
        switch await prepare(id, extraText: extraText) {
        case .stopped(let outcome): return outcome
        case .ready(let ready): p = ready
        }
        let doc = p.doc, redaction = p.redaction, guess = p.guess

        // 3. Claude reads the text (in parts if it is long): a quicker model first, and the stronger one only when the
        // ReReadRule says so (for statements: the numbers don't add up), or when the first model fails outright.
        let isEmail = p.isEmail, source = p.source
        let first = ModelMix.first(forEmail: isEmail), second = ModelMix.recheck(forEmail: isEmail)
        let raw: JSONValue
        var readBy: String
        var cost = 0.0
        do {
            do {
                let one = try await readInChunks(redaction.text, guess: guess, source: source, with: first)
                var best = one.value
                readBy = one.answeredBy
                cost += one.cost
                if !ReReadRule.reasons(one.value, email: isEmail).isEmpty {
                    do {
                        let two = try await readInChunks(redaction.text, guess: guess, source: source, with: second)
                        cost += two.cost
                        if ReReadRule.keepSecond(first: one.value, second: two.value, email: isEmail) { best = two.value }
                        if two.answeredBy != readBy { readBy += ", checked by " + two.answeredBy }
                    } catch {
                        cost += FailedRead.cost(of: error)
                        readBy += ", \(second.name) couldn't check it"
                    }
                }
                raw = best
            } catch let firstError {
                // The first model's answer couldn't be used (not understood, declined, cut off, or Claude stayed busy):
                // the stronger one tries before the file is marked as failed. A missing key or a cancel is not retried.
                cost += FailedRead.cost(of: firstError)
                guard Self.worthAStrongerTry(firstError) else { throw firstError }
                do {
                    let two = try await readInChunks(redaction.text, guess: guess, source: source, with: second)
                    raw = two.value
                    cost += two.cost
                    readBy = two.answeredBy + " (\(first.name) couldn't read it)"
                } catch {
                    cost += FailedRead.cost(of: error)
                    throw firstError
                }
            }
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            // A failed read can still have cost money; it counts in the month's spend like any other.
            if cost > 0 { try? await db.execute("update documents set read_cost = $2 where id = $1", [.int(id), .double(cost)]) }
            return .failed(error.localizedDescription)
        }
        return await finish(p, raw: raw, readBy: readBy, cost: cost)
    }

    /// Step 4: check the answer and save it in one undoable batch, then record who read it and what it cost.
    func finish(_ p: Prepared, raw: JSONValue, readBy: String, cost: Double) async -> ReadOutcome {
        let id = p.id, doc = p.doc, people = p.people, extracted = p.extracted, guess = p.guess
        let restored = p.redaction.restore(raw)
        do {
            let rules = try await db.rows(CategoryRule.self, "select * from category_rules")
            // The answer and the file's status are saved in one transaction, so a crash can never leave an answer saved
            // with the file still waiting (which would save it a second time). documents isn't in the undo log.
            let (summary, _) = try await db.batch("Read \(doc.fileName)", source: doc.source) { tx in
                let importer = Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: id,
                                        documentPerson: doc.personId, source: doc.source)
                let summary = try await importer.apply(restored)
                try await tx.execute("""
                update documents set status = $2, status_note = $3, doc_type = coalesce(doc_type, $4), institution = coalesce($5, institution),
                       pages = $6, password_label = $7, batch_id = current_setting('tsp.batch')::int, read_at = now(),
                       period_start = $8::date, period_end = $9::date, read_by = $10, read_cost = $11,
                       weekly_batch_id = null, first_answer = null, weekly_errors = 0
                where id = $1
                """, [.int(id), .text(summary.notSure > 0 ? "not_sure" : "done"), .text(Self.summaryLine(summary)), .text(summary.docType),
                      .opt(summary.institution ?? guess.institution), .int(extracted.pages), .opt(extracted.passwordLabel),
                      .opt(restored["period_start"]?.string.flatMap(Dates.normalize)), .opt(restored["period_end"]?.string.flatMap(Dates.normalize)),
                      .text(readBy), .double(cost)])
                return summary
            }
            let status = summary.notSure > 0 ? "not_sure" : "done"
            AppLog.shared.note("read document \(id): \(status)")
            return .done(summary)
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            return .failed(error.localizedDescription)
        }
    }

    /// What a read added, in words: "1 transaction · 3 holdings". Shown on Upload.
    public static func summaryLine(_ s: ImportSummary) -> String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }
        var parts: [String] = []
        if s.transactions > 0 { parts.append(count(s.transactions, "transaction", "transactions")) }
        if s.holdings > 0 { parts.append(count(s.holdings, "holding", "holdings")) }
        if s.investmentTransactions > 0 { parts.append(count(s.investmentTransactions, "purchase or sale", "purchases or sales")) }
        if s.others > 0 { parts.append(count(s.others, "other item", "other items")) }
        if s.duplicates > 0 { parts.append("\(s.duplicates) already known") }
        if parts.isEmpty { parts.append("Nothing new") }
        if s.notSure > 0 { parts.append("\(s.notSure) to check") }
        return parts.joined(separator: " · ")
    }

    struct ChunkedRead { var value: JSONValue; var cost: Double; var answeredBy: String }

    /// A read that failed, with what it had spent by then (parts already read, and a failed answer's own tokens).
    struct FailedRead: Error, LocalizedError {
        let error: Error
        let cost: Double
        var errorDescription: String? { error.localizedDescription }
        static func cost(of error: Error) -> Double { (error as? FailedRead)?.cost ?? 0 }
    }

    /// Errors where a stronger model may do better. Not a missing or refused key, a cancel or a network failure.
    static func worthAStrongerTry(_ error: Error) -> Bool {
        switch ((error as? FailedRead)?.error ?? error).claudeError {
        case .badOutput, .refused, .tooLong, .busy: return true
        default: return false
        }
    }

    /// Splits long text by pages so each part fits comfortably, then joins the answers. Each request is priced on
    /// its own, at the rates of the model that actually answered it.
    /// Long text is read in parts of at most this many characters, both now and in the weekly run.
    static let chunkLimit = 90_000

    func readInChunks(_ text: String, guess: Classifier.Guess, source: String, with choice: ModelChoice, limit: Int = chunkLimit) async throws -> ChunkedRead {
        let chunks = Self.chunk(text, limit: limit)
        var results: [JSONValue] = []
        var cost = 0.0
        var answeredBy: String?
        for c in chunks {
            do {
                let r = try await model.read(system: ReadingSchema.system, user: ReadingSchema.userMessage(text: c, guess: guess, source: source),
                                             schema: ReadingSchema.schema, with: choice)
                results.append(Self.emptyToNull(r.value))
                cost += ModelMix.cost(of: r, chosen: choice)
                answeredBy = answeredBy ?? (r.answeredBy == nil ? nil : ModelMix.answering(r.answeredBy, chosen: choice).name)
            } catch let e where e.claudeError == .tooLong && limit > 12_000 {
                // Cut off at the length limit: the tokens it used are paid for, and the part is read again in halves.
                cost += ModelMix.cost(of: e, chosen: choice)
                do {
                    let part = try await readInChunks(c, guess: guess, source: source, with: choice, limit: limit / 2)
                    results.append(part.value)
                    cost += part.cost
                    if part.answeredBy != choice.name { answeredBy = answeredBy ?? part.answeredBy }
                } catch {
                    throw FailedRead(error: (error as? FailedRead)?.error ?? error, cost: cost + FailedRead.cost(of: error))
                }
            } catch {
                throw FailedRead(error: error, cost: cost + ModelMix.cost(of: error, chosen: choice))
            }
        }
        return ChunkedRead(value: ReadingSchema.expandOtherItems(Self.merge(results)), cost: cost, answeredBy: answeredBy ?? choice.name)
    }

    /// The schema uses empty strings for "not shown"; the importer works with nulls.
    static func emptyToNull(_ v: JSONValue) -> JSONValue {
        switch v {
        case .string(let s): return s.trimmingCharacters(in: .whitespaces).isEmpty ? .null : v
        case .array(let a): return .array(a.map(emptyToNull))
        case .object(let o): return .object(o.mapValues(emptyToNull))
        default: return v
        }
    }

    static func chunk(_ text: String, limit: Int) -> [String] {
        guard text.count > limit else { return [text] }
        let pages = text.components(separatedBy: "--- Page ")
        var chunks: [String] = []
        var current = ""
        for (i, p) in pages.enumerated() {
            let page = i == 0 ? p : "--- Page " + p
            if current.count + page.count > limit && !current.isEmpty {
                chunks.append(current)
                current = ""
            }
            if page.count > limit {
                // One enormous page: cut on line breaks.
                var piece = ""
                for line in page.components(separatedBy: "\n") {
                    if piece.count + line.count > limit { chunks.append(piece); piece = "" }
                    piece += line + "\n"
                }
                current += piece
            } else {
                current += page
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func merge(_ parts: [JSONValue]) -> JSONValue {
        guard parts.count > 1 else { return parts.first ?? [:] }
        var out: [String: JSONValue] = [:]
        let lists = ["holdings", "transactions", "investment_transactions", "other_items", "fixed_deposits", "insurance_policies", "loans", "ppf_accounts", "unsure"]
        for p in parts {
            guard let o = p.object else { continue }
            for (k, v) in o {
                if lists.contains(k) {
                    out[k] = .array((out[k]?.array ?? []) + (v.array ?? []))
                } else if k == "accounts" {
                    var accounts = out[k]?.array ?? []
                    for a in v.array ?? [] {
                        // A ref with no letters or digits ("", "-") can't tell two accounts apart, so it matches nothing.
                        let key = Importer.norm(a["ref"]?.string)
                        if !key.isEmpty, let i = accounts.firstIndex(where: { Importer.norm($0["ref"]?.string) == key }), var existing = accounts[i].object {
                            if let c = a["closing_balance"], !c.isNull { existing["closing_balance"] = c }
                            if existing["opening_balance"]?.isNull ?? true, let o = a["opening_balance"] { existing["opening_balance"] = o }
                            accounts[i] = .object(existing)
                        } else {
                            accounts.append(a)
                        }
                    }
                    out[k] = .array(accounts)
                } else if k == "period_end" || k == "statement_date" {
                    if !v.isNull { out[k] = v }
                } else if out[k] == nil || out[k]!.isNull {
                    out[k] = v
                }
            }
        }
        return .object(out)
    }
}
