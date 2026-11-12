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
    /// Each run stays well under Anthropic's limits (100,000 requests or 256 MB per batch); more files make more runs.
    var maxRequests = 2_000
    var maxBytes = 100_000_000
    /// Weekly runs in which Claude reported an error for a file before it is marked failed (instead of waiting again).
    static let maxErrors = 2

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
        do { try await recoverInterrupted() } catch { AppLog.shared.note("weekly reading: couldn't recover: \(Self.brief(error))") }
        do { try await collect(&s) } catch { AppLog.shared.note("weekly reading: couldn't collect answers: \(Self.brief(error))") }
        await deleteFinished()
        do { s.checkedAgain = try await sendRereads(now) } catch { AppLog.shared.note("weekly reading: couldn't send second reads: \(Self.brief(error))") }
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
        } catch { AppLog.shared.note("weekly reading: couldn't send: \(Self.brief(error))") }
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
    private struct RunRow: Decodable { let id: Int; let batchId: String?; let round: Int }

    /// Sends every waiting file (round 1), in as many runs as the limits need. Returns how many files went.
    func sendWaiting() async throws -> Int {
        let ids = try await db.rows(IdRow.self, "select id from documents where status = 'waiting' order by id").map(\.id)
        return try await send(ids, round: 1)
    }

    /// Sends the files whose first read needs the stronger model ("reread") as round 2. A failed send is tried again an
    /// hour later; the files keep their first read meanwhile.
    func sendRereads(_ now: Date) async throws -> Int {
        let ids = try await db.rows(IdRow.self, "select id from documents where status = 'reread' order by id").map(\.id)
        guard !ids.isEmpty else { return 0 }
        if let tried = (try await store.setting("weekly.reread_attempt")).flatMap(Timestamp.parse), now.timeIntervalSince(tried) < 3600 { return 0 }
        do { return try await send(ids, round: 2) } catch {
            try await store.setSetting("weekly.reread_attempt", ISO8601DateFormatter().string(from: now))
            throw error
        }
    }

    /// Opens each file on the Mac again and sends its text, in parts if long, to the round's model: whole files only,
    /// split into runs under the limits.
    func send(_ ids: [Int], round: Int) async throws -> Int {
        var groups: [[(id: Int, requests: [BatchRequest])]] = [[]]
        var count = 0, bytes = 0
        for id in ids {
            guard case .ready(let p) = await reader.prepare(id, marking: nil) else { continue }   // a locked file says so itself
            let choice = round == 1 ? ModelMix.first(forEmail: p.isEmail) : ModelMix.recheck(forEmail: p.isEmail)
            let parts = DocumentReader.chunk(p.redaction.text, limit: DocumentReader.chunkLimit)
            let requests = parts.enumerated().map { i, part in
                BatchRequest(customId: "d\(id)-p\(i)-n\(parts.count)-r\(round)", system: ReadingSchema.system,
                             user: ReadingSchema.userMessage(text: part, guess: p.guess, source: p.source),
                             schema: ReadingSchema.schema, choice: choice)
            }
            let size = requests.map { $0.system.utf8.count + $0.user.utf8.count + 20_000 }.reduce(0, +)   // 20 KB covers the format
            if !(groups.last ?? []).isEmpty && (count + requests.count > maxRequests || bytes + size > maxBytes) {
                groups.append([]); count = 0; bytes = 0
            }
            groups[groups.count - 1].append((id, requests)); count += requests.count; bytes += size
        }
        var sent = 0
        for group in groups where !group.isEmpty { sent += try await sendRun(group, round: round) }
        return sent
    }

    /// One run: recorded and its files marked first, then sent, then Anthropic's id saved, so a crash can't send the same
    /// files twice unseen (recoverInterrupted puts back a run that never got its id).
    func sendRun(_ group: [(id: Int, requests: [BatchRequest])], round: Int) async throws -> Int {
        let run = try await db.insert("reading_runs", ["round": .number(Double(round))])
        // Only files still in the queue: one read meanwhile with "Read this now" stays out of the run.
        try await db.execute("""
        update documents set status = 'batched', status_note = $2, weekly_batch_id = $3
        where id = any(string_to_array($1, ',')::int[]) and status = $4
        """, [.text(group.map { String($0.id) }.joined(separator: ",")),
              .text(round == 1 ? "Being read in this week's run" : "Being read again by the stronger model"), .int(run),
              .text(round == 1 ? "waiting" : "reread")])
        let marked = Set(try await db.rows(IdRow.self, "select id from documents where weekly_batch_id = $1", [.int(run)]).map(\.id))
        let requests = group.filter { marked.contains($0.id) }.flatMap(\.requests)
        guard !requests.isEmpty else {
            try await db.execute("update reading_runs set status = 'failed', ended_at = now() where id = $1", [.int(run)])
            return 0
        }
        do {
            let batchId = try await batches.send(requests)
            try await db.execute("update reading_runs set batch_id = $2, status = 'sent' where id = $1", [.int(run), .text(batchId)])
        } catch {
            try await putBack(run: run, note: nil)   // never made: back in the queue as they were
            try await db.execute("update reading_runs set status = 'failed', ended_at = now() where id = $1", [.int(run)])
            throw error
        }
        AppLog.shared.note("weekly reading: sent \(marked.count) files in round \(round)")
        return marked.count
    }

    /// A run recorded but never given Anthropic's id (the app stopped while sending): its files go back in the queue.
    func recoverInterrupted() async throws {
        for run in try await db.rows(RunRow.self, "select id, batch_id, round from reading_runs where status = 'sending'") {
            try await putBack(run: run.id, note: "Sending was interrupted; it goes in the next run")
            try await db.execute("update reading_runs set status = 'failed', ended_at = now() where id = $1", [.int(run.id)])
        }
    }

    /// Files still out in a run go back in the queue: for a second read if they have a first answer, else waiting.
    func putBack(run: Int, note: String?) async throws {
        try await db.execute("""
        update documents set status = case when first_answer is null then 'waiting' else 'reread' end,
               status_note = coalesce($2, case when first_answer is null then 'Waiting for Sunday''s reading'
                                               else 'Waiting to be read again by the stronger model' end),
               weekly_batch_id = null
        where weekly_batch_id = $1 and status = 'batched'
        """, [.int(run), .opt(note)])
    }

    /// Picks up every finished run and saves its answers, then deletes the run at Anthropic.
    func collect(_ s: inout Summary) async throws {
        for run in try await db.rows(RunRow.self, "select id, batch_id, round from reading_runs where status = 'sent' order by id") {
            guard let batchId = run.batchId else { continue }
            let found: [BatchResult]?
            do { found = try await batches.answers(batchId) } catch {
                if case .http(404, _)? = error.claudeError {
                    // Anthropic no longer has it (its results expired): its files go back in the queue.
                    try await putBack(run: run.id, note: nil)
                    try await db.execute("update reading_runs set status = 'gone', ended_at = now(), deleted_at = now() where id = $1", [.int(run.id)])
                    AppLog.shared.note("weekly reading: run \(run.id) was gone; its files are queued again")
                } else {
                    AppLog.shared.note("weekly reading: run \(run.id) not checked: \(Self.brief(error))")   // try next tick
                }
                continue
            }
            guard let answers = found else { continue }
            // Only files still out in this run: one read meanwhile with "Read this now" is never saved twice.
            let inRun = Set(try await db.rows(IdRow.self, "select id from documents where weekly_batch_id = $1 and status = 'batched'",
                                              [.int(run.id)]).map(\.id))
            var byDoc: [Int: [(part: Int, parts: Int, outcome: BatchResult.Outcome)]] = [:]
            for a in answers {
                guard let k = Self.key(a.customId), k.round == run.round else { continue }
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
            try await putBack(run: run.id, note: nil)   // a file with no answer at all (shouldn't happen) waits again
            try await db.execute("update reading_runs set status = 'done', ended_at = now() where id = $1", [.int(run.id)])
        }
    }

    /// Deletes finished runs at Anthropic once their answers are saved, so the answers aren't kept there for 29 days.
    /// One that can't be deleted now is tried again next time.
    func deleteFinished() async {
        guard let runs = try? await db.rows(RunRow.self, """
        select id, batch_id, round from reading_runs where status = 'done' and deleted_at is null and batch_id is not null
        """) else { return }
        for run in runs {
            guard let batchId = run.batchId else { continue }
            do {
                try await batches.delete(batchId)
            } catch {
                guard case .http(404, _)? = error.claudeError else {
                    AppLog.shared.note("weekly reading: run \(run.id) not deleted yet: \(Self.brief(error))")
                    continue
                }
            }
            try? await db.execute("update reading_runs set deleted_at = now() where id = $1", [.int(run.id)])
        }
    }

    enum Saved { case saved, readAgain, failed, waitingAgain }

    /// One file's answers from a finished run.
    func save(_ id: Int, parts: [(part: Int, parts: Int, outcome: BatchResult.Outcome)], round: Int) async -> Saved {
        guard case .ready(let p) = await reader.prepare(id, marking: nil) else { return .failed }
        let first = ModelMix.first(forEmail: p.isEmail), second = ModelMix.recheck(forEmail: p.isEmail)
        let choice = round == 1 ? first : second
        let sorted = parts.sorted { $0.part < $1.part }
        let n = sorted.first?.parts ?? 0
        // Every part exactly once: a repeated part never stands in for a missing one.
        let everyPart = n > 0 && sorted.count == n && sorted.map(\.part) == Array(0..<n) && sorted.allSatisfy { $0.parts == n }
        var values: [JSONValue] = []
        var answeredBy: String?
        var cost = 0.0
        var problem: String?
        for part in sorted {
            switch part.outcome {
            case .answered(let r):
                values.append(DocumentReader.emptyToNull(r.value))
                cost += ModelMix.cost(of: r, chosen: choice) * Self.priceShare
                if let m = r.answeredBy, !ModelMix.sameModel(m, choice.id) { answeredBy = ModelMix.answering(m, chosen: choice).name }
            case .unusable(_, let attempts):
                cost += ModelMix.cost(attempts, chosen: choice) * Self.priceShare
            case .errored(let message):
                problem = problem ?? message
            case .notRun: break
            }
        }
        let complete = everyPart && values.count == n
        let neverReached = sorted.allSatisfy { if case .notRun = $0.outcome { return true } else { return false } }
        let earlier = (try? await db.scalarDouble("select read_cost from documents where id = $1", [.int(id)])) ?? nil
        let firstAnswer = (try? await db.scalarText("select first_answer::text from documents where id = $1", [.int(id)]) ?? nil)
            .flatMap(JSONValue.parse)
        let who = (answeredBy ?? choice.name) + " (weekly, half price)"
        let total = (earlier ?? 0) + cost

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
            if let problem { return await errored(id, problem, firstAnswer: nil, cost: total) }
            if neverReached { return await waitAgain(id, firstAnswer: nil) }
            // Declined, cut off, not understood or a part missing: the stronger model tries, as it does for a read now.
            await keep(id, firstAnswer: nil, cost: cost)
            return .readAgain
        }

        // Round 2: keep the second read only where the ReReadRule says so, exactly as for a read now.
        if neverReached { return await waitAgain(id, firstAnswer: firstAnswer) }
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
        if let problem { return await errored(id, problem, firstAnswer: nil, cost: total) }
        try? await db.execute("""
        update documents set status = 'failed', status_note = $2, read_cost = $3, weekly_batch_id = null, first_answer = null where id = $1
        """, [.int(id), .text("Couldn't be read in the weekly run. Press Try again to read it now."), .double(total)])
        return .failed
    }

    /// Never reached, so not charged: back in the queue (for the second read if there is a first answer).
    private func waitAgain(_ id: Int, firstAnswer: JSONValue?) async -> Saved {
        try? await db.execute("""
        update documents set status = $2, status_note = $3, weekly_batch_id = null where id = $1
        """, [.int(id), .text(firstAnswer == nil ? "waiting" : "reread"),
              .text(firstAnswer == nil ? "Not reached in this week's run; it goes in the next one, or press Read this now"
                                       : "Waiting to be read again by the stronger model")])
        return .waitingAgain
    }

    /// Claude reported an error for the file: tried once more next week, then marked failed with the error shown.
    private func errored(_ id: Int, _ message: String, firstAnswer: JSONValue?, cost: Double) async -> Saved {
        let errors = ((try? await db.scalarInt("select weekly_errors from documents where id = $1", [.int(id)])) ?? nil ?? 0) + 1
        let failed = errors >= Self.maxErrors
        try? await db.execute("""
        update documents set status = $2, status_note = $3, weekly_errors = $4, read_cost = $5, weekly_batch_id = null where id = $1
        """, [.int(id), .text(failed ? "failed" : "waiting"),
              .text(failed ? "Claude couldn't read it in the weekly run (\(message)). Press Try again to read it now."
                           : "Claude reported a problem (\(message)); it will be tried again in the next run"),
              .int(errors), .double(cost)])
        return failed ? .failed : .waitingAgain
    }

    /// Keeps the first read (if any) and what it cost; the file waits for the stronger model ("reread").
    private func keep(_ id: Int, firstAnswer: JSONValue?, cost: Double) async {
        try? await db.execute("""
        update documents set first_answer = $2::jsonb, read_cost = $3, status = 'reread',
               status_note = 'Waiting to be read again by the stronger model', weekly_batch_id = null where id = $1
        """, [.int(id), .opt(firstAnswer?.encodedString()), .double(cost)])
    }

    /// What the log keeps of an error: its kind and status only, never Anthropic's own wording.
    static func brief(_ error: Error) -> String {
        switch error.claudeError {
        case .http(let code, _)?: return "HTTP \(code)"
        case .busy(let code, _, _)?: return "busy (\(code))"
        case .noKey?: return "no key"
        case .badKey?: return "key refused"
        case .refused?: return "declined"
        case .tooLong?: return "too long"
        case .badOutput?: return "unexpected answer"
        case nil: return String(describing: type(of: error))
        }
    }

    /// "d12-p0-n2-r1": document 12, part 0 of 2, round 1.
    static func key(_ customId: String) -> (doc: Int, part: Int, parts: Int, round: Int)? {
        let bits = customId.split(separator: "-")
        guard bits.count == 4, let d = Int(bits[0].dropFirst()), let p = Int(bits[1].dropFirst()),
              let n = Int(bits[2].dropFirst()), let r = Int(bits[3].dropFirst()) else { return nil }
        return (d, p, n, r)
    }
}
