import Foundation

/// The weekly reading (Harsh, 2026-11-13): "whenever I'm uploading new or updating my financial documents ... we
/// schedule that for, let's say, every week. For that specifically, we use the batch API. This includes the first time
/// we onload". Uploaded files wait, opened and checked on the Mac; every Sunday at 7 PM (or the next time the app is
/// open, if it wasn't) they go to Claude's batch service together at half price. The model mix is the same as a read
/// now: the first model reads; files whose numbers don't add up go straight into a second, half-price run for the
/// stronger model, decided by the same ReReadRule. Emails are not read here: they keep being read daily, at once.
public final class WeeklyReader: @unchecked Sendable {
    let db: DB
    let store: Store
    let reader: DocumentReader
    let batches: BatchReading
    private let lock = NSLock()
    private var running = false

    /// Sunday (1 in the Gregorian calendar), 7 PM, the Mac's own time.
    public static let weekday = 1, hour = 19
    /// The batch service's price, against a read now.
    public static let priceShare = 0.5

    init(db: DB, store: Store, reader: DocumentReader, batches: BatchReading) {
        self.db = db; self.store = store; self.reader = reader; self.batches = batches
    }

    public struct Summary: Sendable, Equatable {
        public var sent = 0, saved = 0, checkedAgain = 0, failed = 0, waitingAgain = 0
        public var isEmpty: Bool { self == Summary() }
    }

    /// The latest Sunday 7 PM at or before `now`.
    public static func lastSlot(before now: Date, calendar: Calendar = .current) -> Date {
        var c = DateComponents(); c.weekday = weekday; c.hour = hour; c.minute = 0; c.second = 0
        return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime, direction: .backward) ?? now
    }

    /// The next Sunday 7 PM after `now`, for the screen.
    public static func nextSlot(after now: Date, calendar: Calendar = .current) -> Date {
        var c = DateComponents(); c.weekday = weekday; c.hour = hour; c.minute = 0; c.second = 0
        return calendar.nextDate(after: now, matching: c, matchingPolicy: .nextTime) ?? now
    }

    /// Collects finished runs, sends files that need a second read, then sends the waiting files if a Sunday evening
    /// has passed since the last time. Only one tick runs at a time, so no answer is ever saved twice.
    public func tick(now: Date = Date(), calendar: Calendar = .current) async -> Summary {
        guard lock.withLock({ if running { return false }; running = true; return true }) else { return Summary() }
        defer { lock.withLock { running = false } }
        var s = Summary()
        do { try await collect(&s) } catch { AppLog.shared.note("weekly reading: couldn't collect answers: \(error.localizedDescription)") }
        do { s.checkedAgain = try await sendRereads(now) } catch { AppLog.shared.note("weekly reading: couldn't send second reads: \(error.localizedDescription)") }
        do {
            if try await isDue(now, calendar: calendar) {
                do {
                    s.sent = try await sendWaiting()
                    try await store.setSetting("weekly.last_run", ISO8601DateFormatter().string(from: now))
                } catch {
                    // No key, no network: try again in an hour, not every ten minutes (each try reopens every file).
                    try await store.setSetting("weekly.last_attempt", ISO8601DateFormatter().string(from: now))
                    throw error
                }
            }
        } catch { AppLog.shared.note("weekly reading: couldn't send: \(error.localizedDescription)") }
        return s
    }

    /// Due when a Sunday 7 PM has passed since the files were last sent. The very first time, the clock starts now, so
    /// the first run is the coming Sunday evening.
    func isDue(_ now: Date, calendar: Calendar) async throws -> Bool {
        guard let last = (try await store.setting("weekly.last_run")).flatMap(Timestamp.parse) else {
            try await store.setSetting("weekly.last_run", ISO8601DateFormatter().string(from: now))
            return false
        }
        if let tried = (try await store.setting("weekly.last_attempt")).flatMap(Timestamp.parse), tried > last,
           now.timeIntervalSince(tried) < 3600 { return false }
        return Self.lastSlot(before: now, calendar: calendar) > last
    }

    private struct IdRow: Decodable { let id: Int }
    private struct RunRow: Decodable { let id: Int; let batchId: String; let round: Int }

    /// Sends every waiting file as one run (round 1). Returns how many files went.
    func sendWaiting() async throws -> Int {
        let ids = try await db.rows(IdRow.self, "select id from documents where status = 'waiting' order by id").map(\.id)
        return try await send(ids, round: 1)
    }

    /// Sends the files whose first read needs the stronger model ("reread") as one run (round 2). A failed send is tried
    /// again an hour later; the files keep their first read meanwhile.
    func sendRereads(_ now: Date) async throws -> Int {
        let ids = try await db.rows(IdRow.self, "select id from documents where status = 'reread' order by id").map(\.id)
        guard !ids.isEmpty else { return 0 }
        if let tried = (try await store.setting("weekly.reread_attempt")).flatMap(Timestamp.parse), now.timeIntervalSince(tried) < 3600 { return 0 }
        do { return try await send(ids, round: 2) } catch {
            try await store.setSetting("weekly.reread_attempt", ISO8601DateFormatter().string(from: now))
            throw error
        }
    }

    /// Opens each file on the Mac again and sends its text, in parts if long, to the round's model.
    func send(_ ids: [Int], round: Int) async throws -> Int {
        var requests: [BatchRequest] = []
        var sent: [Int] = []
        for id in ids {
            guard case .ready(let p) = await reader.prepare(id, marking: nil) else { continue }   // a locked file says so itself
            let choice = round == 1 ? ModelMix.first(forEmail: p.isEmail) : ModelMix.recheck(forEmail: p.isEmail)
            let parts = DocumentReader.chunk(p.redaction.text, limit: DocumentReader.chunkLimit)
            for (i, part) in parts.enumerated() {
                requests.append(BatchRequest(customId: "d\(id)-p\(i)-n\(parts.count)-r\(round)", system: ReadingSchema.system,
                                             user: ReadingSchema.userMessage(text: part, guess: p.guess, source: p.source),
                                             schema: ReadingSchema.schema, choice: choice))
            }
            sent.append(id)
        }
        guard !requests.isEmpty else { return 0 }
        let batchId = try await batches.send(requests)
        let run = try await db.insert("reading_runs", ["batch_id": .string(batchId), "round": .number(Double(round))])
        // Only files still in the queue: one read meanwhile with "Read this now" is left alone (its answer is skipped).
        try await db.execute("""
        update documents set status = 'batched', status_note = $2, weekly_batch_id = $3
        where id = any(string_to_array($1, ',')::int[]) and status = $4
        """, [.text(sent.map(String.init).joined(separator: ",")),
              .text(round == 1 ? "Being read in this week's run" : "Being read again by the stronger model"), .int(run),
              .text(round == 1 ? "waiting" : "reread")])
        AppLog.shared.note("weekly reading: sent \(sent.count) files in round \(round)")
        return sent.count
    }

    /// Picks up every finished run and saves its answers. Files that need a second read move to "reread".
    func collect(_ s: inout Summary) async throws {
        for run in try await db.rows(RunRow.self, "select id, batch_id, round from reading_runs where status = 'sent' order by id") {
            let found: [BatchResult]?
            do { found = try await batches.answers(run.batchId) } catch {
                if case .http(let code, _)? = error.claudeError, (400..<500).contains(code) {
                    try await retire(run.id)   // gone at Anthropic (e.g. its results expired): its files go back in the queue
                } else {
                    AppLog.shared.note("weekly reading: run \(run.id) not checked: \(error.localizedDescription)")   // busy: next tick
                }
                continue
            }
            guard let answers = found else { continue }
            // Only files still out in this run: one read meanwhile with "Read this now" is never saved twice.
            let inRun = Set(try await db.rows(IdRow.self, "select id from documents where weekly_batch_id = $1 and status = 'batched'",
                                              [.int(run.id)]).map(\.id))
            var byDoc: [Int: [(part: Int, parts: Int, outcome: BatchResult.Outcome)]] = [:]
            for a in answers {
                guard let k = Self.key(a.customId) else { continue }
                byDoc[k.doc, default: []].append((k.part, k.parts, a.outcome))
            }
            for (id, parts) in byDoc.sorted(by: { $0.key < $1.key }) where inRun.contains(id) {
                switch await save(id, parts: parts, round: run.round) {
                case .saved: s.saved += 1
                case .readAgain: break
                case .failed: s.failed += 1
                case .waitingAgain: s.waitingAgain += 1
                }
            }
            // A file of this run with no answer at all (shouldn't happen) waits for the next run.
            try await db.execute("""
            update documents set status = 'waiting', status_note = 'Waiting for Sunday''s reading', weekly_batch_id = null
            where weekly_batch_id = $1 and status = 'batched' and not (id = any(string_to_array($2, ',')::int[]))
            """, [.int(run.id), .text(byDoc.keys.map(String.init).joined(separator: ","))])
            try await db.execute("update reading_runs set status = 'done', ended_at = now() where id = $1", [.int(run.id)])
        }
    }

    /// A run Anthropic no longer has: its files go back in the queue, a second read keeping its first answer.
    func retire(_ runId: Int) async throws {
        try await db.execute("""
        update documents set status = case when first_answer is null then 'waiting' else 'reread' end,
               status_note = case when first_answer is null then 'Waiting for Sunday''s reading' else 'Waiting to be read again by the stronger model' end,
               weekly_batch_id = null
        where weekly_batch_id = $1 and status = 'batched'
        """, [.int(runId)])
        try await db.execute("update reading_runs set status = 'gone', ended_at = now() where id = $1", [.int(runId)])
        AppLog.shared.note("weekly reading: run \(runId) was gone; its files are queued again")
    }

    enum Saved { case saved, readAgain, failed, waitingAgain }

    /// One file's answers from a finished run.
    func save(_ id: Int, parts: [(part: Int, parts: Int, outcome: BatchResult.Outcome)], round: Int) async -> Saved {
        guard case .ready(let p) = await reader.prepare(id, marking: nil) else { return .failed }
        let first = ModelMix.first(forEmail: p.isEmail), second = ModelMix.recheck(forEmail: p.isEmail)
        let choice = round == 1 ? first : second
        let sorted = parts.sorted { $0.part < $1.part }
        var values: [JSONValue] = []
        var answeredBy: String?
        var cost = 0.0
        for part in sorted {
            switch part.outcome {
            case .answered(let r):
                values.append(DocumentReader.emptyToNull(r.value))
                cost += ModelMix.cost(of: r, chosen: choice) * Self.priceShare
                if let m = r.answeredBy, !ModelMix.sameModel(m, choice.id) { answeredBy = ModelMix.answering(m, chosen: choice).name }
            case .unusable(_, let attempts):
                cost += ModelMix.cost(attempts, chosen: choice) * Self.priceShare
            case .notRun: break
            }
        }
        let complete = values.count == (sorted.first?.parts ?? -1) && values.count == sorted.count
        let earlier = (try? await db.scalarDouble("select read_cost from documents where id = $1", [.int(id)])) ?? nil
        let firstAnswer = (try? await db.scalarText("select first_answer::text from documents where id = $1", [.int(id)]) ?? nil)
            .flatMap(JSONValue.parse)
        let who = (answeredBy ?? choice.name) + " (weekly, half price)"

        if round == 1 {
            if complete {
                let value = ReadingSchema.expandOtherItems(DocumentReader.merge(values))
                if ReReadRule.reasons(value, email: p.isEmail).isEmpty {
                    _ = await reader.finish(p, raw: value, readBy: who, cost: cost)
                    return .saved
                }
                await keep(id, firstAnswer: value, cost: cost)
                return .readAgain
            }
            if sorted.allSatisfy({ if case .notRun = $0.outcome { return true } else { return false } }) {
                // Never read, so not charged: it simply goes in the next run.
                try? await db.execute("""
                update documents set status = 'waiting', status_note = $2, weekly_batch_id = null where id = $1
                """, [.int(id), .text("Not reached in this week's run; it goes in the next one, or press Read this now")])
                return .waitingAgain
            }
            // Declined, cut off or not understood: the stronger model tries, as it does for a read now.
            await keep(id, firstAnswer: nil, cost: cost)
            return .readAgain
        }

        // Round 2: keep the second read only where the ReReadRule says so, exactly as for a read now.
        let total = (earlier ?? 0) + cost
        if sorted.allSatisfy({ if case .notRun = $0.outcome { return true } else { return false } }) {
            // Never read, so not charged: back in the queue for the second read (or the first, if there was none).
            try? await db.execute("""
            update documents set status = $2, status_note = $3, weekly_batch_id = null where id = $1
            """, [.int(id), .text(firstAnswer == nil ? "waiting" : "reread"),
                  .text(firstAnswer == nil ? "Not reached in this week's run; it goes in the next one, or press Read this now"
                                           : "Waiting to be read again by the stronger model")])
            return .waitingAgain
        }
        if complete {
            let value = ReadingSchema.expandOtherItems(DocumentReader.merge(values))
            let best = firstAnswer.map { ReReadRule.keepSecond(first: $0, second: value, email: p.isEmail) ? value : $0 } ?? value
            let readBy = firstAnswer == nil ? who + " (\(first.name) couldn't read it)" : "\(first.name), checked by \(who)"
            _ = await reader.finish(p, raw: best, readBy: readBy, cost: total)
            return .saved
        }
        if let firstAnswer {
            _ = await reader.finish(p, raw: firstAnswer, readBy: "\(first.name) (weekly, half price), \(second.name) couldn't check it", cost: total)
            return .saved
        }
        try? await db.execute("""
        update documents set status = 'failed', status_note = $2, read_cost = $3, weekly_batch_id = null, first_answer = null where id = $1
        """, [.int(id), .text("Couldn't be read in the weekly run. Press Read again to read it now."), .double(total)])
        return .failed
    }

    /// Keeps the first read (if any) and what it cost; the file waits for the stronger model ("reread").
    private func keep(_ id: Int, firstAnswer: JSONValue?, cost: Double) async {
        try? await db.execute("""
        update documents set first_answer = $2::jsonb, read_cost = $3, status = 'reread',
               status_note = 'Waiting to be read again by the stronger model', weekly_batch_id = null where id = $1
        """, [.int(id), .opt(firstAnswer?.encodedString()), .double(cost)])
    }

    /// "d12-p0-n2-r1": document 12, part 0 of 2, round 1.
    static func key(_ customId: String) -> (doc: Int, part: Int, parts: Int, round: Int)? {
        let bits = customId.split(separator: "-")
        guard bits.count == 4, let d = Int(bits[0].dropFirst()), let p = Int(bits[1].dropFirst()),
              let n = Int(bits[2].dropFirst()), let r = Int(bits[3].dropFirst()) else { return nil }
        return (d, p, n, r)
    }
}
