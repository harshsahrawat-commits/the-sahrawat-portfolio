import Foundation
import PostgresNIO

public enum MemoryKind: String, Codable, CaseIterable, Sendable { case decision, preference, plan, fact }
public enum MemoryAuthor: String, Codable, Sendable { case agent, you }

/// What a note may point at. Holdings, accounts and properties are checked when saving; goals have no table yet.
public struct NoteLink: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case holding, account, property, goal }
    public var kind: Kind, id: Int
    public init(_ kind: Kind, _ id: Int) { self.kind = kind; self.id = id }
}

/// What a note says besides its sentence: why, why not, what it points at and when to look at it again.
/// In `change`, a nil keeps the old value.
public struct NoteDetails: Sendable {
    public var why: String?, whyNot: String?, link: NoteLink?, lookAgainOn: String?
    public init(why: String? = nil, whyNot: String? = nil, link: NoteLink? = nil, lookAgainOn: String? = nil) {
        self.why = why; self.whyNot = whyNot; self.link = link; self.lookAgainOn = lookAgainOn
    }
}

/// One version of a note: true from `validFrom` up to the day before `validUntil` (nil: still true).
/// `personId` nil means the whole household.
public struct MemoryNote: Codable, Hashable, Sendable {
    public var noteId: Int, personId: Int?, kind: MemoryKind, body: String, why: String?, whyNot: String?
    public var linkKind: NoteLink.Kind?, linkId: Int?, lookAgainOn: String?, source: String, changedBy: MemoryAuthor
    public var validFrom: String, validUntil: String?
    public var link: NoteLink? { linkKind.flatMap { kind in linkId.map { NoteLink(kind, $0) } } }
}

/// One logged edit. `before` and `after` hold the version(s) it touched.
public struct MemoryEdit: Codable, Equatable, Sendable {
    public var id: Int, noteId: Int, at: String, who: MemoryAuthor?, action: String, before: JSONValue?, after: JSONValue?
}

public struct MemoryHistory: Equatable, Sendable { public var versions: [MemoryNote], edits: [MemoryEdit] }

/// A version that started or ended (stopped being true) on `day`.
public struct MemoryChange: Codable, Hashable, Sendable { public var what: String, day: String, version: MemoryNote }  // what: started, ended

public enum RememberResult: Equatable, Sendable {
    case saved(Int)
    /// Not saved: the agent offered wording Harsh had changed away from or corrected on this note.
    case matchesWordingYouChanged(Int)
}

/// Errors never carry a note's text.
public enum MemoryError: Error, LocalizedError, Equatable {
    case empty, tooLong, holdsAmount, badDay, badSource, notFound, notTrueThatDay, useForget, youChangedThis, linkNotFound, unreadableForgottenList
    case couldNotCheck, beingRestored, holdsSecret, changedMeanwhile
    case database(String?)
    public var errorDescription: String? {
        switch self {
        case .empty: return "A note needs some words."
        case .tooLong: return "A note can be at most 400 characters."
        case .holdsAmount: return "Notes can't hold money amounts. The amounts stay in your records."
        case .badDay: return "That date isn't a day like 2026-11-14."
        case .badSource: return "Where a note came from must be chat, page, daily, document or email, with an optional number."
        case .notFound: return "That note isn't there."
        case .notTrueThatDay: return "That note isn't true on that day."
        case .youChangedThis: return "Harsh changed this wording, so the agent can't put it back or replace his version."
        case .useForget: return "That note started on that day, so ending it would leave nothing. Forget it instead."
        case .linkNotFound: return "The item this note points at isn't there."
        case .holdsSecret: return "Notes can't hold passwords, PINs, one-time codes or keys."
        case .beingRestored: return "Memory is being restored. Try again in a moment."
        case .couldNotCheck: return "The note couldn't be checked for money amounts just now, so it wasn't saved. Try again in a moment."
        case .changedMeanwhile: return "This note was changed, ended or removed while the box was open, so your edit wasn't saved. Close the box and open the note again to see it as it is now."
        case .unreadableForgottenList: return "The list of forgotten notes couldn't be read."
        case .database(let code): return "The note couldn't be saved or read" + (code.map { " (database code \($0))." } ?? ".")
        }
    }
}

/// The agent's long-term memory, kept in the app's own PostgreSQL. Nothing is overwritten: a change closes the old
/// version and opens a new one, a correction keeps the old wording in the edit list, and every edit is logged.
/// `forget` is the one real delete. Every read and write takes the day it applies to ("YYYY-MM-DD", today in India
/// by default). No note's text goes into any log line or error.
public final class MemoryStore: @unchecked Sendable {
    let db: DB
    let paths: AppPaths
    private static let fileLock = NSLock()

    public init(db: DB, paths: AppPaths) { self.db = db; self.paths = paths }

    private let closedLock = NSLock()
    private var isClosed = false

    /// Closes the store for good when a restore begins. From then on every read and write is refused, so nothing that
    /// still holds it can read the restored database before the notes forgotten since that backup are deleted again.
    func close() { closedLock.withLock { isClosed = true } }
    private var closed: Bool { closedLock.withLock { isClosed } }

    public static let maxLength = 400

    /// The columns every read returns, already named as MemoryNote's fields, so a long list decodes without renaming
    /// every key of every note.
    static let noteColumns = """
    v.note_id as "noteId", v.person_id as "personId", v.kind, v.body, v.why, v.why_not as "whyNot", v.link_kind as "linkKind",
    v.link_id as "linkId", v.look_again_on as "lookAgainOn", v.source, v.changed_by as "changedBy",
    lower(v.valid_during) as "validFrom", upper(v.valid_during) as "validUntil"
    """
    /// The same version as JSON, as the edit list keeps it.
    static let noteJSON = """
    ((to_jsonb(v) - 'search' - 'id' - 'created_at' - 'valid_during') || jsonb_build_object('valid_from', lower(v.valid_during), 'valid_until', upper(v.valid_during)))
    """
    /// Lowercase with all spacing removed, so wording is compared ignoring case and spacing.
    static func plain(_ sql: String) -> String { "regexp_replace(lower(\(sql)), '\\s+', '', 'g')" }

    // MARK: - Writing

    public func remember(person: Int?, kind: MemoryKind, body: String, details: NoteDetails = .init(), source: String,
                         by: MemoryAuthor, on day: String? = nil) async throws -> RememberResult {
        let body = try Self.checked(body), day = try Self.checkedDay(day), source = try Self.checkedSource(source)
        return try await guarded {
            let d = try await self.checked(details)
            if by == .agent, let id = try await self.wordingYouChanged(body) { return .matchesWordingYouChanged(id) }
            let id = try await self.db.jsonText("""
                with v as (insert into memory_notes (note_id, created_at, valid_during, person_id, kind, body, why, why_not, link_kind, link_id,
                                                     look_again_on, source, changed_by)
                           values (nextval('memory_note_ids'), clock_timestamp(), daterange($1::date, null), $2::int, $3, $4, $5::text, $6::text,
                                   $7::text, $8::bigint, $9::date, $10, $11) returning *)
                insert into memory_edits (note_id, who, action, after) select v.note_id, $11, 'remember', \(Self.noteJSON) from v
                returning note_id::text
                """, [.text(day), .opt(person), .text(kind.rawValue), .text(body)] + Self.args(d) + [.text(source), .text(by.rawValue)])
            guard let n = Int(id) else { throw MemoryError.database(nil) }
            return .saved(n)
        }
    }

    /// From `day` on, the note says `newBody`: the version true that day is closed and a new one opens. If that
    /// version started the same day, it is replaced in place instead (a range of no days isn't allowed). The agent
    /// can't put back wording Harsh changed away from or corrected, nor replace a version he wrote or corrected that same day.
    /// `expected`, when given, is the version the caller last saw (the memory page's edit box): if the version true that
    /// day is not exactly it, because it changed, ended or went meanwhile, nothing is written. Checked under the note's lock.
    public func change(_ noteId: Int, to newBody: String, kind: MemoryKind? = nil, details: NoteDetails = .init(), source: String,
                       by: MemoryAuthor, on day: String? = nil, expected: MemoryNote? = nil) async throws {
        let body = try Self.checked(newBody), day = try Self.checkedDay(day), source = try Self.checkedSource(source)
        try await guarded {
            let d = try await self.checked(details)
            if by == .agent, try await self.wordingYouChanged(body) != nil { throw MemoryError.youChangedThis }
            try await self.db.transaction { tx in
                try await Self.lock(noteId, tx, expected: expected)
                let found = try await tx.jsonText("select (select \(Self.noteJSON)::text from memory_notes v where v.note_id = $1 and v.valid_during @> $2::date)",
                                                  [.int(noteId), .text(day)])
                if found == "null", expected != nil { throw MemoryError.changedMeanwhile }
                guard found != "null", let old = try? DB.decoder.decode(MemoryNote.self, from: Data(found.utf8)) else {
                    throw MemoryError.notTrueThatDay
                }
                if let expected, old != expected { throw MemoryError.changedMeanwhile }
                if by == .agent && old.validFrom == day {
                    // A version Harsh wrote, or corrected, is his: the agent can't replace it in place.
                    let corrected = try await tx.scalarInt(
                        "select count(*) from memory_edits where note_id = $1 and who = 'you' and action = 'correct' and after->>'valid_from' = $2",
                        [.int(noteId), .text(day)]) ?? 0
                    if old.changedBy == .you || corrected > 0 { throw MemoryError.youChangedThis }
                }
                let args: [SQLValue] = [.int(noteId), .text(day), .text(body), .opt(kind?.rawValue)] + Self.args(d) + [.text(source), .text(by.rawValue)]
                if old.validFrom == day {
                    try await tx.execute("""
                        update memory_notes set body = $3, kind = coalesce($4::text, kind), why = coalesce($5::text, why), why_not = coalesce($6::text, why_not),
                          link_kind = coalesce($7::text, link_kind), link_id = coalesce($8::bigint, link_id), look_again_on = coalesce($9::date, look_again_on),
                          source = $10, changed_by = $11
                        where note_id = $1 and valid_during @> $2::date
                        """, args)
                } else {
                    try await tx.execute("update memory_notes set valid_during = daterange(lower(valid_during), $2::date) where note_id = $1 and valid_during @> $2::date",
                                         [.int(noteId), .text(day)])
                    try await tx.execute("""
                        insert into memory_notes (note_id, created_at, valid_during, person_id, kind, body, why, why_not, link_kind, link_id, look_again_on, source, changed_by)
                        select note_id, created_at, daterange($2::date, $12::date), person_id, coalesce($4::text, kind), $3, coalesce($5::text, why),
                          coalesce($6::text, why_not), coalesce($7::text, link_kind), coalesce($8::bigint, link_id), coalesce($9::date, look_again_on), $10, $11
                        from memory_notes where note_id = $1 and upper(valid_during) = $2::date
                        """, args + [.opt(old.validUntil)])
                }
                try await tx.execute("""
                    insert into memory_edits (note_id, who, action, before, after)
                    select $1, $3, 'change', $4::jsonb, \(Self.noteJSON) from memory_notes v where v.note_id = $1 and v.valid_during @> $2::date
                    """, [.int(noteId), .text(day), .text(by.rawValue), .text(found)])
            }
        }
    }

    /// The note stops being true from `day`: the version true that day is closed, and any version starting on or
    /// after it is removed. A note can't be ended on the day it was first made: that would leave nothing, so it is forgotten instead.
    public func end(_ noteId: Int, on day: String? = nil, by: MemoryAuthor) async throws {
        let day = try Self.checkedDay(day)
        try await guarded {
            try await self.db.transaction { tx in
                try await Self.lock(noteId, tx)
                let before = try await tx.jsonText("""
                    select coalesce(jsonb_agg(\(Self.noteJSON) order by lower(v.valid_during)), '[]')::text from memory_notes v
                    where v.note_id = $1 and (upper_inf(v.valid_during) or upper(v.valid_during) > $2::date)
                    """, [.int(noteId), .text(day)])
                guard before != "[]" else { throw MemoryError.notTrueThatDay }
                let earlier = try await tx.scalarInt("select count(*) from memory_notes where note_id = $1 and lower(valid_during) < $2::date",
                                                     [.int(noteId), .text(day)])
                guard (earlier ?? 0) > 0 else { throw MemoryError.useForget }
                if by == .agent {
                    // Ending from a day removes every version that starts on or after it. The agent can't remove a wording
                    // Harsh wrote or corrected, just as it can't replace one the same day in change().
                    let his = try await tx.scalarInt("""
                        select count(*) from memory_notes v where v.note_id = $1 and lower(v.valid_during) >= $2::date
                          and (v.changed_by = 'you' or exists (select 1 from memory_edits e where e.note_id = v.note_id and e.who = 'you'
                                 and e.action = 'correct' and e.after->>'valid_from' = lower(v.valid_during)::text))
                        """, [.int(noteId), .text(day)]) ?? 0
                    if his > 0 { throw MemoryError.youChangedThis }
                }
                try await tx.execute("delete from memory_notes where note_id = $1 and lower(valid_during) >= $2::date", [.int(noteId), .text(day)])
                try await tx.execute("update memory_notes set valid_during = daterange(lower(valid_during), $2::date) where note_id = $1 and valid_during @> $2::date",
                                     [.int(noteId), .text(day)])
                try await tx.execute("""
                    insert into memory_edits (note_id, who, action, before, after)
                    select $1, $3, 'end', $4::jsonb, coalesce(jsonb_agg(\(Self.noteJSON)), '[]')
                    from memory_notes v where v.note_id = $1 and upper(v.valid_during) = $2::date
                    """, [.int(noteId), .text(day), .text(by.rawValue), .text(before)])
            }
        }
    }

    /// Harsh fixing a mistake on the page: the wording of the version true on `day` (or else the latest one) is
    /// replaced in place, with no new version. The edit list keeps the old wording.
    /// `expected` works as in `change`: the version to be corrected must be exactly the one the caller last saw.
    public func correct(_ noteId: Int, to newBody: String, on day: String? = nil, expected: MemoryNote? = nil) async throws {
        let body = try Self.checked(newBody), day = try Self.checkedDay(day)
        try await guarded {
            try await self.db.transaction { tx in
                try await Self.lock(noteId, tx, expected: expected)
                let found = try await tx.jsonText("""
                    select (select \(Self.noteJSON)::text from memory_notes v where v.note_id = $1
                            order by (v.valid_during @> $2::date) desc, lower(v.valid_during) desc limit 1)
                    """, [.int(noteId), .text(day)])
                if found == "null", expected != nil { throw MemoryError.changedMeanwhile }
                guard found != "null", let old = try? DB.decoder.decode(MemoryNote.self, from: Data(found.utf8)) else {
                    throw MemoryError.notFound
                }
                if let expected, old != expected { throw MemoryError.changedMeanwhile }
                try await tx.execute("update memory_notes set body = $3 where note_id = $1 and lower(valid_during) = $2::date",
                                     [.int(noteId), .text(old.validFrom), .text(body)])
                try await tx.execute("""
                    insert into memory_edits (note_id, who, action, before, after)
                    select $1, 'you', 'correct', $3::jsonb, \(Self.noteJSON) from memory_notes v where v.note_id = $1 and lower(v.valid_during) = $2::date
                    """, [.int(noteId), .text(old.validFrom), .text(found)])
            }
        }
    }

    /// What saving or changing to this wording would refuse, asked before anything is written (a card for Harsh must be one
    /// whose Yes can work): the note whose wording he changed away from this one, or nil. An item the details point at that
    /// isn't there throws, as it does when saving.
    func refusal(of body: String, _ details: NoteDetails) async throws -> Int? {
        try await guarded {
            _ = try await self.checked(details)
            return try await self.wordingYouChanged(body)
        }
    }

    /// Whether the note has no version from before `day`, so ending it then would leave nothing.
    func startsOn(_ noteId: Int, _ day: String) async throws -> Bool {
        try await guarded {
            try await self.db.scalarInt("select count(*) from memory_notes where note_id = $1 and lower(valid_during) < $2::date",
                                        [.int(noteId), .text(day)]) ?? 0 == 0
        }
    }

    // MARK: - Reading

    /// What is true today (or on `on`). With a person: that person's notes and the whole household's.
    public func current(on day: String? = nil, person: Int? = nil) async throws -> [MemoryNote] {
        try await trueOn(day ?? Dates.today(), person: person)
    }

    /// The notes true on a day ($1), for one person and the household, or everyone ($2 null). Named so the speed test can
    /// time the database's own work on it (issue #60).
    static let currentNotesSQL = """
        select \(noteColumns) from memory_notes v
        where v.valid_during @> $1::date and ($2::int is null or v.person_id = $2::int or v.person_id is null)
        order by v.note_id
        """

    public func trueOn(_ day: String, person: Int? = nil) async throws -> [MemoryNote] {
        let day = try Self.checkedDay(day)
        return try await guarded {
            try await Self.notes(self.db, Self.currentNotesSQL, [.text(day), .opt(person)])
        }
    }

    /// The versions Harsh corrected on the page, each as "<note id> <first day>". A correction keeps who wrote the version,
    /// so this is how to tell that its wording is his.
    public func versionsYouCorrected() async throws -> Set<String> {
        try await guarded {
            let text = try await self.db.jsonText("""
                select coalesce(json_agg(distinct note_id::text || ' ' || (after->>'valid_from')), '[]')::text
                from memory_edits where who = 'you' and action = 'correct' and after ? 'valid_from'
                """, [])
            return Set(try JSONDecoder().decode([String].self, from: Data(text.utf8)))
        }
    }

    /// Every version and every edit of one note, oldest first.
    public func history(_ noteId: Int) async throws -> MemoryHistory {
        try await guarded {
            let versions = try await Self.notes(self.db,
                "select \(Self.noteColumns) from memory_notes v where v.note_id = $1 order by lower(v.valid_during)", [.int(noteId)])
            let edits = try await self.db.rows(MemoryEdit.self, """
                select id, note_id, to_char(at, 'YYYY-MM-DD"T"HH24:MI:SS.USOF') as at, who, action, before, after
                from memory_edits where note_id = $1 order by id
                """, [.int(noteId)])
            return MemoryHistory(versions: versions, edits: edits)
        }
    }

    /// Versions that started or ended (stopped being true) between `from` and `to`, both days included.
    public func changes(from: String, to: String) async throws -> [MemoryChange] {
        let from = try Self.checkedDay(from), to = try Self.checkedDay(to)
        return try await guarded {
            try await self.db.rows(MemoryChange.self, """
                with v as (select \(Self.noteColumns) from memory_notes v)
                select 'started' as what, "validFrom" as day, to_jsonb(v) as version, "noteId" from v where "validFrom" between $1::date and $2::date
                union all
                select 'ended', "validUntil", to_jsonb(v), "noteId" from v where "validUntil" between $1::date and $2::date
                order by day, what, "noteId"
                """, [.text(from), .text(to)])
        }
    }

    /// Notes matching the words, or close to them, best first. Only versions true on `on` unless `allVersions`.
    public func search(_ text: String, on day: String? = nil, allVersions: Bool = false) async throws -> [MemoryNote] {
        let day = try Self.checkedDay(day)
        return try await guarded {
            try await self.db.transaction { tx in
                try await tx.execute("select set_config('pg_trgm.word_similarity_threshold', '0.4', true)")
                return try await Self.notes(tx, """
                    select \(Self.noteColumns), greatest(ts_rank(v.search, q), word_similarity($1, v.body)) as rank
                    from memory_notes v, plainto_tsquery('simple', $1) q
                    where (v.search @@ q or ($1 <% v.body and word_similarity($1, v.body) > 0.4))
                      and ($3 or v.valid_during @> $2::date)
                    order by rank desc, v.note_id, lower(v.valid_during)
                    """, [.text(text), .text(day), .bool(allVersions)])
            }
        }
    }

    // MARK: - Forgetting

    /// The real delete. The note's fingerprint (its id and when it was made, no text) is written down first, so
    /// restoring an old backup can't bring it back; then its versions and edits go, and the database is cleaned
    /// until its words are in no table, index, statistic or WAL file.
    public func forget(_ noteId: Int) async throws {
        try await guarded {
            guard let made = try await self.db.scalarText(
                "select to_char(min(created_at) at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') from memory_notes where note_id = $1", [.int(noteId)]) else {
                throw MemoryError.notFound
            }
            try self.updateForgotten { $0.forgotten.append(.init(id: noteId, createdAt: made)); $0.cleanupPending = true }
            try await self.db.transaction { tx in
                try await tx.execute("delete from memory_edits where note_id = $1", [.int(noteId)])
                try await tx.execute("delete from memory_notes where note_id = $1", [.int(noteId)])
            }
            try await self.cleanUp()
        }
    }

    /// Deletes again any forgotten note that came back (after a restore), and finishes a clean-up that didn't.
    /// Runs at start-up and after every restore.
    public func reapplyForgotten(afterRestore: Bool = false) async throws {
        try await guarded {
            let list = try self.readForgotten()
            var removed = 0
            if !list.forgotten.isEmpty {
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let fingerprints = String(decoding: try encoder.encode(list.forgotten), as: UTF8.self)
                let count = try await self.db.jsonText("""
                    with d as (delete from memory_notes m using jsonb_to_recordset($1::jsonb) f(id bigint, created_at timestamptz)
                               where m.note_id = f.id and m.created_at = f.created_at returning m.note_id),
                    e as (delete from memory_edits x where x.note_id in (select note_id from d))
                    select count(*)::text from d
                    """, [.text(fingerprints)])
                removed = Int(count) ?? 0
            }
            if removed > 0 || list.cleanupPending || (afterRestore && !list.forgotten.isEmpty) {
                try self.updateForgotten { $0.cleanupPending = true }
                try await self.cleanUp()
            }
        }
    }

    /// Marks the clean-up as owed when any note was ever forgotten. Called before every restore: a restore writes the
    /// backup's notes into the change journal even when it then changes nothing, and the clean-up removes them.
    func markCleanUpBeforeRestore() throws {
        try updateForgotten { if !$0.forgotten.isEmpty { $0.cleanupPending = true } }
    }

    /// Rewrites the memory tables and their indexes, clears their statistics (ANALYZE keeps an empty table's old
    /// ones) and rebuilds them, rewrites pg_statistic, then moves past and deletes the WAL files that held the words.
    /// VACUUM, CHECKPOINT and the WAL switch can't run inside a transaction, so each is its own statement.
    func cleanUp() async throws {
        for table in MemorySchema.tables { try await db.execute("vacuum full \(table)") }
        try await db.execute("""
            delete from pg_statistic where starelid in (
              select c.oid from pg_class c where c.relname = any($1::text[]) and c.relnamespace = 'public'::regnamespace
              union select i.indexrelid from pg_index i join pg_class c on c.oid = i.indrelid
                    where c.relname = any($1::text[]) and c.relnamespace = 'public'::regnamespace)
            """, [.text("{" + MemorySchema.tables.joined(separator: ",") + "}")])
        try await db.execute("analyze " + MemorySchema.tables.joined(separator: ", "))
        try await db.execute("vacuum full pg_statistic")
        try await db.execute("checkpoint")
        for _ in 0..<3 {
            try await db.execute("select pg_logical_emit_message(false, 'tsp', 'forget')")
            try await db.execute("select pg_switch_wal()")
        }
        try await db.execute("checkpoint")
        try updateForgotten { $0.cleanupPending = false }
    }

    // MARK: - The list of forgotten notes

    struct Fingerprint: Codable, Equatable { var id: Int; var createdAt: String }
    struct ForgottenList: Codable { var forgotten: [Fingerprint] = []; var cleanupPending = false }

    var forgottenFile: URL { paths.root.appendingPathComponent("forgotten-memories.json") }

    func readForgotten() throws -> ForgottenList {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        return try loadForgotten()
    }

    /// Callers hold `fileLock`. A list that can't be read stops memory rather than risk bringing a note back.
    private func loadForgotten() throws -> ForgottenList {
        guard FileManager.default.fileExists(atPath: forgottenFile.path) else { return ForgottenList() }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: forgottenFile), let list = try? decoder.decode(ForgottenList.self, from: data) else {
            throw MemoryError.unreadableForgottenList
        }
        return list
    }

    /// Read, change and write the list in one go; the file is replaced whole, so it is never half-written.
    func updateForgotten(_ change: (inout ForgottenList) -> Void) throws {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        var list = try loadForgotten()
        change(&list)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list).write(to: forgottenFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: forgottenFile.path)
    }

    // MARK: - Helpers

    /// The note whose earlier wording (ignoring case and spacing) Harsh changed away from or corrected, if any.
    func wordingYouChanged(_ body: String) async throws -> Int? {
        try await db.scalarInt("""
            select note_id from (
              select v.note_id from memory_notes v
                join memory_notes n on n.note_id = v.note_id and lower(n.valid_during) = upper(v.valid_during) and n.changed_by = 'you'
              where \(Self.plain("v.body")) = \(Self.plain("$1")) and \(Self.plain("n.body")) <> \(Self.plain("$1"))
              union all
              select e.note_id from memory_edits e
              where e.who = 'you' and e.action in ('change', 'correct')
                and \(Self.plain("e.before->>'body'")) = \(Self.plain("$1")) and \(Self.plain("coalesce(e.after->>'body', '')")) <> \(Self.plain("$1"))
            ) x order by note_id limit 1
            """, [.text(body)])
    }

    /// Reads notes. Empty fields are left out of the JSON and the keys already match MemoryNote's fields, which together
    /// cut the decoding time of a long list to about a quarter.
    static func notes(_ runner: SQLRunner, _ sql: String, _ args: [SQLValue]) async throws -> [MemoryNote] {
        let text = try await runner.jsonText(asJSON(sql), args)
        return try plainDecoder.decode([MemoryNote].self, from: Data(text.utf8))
    }
    private static let plainDecoder = JSONDecoder()

    /// A read of notes as one JSON list, as `notes` runs it.
    static func asJSON(_ sql: String) -> String {
        "select coalesce(json_agg(json_strip_nulls(row_to_json(q))), '[]'::json)::text from (\(sql)) q"
    }

    /// Locks the note's rows for the transaction. A note that isn't there is `notFound`, or, when the caller last saw it
    /// (`expected`), one removed meanwhile.
    static func lock(_ noteId: Int, _ tx: Tx, expected: MemoryNote? = nil) async throws {
        let rows = try await tx.jsonText("select count(*)::text from (select 1 from memory_notes where note_id = $1 for update) x", [.int(noteId)])
        guard rows != "0" else { throw expected == nil ? MemoryError.notFound : MemoryError.changedMeanwhile }
    }

    /// The details as they will be saved: why and why not are checked like the wording; a linked holding, account or
    /// property must exist; the day to look again must be a day.
    func checked(_ d: NoteDetails) async throws -> NoteDetails {
        func text(_ s: String?) throws -> String? {
            guard let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return try Self.checked(s)
        }
        if let link = d.link {
            var found = link.id > 0
            if let table = ["holding": "holdings", "account": "accounts", "property": "properties"][link.kind.rawValue] {
                found = try await db.scalarInt("select count(*) from \(table) where id = $1", [.int(link.id)]) ?? 0 > 0
            }
            guard found else { throw MemoryError.linkNotFound }
        }
        return NoteDetails(why: try text(d.why), whyNot: try text(d.whyNot), link: d.link, lookAgainOn: try d.lookAgainOn.map { try Self.checkedDay($0) })
    }

    /// The bound values for why, why_not, link_kind, link_id and look_again_on, in that order.
    static func args(_ d: NoteDetails) -> [SQLValue] {
        [.opt(d.why), .opt(d.whyNot), .opt(d.link?.kind.rawValue), .opt(d.link?.id), .opt(d.lookAgainOn)]
    }

    /// Where a note came from: chat, page, daily, document or email, optionally with a number (document:12).
    static func checkedSource(_ source: String) throws -> String {
        guard source.range(of: #"^(chat|page|daily|document|email)(:[0-9]{1,12})?$"#, options: .regularExpression) != nil else {
            throw MemoryError.badSource
        }
        return source
    }

    /// The wording as it will be saved, or the reason it can't be: not empty, at most 400 characters, no password, PIN,
    /// one-time code or key, and no money amount.
    static func checked(_ body: String) throws -> String {
        let text = body.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MemoryError.empty }
        // The database counts characters as Unicode code points.
        guard text.unicodeScalars.count <= maxLength else { throw MemoryError.tooLong }
        guard !SecretGuard.holdsSecret(text) else { throw MemoryError.holdsSecret }
        guard !AmountGuard.holdsAmount(text) else { throw MemoryError.holdsAmount }
        return text
    }

    static func checkedDay(_ day: String?) throws -> String {
        let d = day ?? Dates.today()
        guard d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              let parsed = Dates.parseISO(d), Dates.iso(parsed) == d else { throw MemoryError.badDay }
        return d
    }

    /// Runs `body`, turning any database error into one that carries no text (only the database's error code). A store
    /// closed for a restore refuses, and a call still running when the restore began gives no answer, since it may have
    /// read the restored database.
    private func guarded<T>(_ body: () async throws -> T) async throws -> T {
        guard !closed else { throw MemoryError.beingRestored }
        do {
            let result = try await body()
            guard !closed else { throw MemoryError.beingRestored }
            return result
        } catch let error as MemoryError { throw closed ? MemoryError.beingRestored : error } catch let error as PSQLError {
            throw closed ? MemoryError.beingRestored : MemoryError.database(error.serverInfo?[.sqlState])
        } catch {
            throw closed ? MemoryError.beingRestored : MemoryError.database(nil)
        }
    }
}
