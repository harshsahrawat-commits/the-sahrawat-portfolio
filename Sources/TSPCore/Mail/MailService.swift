import Foundation

/// A mailbox the app can read from.
protocol MailSource: AnyObject, Sendable {
    func allHeaders(progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> [MailHeader]
    func headers(since: Date, from senders: [String]?) async throws -> [MailHeader]
    func raw(id: String) async throws -> Data
    func close() async
}

final class GmailSource: MailSource, @unchecked Sendable {
    let api: GmailAPI
    init(api: GmailAPI) { self.api = api }

    func ids(query: String?) async throws -> [String] {
        var all: [String] = []
        var token: String?
        repeat {
            let page = try await api.list(query: query, pageToken: token)
            all += page.ids
            token = page.next
        } while token != nil
        return all
    }

    /// Fetches headers about 300 a minute, inside Google's per-user limit.
    /// `strict`: during daily reading a header that can't be fetched fails the run, so the mailbox's last-read time
    /// doesn't move past an email that was never read. The one-time sender scan skips such headers instead.
    func fetchHeaders(_ ids: [String], strict: Bool, progress: (@Sendable (Int, Int) async -> Void)?) async throws -> [MailHeader] {
        var out: [MailHeader] = []
        var done = 0
        for chunk in stride(from: 0, to: ids.count, by: 10).map({ Array(ids[$0..<min($0 + 10, ids.count)]) }) {
            let started = Date()
            let api = self.api
            let results = try await withThrowingTaskGroup(of: MailHeader?.self) { group in
                for id in chunk {
                    group.addTask {
                        if strict { return try await api.header(id: id) }
                        return try? await api.header(id: id)
                    }
                }
                var r: [MailHeader] = []
                for try await h in group { if let h { r.append(h) } }
                return r
            }
            out += results
            done += chunk.count
            await progress?(done, ids.count)
            let elapsed = Date().timeIntervalSince(started)
            if elapsed < 2 { try await Task.sleep(nanoseconds: UInt64((2 - elapsed) * 1_000_000_000)) }
        }
        return out
    }

    func allHeaders(progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> [MailHeader] {
        let all = try await ids(query: nil)
        await progress(0, all.count)
        return try await fetchHeaders(all, strict: false, progress: progress)
    }

    func headers(since: Date, from senders: [String]?) async throws -> [MailHeader] {
        var q = "after:\(Dates.gmail(since.addingTimeInterval(-86400)))"
        if let senders, !senders.isEmpty { q += " from:(" + senders.joined(separator: " OR ") + ")" }
        return try await fetchHeaders(try await ids(query: q), strict: true, progress: nil)
    }

    func raw(id: String) async throws -> Data { try await api.raw(id: id) }
    func close() async {}
}

final class YahooSource: MailSource, @unchecked Sendable {
    let client = IMAPClient()
    let user: String
    let password: String
    var connected = false

    init(user: String, password: String) { self.user = user; self.password = password }

    func ensure() async throws {
        guard !connected else { return }
        try await client.connect()
        try await client.login(user: user, appPassword: password)
        connected = true
    }

    func allHeaders(progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> [MailHeader] {
        try await ensure()
        var out: [MailHeader] = []
        let folders = try await client.folders()
        var uidsByFolder: [(String, [Int])] = []
        for f in folders {
            try await client.examine(f)
            uidsByFolder.append((f, try await client.searchUIDs(since: nil)))
        }
        let total = uidsByFolder.reduce(0) { $0 + $1.1.count }
        var done = 0
        await progress(0, total)
        for (folder, uids) in uidsByFolder {
            try await client.examine(folder)
            for chunk in stride(from: 0, to: uids.count, by: 200).map({ Array(uids[$0..<min($0 + 200, uids.count)]) }) {
                out += try await client.headers(uids: chunk, folder: folder)
                done += chunk.count
                await progress(done, total)
            }
        }
        return out
    }

    func headers(since: Date, from senders: [String]?) async throws -> [MailHeader] {
        try await ensure()
        var out: [MailHeader] = []
        let wanted = senders.map { Set($0.map { $0.lowercased() }) }
        for folder in try await client.folders() {
            try await client.examine(folder)
            let uids = try await client.searchUIDs(since: since.addingTimeInterval(-86400))
            for chunk in stride(from: 0, to: uids.count, by: 200).map({ Array(uids[$0..<min($0 + 200, uids.count)]) }) {
                out += try await client.headers(uids: chunk, folder: folder).filter { wanted == nil || wanted!.contains($0.address) }
            }
        }
        return out
    }

    /// Ids are "folder/UIDVALIDITY/UID" (folder names may themselves contain "/").
    func raw(id: String) async throws -> Data {
        try await ensure()
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, let uid = Int(parts[parts.count - 1]) else { throw MailError.server("bad message id") }
        let validity = parts[parts.count - 2]
        try await client.examine(parts.dropLast(2).joined(separator: "/"))
        guard client.uidValidity == validity else { throw MailError.server("the folder was renumbered; it will be read again") }
        guard let data = try await client.message(uid: uid) else { throw MailError.server("message not found") }
        return data
    }

    func close() async { if connected { await client.logout() } }
}

/// Connects mailboxes, runs the one-time sender scan, and reads new mail from chosen senders each day.
public final class MailService: @unchecked Sendable {
    let db: DB
    let secrets: SecretStore
    let reader: DocumentReader
    public let google: GoogleSignIn
    /// Sample mode only: each mailbox is a folder of made-up emails, so no real mailbox can ever be reached.
    let sampleMail: URL?

    public init(db: DB, secrets: SecretStore, reader: DocumentReader, sampleMail: URL? = nil) {
        self.db = db; self.secrets = secrets; self.reader = reader; self.sampleMail = sampleMail
        google = GoogleSignIn(secrets: secrets)
    }

    static let notInSample = "Real mailboxes can't be added while the sample family is shown. Remove the sample data first."

    // MARK: - Adding mailboxes

    public func addGmail(person: Int, open: @escaping @Sendable (URL) -> Void) async throws -> Int {
        guard sampleMail == nil else { throw DatabaseError.message(Self.notInSample) }
        let (refresh, email) = try await google.signIn(open: open)
        let account = "gmail-" + UUID().uuidString
        try secrets.write(service: SecretService.mail, account: account, value: refresh)
        if let existing = try await db.row(Mailbox.self, "select * from mailboxes where lower(address) = lower($1)", [.text(email)]) {
            if existing.secretAccount != account { try? secrets.delete(service: SecretService.mail, account: existing.secretAccount) }
            try await db.execute("update mailboxes set secret_account = $2, status = case when status = 'reconnect' then 'active' else status end, status_note = null where id = $1",
                                 [.int(existing.id), .text(account)])
            return existing.id
        }
        return try await db.insert("mailboxes", ["person_id": .from(person), "provider": "gmail", "address": .string(email),
                                                 "secret_account": .string(account), "status": "new"])
    }

    /// Checks the Yahoo app password works before keeping it.
    public func addYahoo(person: Int, address: String, appPassword: String) async throws -> Int {
        guard sampleMail == nil else { throw DatabaseError.message(Self.notInSample) }
        let source = YahooSource(user: address, password: appPassword)
        try await source.ensure()
        await source.close()
        let account = "yahoo-" + UUID().uuidString
        try secrets.write(service: SecretService.mail, account: account, value: appPassword)
        return try await db.insert("mailboxes", ["person_id": .from(person), "provider": "yahoo", "address": .string(address.lowercased()),
                                                 "secret_account": .string(account), "status": "new"])
    }

    public func remove(_ mailbox: Mailbox) async throws {
        try? secrets.delete(service: SecretService.mail, account: mailbox.secretAccount)
        try await db.execute("update documents set mailbox_id = null where mailbox_id = $1", [.int(mailbox.id)])
        try await db.execute("delete from mailboxes where id = $1", [.int(mailbox.id)])
    }

    func source(for m: Mailbox) throws -> MailSource {
        if let sampleMail { return SampleMailSource(folder: sampleMail.appendingPathComponent(m.secretAccount, isDirectory: true)) }
        guard let secret = secrets.read(service: SecretService.mail, account: m.secretAccount) else { throw MailError.needsSignIn }
        if m.provider == "gmail" {
            let google = self.google
            let cache = TokenCache()
            return GmailSource(api: GmailAPI(accessTokenProvider: {
                if let t = await cache.valid() { return t }
                let (token, expires) = try await google.accessToken(refreshToken: secret)
                await cache.set(token, expires)
                return token
            }))
        }
        return YahooSource(user: m.address, password: secret)
    }

    actor TokenCache {
        var token: String?; var expires = Date.distantPast
        func valid() -> String? { Date() < expires ? token : nil }
        func set(_ t: String, _ e: Date) { token = t; expires = e }
    }

    func setStatus(_ id: Int, _ status: String, note: String? = nil) async {
        try? await db.execute("update mailboxes set status = $2, status_note = $3 where id = $1", [.int(id), .text(status), .opt(note)])
    }

    // MARK: - One-time sender scan

    static let moneyDomainWords = ["bank", "mutualfund", "mf", "amc", "fund", "securities", "capital", "insurance", "finance", "invest",
                                   "broking", "demat", "cams", "kfin", "nsdl", "cdsl", "sebi", "incometax", "lic", "epfo", "nps",
                                   "wealth", "asset", "trade", "stock", "card", "paytm", "groww", "zerodha", "kotak", "1club", "onepercent"]
    static let moneySubjectWords = ["statement", "nav", "sip", "folio", "demat", "contract note", "transaction", "credited", "debited",
                                    "premium", "policy", "cas", "allot", "redemption", "dividend", "interest", "tds", "form 16",
                                    "e-statement", "account summary", "holding", "portfolio", "units", "purchase", "order", "emi",
                                    "loan", "maturity", "deposit", "ppf", "payment received", "salary", "pension"]

    public static func looksMoney(address: String, subjects: [String]) -> Bool {
        if Classifier.institution(forEmail: address) != nil { return true }
        let domain = address.split(separator: "@").last.map { String($0).lowercased() } ?? ""
        let domainHit = moneyDomainWords.contains { domain.replacingOccurrences(of: "-", with: "").contains($0) }
        let subjectHits = subjects.filter { s in let l = s.lowercased(); return moneySubjectWords.contains { l.contains($0) } }.count
        return domainHit && subjectHits >= 1 || subjectHits >= max(2, subjects.count / 2)
    }

    public func scan(_ mailbox: Mailbox) async throws {
        await setStatus(mailbox.id, "scanning")
        let src = try source(for: mailbox)
        defer { Task { await src.close() } }
        let db = self.db
        let headers: [MailHeader]
        do {
            headers = try await src.allHeaders { done, total in
                try? await db.execute("update mailboxes set scan_done = $2, scan_total = $3 where id = $1", [.int(mailbox.id), .int(done), .int(total)])
            }
        } catch MailError.needsSignIn {
            await setStatus(mailbox.id, "reconnect", note: "Sign in again")
            throw MailError.needsSignIn
        } catch {
            await setStatus(mailbox.id, "error", note: error.localizedDescription)
            throw error
        }
        try await saveSenders(mailbox.id, headers: headers, decisionForNew: { $0 ? "keep" : "skip" })
        try await db.execute("update mailboxes set status = 'choose', scanned_at = now(), last_new_sender_check = now() where id = $1", [.int(mailbox.id)])
    }

    func saveSenders(_ mailboxId: Int, headers: [MailHeader], decisionForNew: (Bool) -> String) async throws {
        var groups: [String: (name: String, count: Int, subjects: [String], first: Date?, last: Date?)] = [:]
        for h in headers where !h.address.isEmpty {
            var g = groups[h.address] ?? (MIME.displayName(h.from), 0, [], nil, nil)
            g.count += 1
            if g.subjects.count < 5 && !g.subjects.contains(h.subject) { g.subjects.append(h.subject) }
            if let d = h.date {
                g.first = min(g.first ?? d, d)
                g.last = max(g.last ?? d, d)
            }
            groups[h.address] = g
        }
        try await db.transaction { tx in
            for (address, g) in groups {
                let money = Self.looksMoney(address: address, subjects: g.subjects)
                let samples = JSONValue.array(g.subjects.map { .string($0) }).encodedString()
                try await tx.execute("""
                insert into mail_senders(mailbox_id, address, display_name, mail_count, samples, looks_money, decision, first_seen, last_seen)
                values ($1, $2, $3, $4, $5::jsonb, $6, $7, $8::date, $9::date)
                on conflict (mailbox_id, address) do update set mail_count = mail_senders.mail_count + excluded.mail_count,
                  last_seen = greatest(mail_senders.last_seen, excluded.last_seen), samples = excluded.samples
                """, [.int(mailboxId), .text(address), .text(g.name), .int(g.count), .text(samples), .bool(money),
                      .text(decisionForNew(money)), .opt(g.first.map(Dates.iso)), .opt(g.last.map(Dates.iso))])
            }
        }
    }

    /// A sender ticked after the mailbox is already being read gets its earlier mail read on the next run too.
    public func setDecision(sender: Int, decision: String) async throws {
        try await db.execute("""
        update mail_senders s set decision = $2,
          backfill_pending = ($2 = 'keep' and s.decision <> 'keep' and exists (select 1 from mailboxes m where m.id = s.mailbox_id and m.last_sync_at is not null))
        where s.id = $1
        """, [.int(sender), .text(decision)])
    }

    public func confirmSenders(_ mailbox: Int) async throws {
        try await db.execute("update mail_senders set decision = 'skip' where mailbox_id = $1 and decision in ('undecided', 'ask')", [.int(mailbox)])
        try await db.execute("update mailboxes set status = 'active' where id = $1", [.int(mailbox)])
    }

    // MARK: - Daily reading

    public struct SyncResult: Sendable {
        public var messages = 0
        public var documents = 0
        public var problems: [String] = []
    }

    static let transactionalWords = ["units", "allot", "purchase", "redemption", "sip", "debited", "credited", "transaction", "order",
                                     "confirmation", "contract note", "nav", "premium", "statement", "maturity", "interest", "dividend", "emi"]
    static let skipWords = ["otp", "one time password", "verification code", "login alert", "password reset", "newsletter", "webinar"]

    public func syncAll(backfillDays: Int) async -> SyncResult {
        var total = SyncResult()
        let boxes = (try? await db.rows(Mailbox.self, "select * from mailboxes where status = 'active' order by id")) ?? []
        for m in boxes {
            do {
                let r = try await sync(m, backfillDays: backfillDays)
                total.messages += r.messages
                total.documents += r.documents
            } catch MailError.needsSignIn {
                await setStatus(m.id, "reconnect", note: "Sign in again")
                total.problems.append("\(m.address) needs to be signed in again.")
            } catch {
                total.problems.append("\(m.address): \(error.localizedDescription)")
            }
        }
        return total
    }

    public func sync(_ m: Mailbox, backfillDays: Int) async throws -> SyncResult {
        var result = SyncResult()
        let src = try source(for: m)
        defer { Task { await src.close() } }
        let kept = try await db.rows(MailSender.self, "select * from mail_senders where mailbox_id = $1 and decision = 'keep'", [.int(m.id)])
        let since = Timestamp.parse(m.lastSyncAt)
            ?? Date().addingTimeInterval(-Double(backfillDays) * 86400)
        let syncStarted = Date()

        if !kept.isEmpty {
            // Gmail searches can be long; ask in groups of 20 senders. Senders ticked after reading began
            // go back as far as a new mailbox does.
            let pending = Set(try await db.rows(MailSender.self, "select * from mail_senders where mailbox_id = $1 and decision = 'keep' and backfill_pending", [.int(m.id)]).map(\.address))
            let backfillSince = Date().addingTimeInterval(-Double(backfillDays) * 86400)
            var headers: [MailHeader] = []
            for (groupSince, senders) in [(since, kept.filter { !pending.contains($0.address) }), (min(since, backfillSince), kept.filter { pending.contains($0.address) })] where !senders.isEmpty {
                for group in stride(from: 0, to: senders.count, by: 20).map({ Array(senders[$0..<min($0 + 20, senders.count)]) }) {
                    headers += try await src.headers(since: groupSince, from: group.map(\.address))
                }
            }
            let keptSet = Set(kept.map(\.address))
            for h in headers where keptSet.contains(h.address) {
                if try await process(h, mailbox: m, source: src, result: &result) { result.messages += 1 }
            }
        }

        // About once a week, look for new money-looking senders to ask about.
        let lastCheck = Timestamp.parse(m.lastNewSenderCheck) ?? .distantPast
        if Date().timeIntervalSince(lastCheck) > 6.5 * 86400 {
            let recent = try await src.headers(since: max(lastCheck, Date().addingTimeInterval(-30 * 86400)), from: nil)
            let known = Set(try await db.rows(MailSender.self, "select * from mail_senders where mailbox_id = $1", [.int(m.id)]).map(\.address))
            let fresh = recent.filter { !known.contains($0.address) }
            try await saveSenders(m.id, headers: fresh, decisionForNew: { $0 ? "ask" : "skip" })
            try await db.execute("update mailboxes set last_new_sender_check = now() where id = $1", [.int(m.id)])
        }
        try await db.execute("update mail_senders set backfill_pending = false where mailbox_id = $1 and backfill_pending", [.int(m.id)])
        try await db.execute("update mailboxes set last_sync_at = $2::timestamptz, status_note = null where id = $1",
                             [.int(m.id), .text(ISO8601DateFormatter().string(from: syncStarted))])
        return result
    }

    /// Saves one email's attachments and (if it describes a transaction) its text, then reads them.
    func process(_ h: MailHeader, mailbox m: Mailbox, source src: MailSource, result: inout SyncResult) async throws -> Bool {
        let existing = try await db.scalarText("select coalesce(processed_at::text, '') from mail_messages where mailbox_id = $1 and provider_id = $2",
                                               [.int(m.id), .text(h.id)])
        if let existing, !existing.isEmpty { return false }
        // An insert can't sit inside a scalar select, so it runs in a WITH and its id is read back.
        let messageId = Int(try await db.jsonText("""
        with ins as (
          insert into mail_messages(mailbox_id, provider_id, sender, subject, sent_at) values ($1, $2, $3, $4, $5::timestamptz)
          on conflict (mailbox_id, provider_id) do update set subject = excluded.subject returning id)
        select to_json((select id from ins))::text
        """, [.int(m.id), .text(h.id), .text(h.address), .text(h.subject), .opt(h.date.map { ISO8601DateFormatter().string(from: $0) })])
            .trimmingCharacters(in: .whitespacesAndNewlines))

        let raw = try await src.raw(id: h.id)
        let mail = MIME.parse(raw)
        let lowerSubject = mail.subject.lowercased()
        var notes: [String] = []
        if Self.skipWords.contains(where: lowerSubject.contains) {
            notes.append("skipped")
        } else {
            let wanted = mail.attachments.filter { ["pdf", "csv", "xlsx", "html", "htm", "txt"].contains(($0.fileName as NSString).pathExtension.lowercased()) || $0.mimeType == "application/pdf" }
            for a in wanted {
                var name = a.fileName
                if (name as NSString).pathExtension.isEmpty && a.mimeType == "application/pdf" { name += ".pdf" }
                let added = try await reader.add(data: a.data, fileName: name, source: "email", mailboxId: m.id, messageId: messageId, personId: m.personId)
                if added.isNew {
                    _ = await reader.read(added.id)
                    result.documents += 1
                }
                notes.append(name)
            }
            let body = (mail.subject + "\n" + mail.text).lowercased()
            if Self.transactionalWords.contains(where: body.contains) && mail.text.count > 40 {
                let content = "From: \(mail.from)\nSubject: \(mail.subject)\nDate: \(mail.date.map { Dates.iso($0) } ?? "")\n\n\(mail.text)"
                let added = try await reader.add(data: Data(content.utf8), fileName: "Email - \(String(mail.subject.prefix(60))).txt",
                                                 source: "email", mailboxId: m.id, messageId: messageId, personId: m.personId)
                if added.isNew {
                    try await db.execute("update documents set kind = 'email' where id = $1", [.int(added.id)])
                    _ = await reader.read(added.id)
                    result.documents += 1
                }
                notes.append("email text")
            }
        }
        try await db.execute("update mail_messages set processed_at = now(), result = $3 where mailbox_id = $1 and provider_id = $2",
                             [.int(m.id), .text(h.id), .text(notes.joined(separator: ", "))])
        return true
    }
}

public enum Timestamp {
    /// Parses PostgreSQL timestamps such as "2026-11-11T15:30:00.123456+05:30".
    public static func parse(_ s: String?) -> Date? {
        guard var s else { return nil }
        s = s.replacingOccurrences(of: " ", with: "T")
        s = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        if s.range(of: #"[+-]\d{2}$"#, options: .regularExpression) != nil { s += ":00" }
        return ISO8601DateFormatter().date(from: s)
    }
}
