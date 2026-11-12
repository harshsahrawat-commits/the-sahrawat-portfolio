import Foundation

public enum ReadOutcome: Sendable, Equatable {
    case done(ImportSummary)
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

        // 2. The text goes to Claude as it is (Harsh, 2026-11-12, option A); Redactor.hideBeforeReading would clean it first.
        // The family's names are needed first, so the app can tell whose statement this is.
        let people = (try? await db.rows(Person.self, "select * from people")) ?? []
        guard !people.isEmpty else {
            await setStatus(id, "failed", note: "Add the family's names first, then try again")
            return .failed("Add the family's names first, so the app can tell whose statement this is.")
        }
        let redaction = Redactor.prepare(text, family: people.map { .init(personId: $0.id, name: $0.name) })
        // A file that came by email: the sender's address names the bank more surely than words in the text.
        let sender = try? await db.jsonText("select coalesce(to_json((select m.sender from mail_messages m join documents d on d.mail_message_id = m.id where d.id = $1)), 'null')::text", [.int(id)])
        let guess = Classifier.guess(text: text, fileName: doc.fileName, sender: sender.flatMap(JSONValue.parse)?.string)

        // 3. Claude reads the text (in parts if it is long).
        let raw: JSONValue
        do {
            raw = try await readInChunks(redaction.text, guess: guess, source: doc.source == "email" ? "an email" : "an uploaded file")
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
                   period_start = $9::date, period_end = $10::date
            where id = $1
            """, [.int(id), .text(status), .text(note), .text(summary.docType), .opt(summary.institution ?? guess.institution),
                  .int(extracted.pages), .opt(extracted.passwordLabel), .int(batchId),
                  .opt(restored["period_start"]?.string.flatMap(Dates.normalize)), .opt(restored["period_end"]?.string.flatMap(Dates.normalize))])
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

    /// Splits long text by pages so each part fits comfortably, then joins the answers.
    func readInChunks(_ text: String, guess: Classifier.Guess, source: String, limit: Int = 90_000) async throws -> JSONValue {
        let chunks = Self.chunk(text, limit: limit)
        var results: [JSONValue] = []
        for c in chunks {
            do {
                results.append(Self.emptyToNull(try await model.extract(system: ReadingSchema.system,
                                                                        user: ReadingSchema.userMessage(text: c, guess: guess, source: source),
                                                                        schema: ReadingSchema.schema)))
            } catch ClaudeError.tooLong where limit > 12_000 {
                results.append(try await readInChunks(c, guess: guess, source: source, limit: limit / 2))
            }
        }
        return Self.merge(results)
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
        let lists = ["holdings", "transactions", "investment_transactions", "fixed_deposits", "insurance_policies", "loans", "ppf_accounts", "unsure"]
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
