import Foundation

public enum ReadOutcome: Sendable, Equatable {
    case done(ImportSummary)
    case locked
    case duplicate(existingId: Int)
    case failed(String)
}

/// The whole path for one file: keep a copy on the Mac, open it (with a keychain password if locked),
/// clean out personal details, have Claude read it, check it, and save it in one undoable batch.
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
    public func read(_ id: Int, extraText: String? = nil) async -> ReadOutcome {
        guard let doc = try? await db.row(DocumentRow.self, "select * from documents where id = $1", [.int(id)]) else {
            return .failed("The file is missing.")
        }
        await setStatus(id, "reading")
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
            return .locked
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            return .failed(error.localizedDescription)
        }
        let text = extracted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > 30 else {
            await setStatus(id, "failed", note: "No readable text found")
            return .failed("No readable text found.")
        }

        // 2. Identifiers out (PAN, account and card numbers, phones, emails, addresses) before anything leaves the Mac.
        // The family's names are needed first, so the app can tell whose statement this is.
        let people = (try? await db.rows(Person.self, "select * from people")) ?? []
        guard !people.isEmpty else {
            await setStatus(id, "failed", note: "Add the family's names first, then try again")
            return .failed("Add the family's names first, so the app can tell whose statement this is.")
        }
        let redactor = Redactor(family: people.map { .init(personId: $0.id, name: $0.name) })
        let redaction = redactor.redact(text)
        let guess = Classifier.guess(text: text, fileName: doc.fileName)

        // 3. Claude reads the cleaned text (in parts if it is long): a quicker model first, and the stronger one again
        // only if the app's own checks find a problem or the first read says it is unsure (see ModelMix).
        let isEmail = doc.kind == "email"
        let source = doc.source == "email" ? "an email" : "an uploaded file"
        let raw: JSONValue
        var readBy: String
        var cost = 0.0
        do {
            let first = ModelMix.first(forEmail: isEmail)
            let one = try await readInChunks(redaction.text, guess: guess, source: source, with: first)
            var best = one.value
            readBy = one.answeredBy ?? first.name
            cost += one.usage.map(first.cost) ?? 0
            // Statements go to the stronger model only when their numbers don't add up; the first read's doubts go to
            // "Needs you" instead (Harsh, 2026-11-12). Short emails are cheap to re-read, so a doubt is enough there.
            let problems = isEmail ? ReadingCheck.problems(one.value) : ReadingCheck.numberProblems(one.value)
            if !problems.isEmpty {
                let second = ModelMix.recheck(forEmail: isEmail)
                if let two = try? await readInChunks(redaction.text, guess: guess, source: source, with: second) {
                    cost += two.usage.map(second.cost) ?? 0
                    // The stronger read wins unless it has more problems than the first.
                    let again = isEmail ? ReadingCheck.problems(two.value) : ReadingCheck.numberProblems(two.value)
                    if again.count <= problems.count { best = two.value }
                    let checker = two.answeredBy ?? second.name
                    if checker != readBy { readBy += ", checked by " + checker }
                }
            }
            raw = best
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            return .failed(error.localizedDescription)
        }
        let restored = redaction.restore(raw)

        // 4. Check and save in one undoable batch.
        do {
            let rules = try await db.rows(CategoryRule.self, "select * from category_rules")
            let (summary, batchId) = try await db.batch("Read \(doc.fileName)", source: doc.source) { tx in
                let importer = Importer(tx: tx, people: people, categorizer: Categorizer(rules: rules), documentId: id,
                                        documentPerson: doc.personId, source: doc.source)
                return try await importer.apply(restored)
            }
            let status = summary.notSure > 0 ? "not_sure" : "done"
            let note = Self.summaryLine(summary)
            try await db.execute("""
            update documents set status = $2, status_note = $3, doc_type = coalesce(doc_type, $4), institution = coalesce($5, institution),
                   pages = $6, password_label = $7, batch_id = $8, read_at = now(),
                   period_start = $9::date, period_end = $10::date, read_by = $11, read_cost = $12
            where id = $1
            """, [.int(id), .text(status), .text(note), .text(summary.docType), .opt(summary.institution ?? guess.institution),
                  .int(extracted.pages), .opt(extracted.passwordLabel), .int(batchId),
                  .opt(restored["period_start"]?.string.flatMap(Dates.normalize)), .opt(restored["period_end"]?.string.flatMap(Dates.normalize)),
                  .text(readBy), .double(cost)])
            AppLog.shared.note("read document \(id): \(status)")
            return .done(summary)
        } catch {
            await setStatus(id, "failed", note: error.localizedDescription)
            return .failed(error.localizedDescription)
        }
    }

    static func summaryLine(_ s: ImportSummary) -> String {
        var parts: [String] = []
        if s.transactions > 0 { parts.append("\(s.transactions) transactions") }
        if s.holdings > 0 { parts.append("\(s.holdings) holdings") }
        if s.investmentTransactions > 0 { parts.append("\(s.investmentTransactions) purchases or sales") }
        if s.others > 0 { parts.append("\(s.others) other items") }
        if s.duplicates > 0 { parts.append("\(s.duplicates) already known") }
        if parts.isEmpty { parts.append("Nothing new") }
        if s.notSure > 0 { parts.append("\(s.notSure) to check") }
        return parts.joined(separator: " · ")
    }

    struct ChunkedRead { var value: JSONValue; var usage: TokenUsage?; var answeredBy: String? }

    /// Splits long text by pages so each part fits comfortably, then joins the answers and adds up the tokens.
    func readInChunks(_ text: String, guess: Classifier.Guess, source: String, with choice: ModelChoice, limit: Int = 90_000) async throws -> ChunkedRead {
        let chunks = Self.chunk(text, limit: limit)
        var results: [JSONValue] = []
        var usage: TokenUsage?
        var answeredBy: String?
        func add(_ u: TokenUsage?) { if let u { usage = (usage ?? TokenUsage()) + u } }
        for c in chunks {
            do {
                let r = try await model.read(system: ReadingSchema.system, user: ReadingSchema.userMessage(text: c, guess: guess, source: source),
                                             schema: ReadingSchema.schema, with: choice)
                results.append(Self.emptyToNull(r.value))
                add(r.usage)
                answeredBy = answeredBy ?? r.answeredBy
            } catch ClaudeError.tooLong where limit > 12_000 {
                let part = try await readInChunks(c, guess: guess, source: source, with: choice, limit: limit / 2)
                results.append(part.value)
                add(part.usage)
                answeredBy = answeredBy ?? part.answeredBy
            }
        }
        return ChunkedRead(value: ReadingSchema.expandOtherItems(Self.merge(results)), usage: usage, answeredBy: answeredBy)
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
                        if let i = accounts.firstIndex(where: { $0["ref"] == a["ref"] }), var existing = accounts[i].object {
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
