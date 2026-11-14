import Foundation
import PostgresNIO

public enum MemoryKind: String, Codable, CaseIterable, Sendable { case fact, preference, plan, decision, event, reminder }
public enum MemoryAuthor: String, Codable, Sendable { case agent, you }

/// What a memory said for a stretch of days: true from `validFrom` up to the day before `validUntil` (nil: still true).
/// `personId` nil means the whole household.
public struct MemoryVersion: Codable, Hashable, Sendable {
    public var memoryId: Int
    public var personId: Int?
    public var kind: MemoryKind
    public var body: String
    public var source: String
    public var changedBy: MemoryAuthor
    public var validFrom: String
    public var validUntil: String?
}

/// One logged edit. `before` and `after` hold the version(s) it touched.
public struct MemoryEdit: Codable, Equatable, Sendable {
    public var id: Int
    public var memoryId: Int
    public var at: String
    public var who: MemoryAuthor?
    public var action: String
    public var before: JSONValue?
    public var after: JSONValue?
}

public struct MemoryHistory: Equatable, Sendable {
    public var versions: [MemoryVersion]
    public var edits: [MemoryEdit]
}

/// A version that started or ended (stopped being true) on `day`.
public struct MemoryChange: Codable, Hashable, Sendable {
    public var what: String  // started, ended
    public var day: String
    public var version: MemoryVersion
}

public enum RememberResult: Equatable, Sendable {
    case saved(Int)
    /// Not saved: the agent offered wording Harsh had changed away from or corrected on this memory.
    case matchesWordingYouChanged(Int)
}

/// Errors never carry a memory's text.
public enum MemoryError: Error, LocalizedError, Equatable {
    case holdsAmount, empty, tooLong, badDay, notFound, notTrueThatDay, unreadableForgottenList, database(String?)
    public var errorDescription: String? {
        switch self {
        case .holdsAmount: return "Memories can't hold money amounts. The amounts stay in your records."
        case .empty: return "A memory needs some words."
        case .tooLong: return "A memory can be at most 400 characters."
        case .badDay: return "That date isn't a day like 2026-11-14."
        case .notFound: return "That memory isn't there."
        case .notTrueThatDay: return "That memory isn't true on that day."
        case .unreadableForgottenList: return "The list of forgotten memories couldn't be read."
        case .database(let code): return "Memory couldn't be saved or read" + (code.map { " (database code \($0))." } ?? ".")
        }
    }
}

/// The agent's long-term memory, kept in the app's own PostgreSQL. Nothing is overwritten: a change closes the old
/// version and opens a new one, and every edit is logged. `forget` is the one real delete. Every read and write takes
/// the day it applies to ("YYYY-MM-DD", today in India by default). No memory text goes into any log line or error.
public final class MemoryStore: @unchecked Sendable {
    let db: DB
    let paths: AppPaths
    private static let fileLock = NSLock()

    public init(db: DB, paths: AppPaths) { self.db = db; self.paths = paths }

    public static let maxLength = 400

    /// The version columns every read returns, shaped as a MemoryVersion.
    static let versionColumns = """
    v.memory_id, v.person_id, v.kind, v.body, v.source, v.changed_by,
    to_char(lower(v.valid_during), 'YYYY-MM-DD') as valid_from, to_char(upper(v.valid_during), 'YYYY-MM-DD') as valid_until
    """
    static let versionJSON = "jsonb_build_object('memory_id', v.memory_id, 'person_id', v.person_id, 'kind', v.kind, 'body', v.body, 'source', v.source, 'changed_by', v.changed_by, 'valid_from', to_char(lower(v.valid_during), 'YYYY-MM-DD'), 'valid_until', to_char(upper(v.valid_during), 'YYYY-MM-DD'))"
    /// Lowercase with all spacing removed, so wording is compared ignoring case and spacing.
    static func plain(_ sql: String) -> String { "regexp_replace(lower(\(sql)), '\\s+', '', 'g')" }

    // MARK: - Writing

    public func remember(person: Int?, kind: MemoryKind, body: String, source: String, by: MemoryAuthor,
                         on day: String? = nil) async throws -> RememberResult {
        let body = try Self.checked(body), day = try Self.checkedDay(day)
        return try await guarded {
            if by == .agent, let id = try await self.wordingYouChanged(body) { return .matchesWordingYouChanged(id) }
            let id = try await self.db.jsonText("""
                with m as (insert into memories default values returning id),
                v as (insert into memory_versions (memory_id, valid_during, person_id, kind, body, source, changed_by)
                      select id, daterange($1::date, null), $2::int, $3, $4, $5, $6 from m returning *)
                insert into memory_edits (memory_id, who, action, after)
                select v.memory_id, $6, 'remember', \(Self.versionJSON) from v returning memory_id::text
                """, [.text(day), .opt(person), .text(kind.rawValue), .text(body), .text(source), .text(by.rawValue)])
            guard let n = Int(id) else { throw MemoryError.database(nil) }
            return .saved(n)
        }
    }

    /// From `day` on, the memory says `newBody`: the version true that day is closed and a new one opens. If that
    /// version started the same day, it is replaced in place instead (a range of no days isn't allowed).
    public func change(_ memoryId: Int, to newBody: String, kind: MemoryKind? = nil, source: String, by: MemoryAuthor,
                       on day: String? = nil) async throws {
        let body = try Self.checked(newBody), day = try Self.checkedDay(day)
        try await guarded {
            try await self.db.transaction { tx in
                try await Self.lock(memoryId, tx)
                let found = try await tx.jsonText("select (select \(Self.versionJSON)::text from memory_versions v where v.memory_id = $1 and v.valid_during @> $2::date)",
                                                  [.int(memoryId), .text(day)])
                guard found != "null", let old = try? DB.decoder.decode(MemoryVersion.self, from: Data(found.utf8)) else {
                    throw MemoryError.notTrueThatDay
                }
                let newKind = (kind ?? old.kind).rawValue
                if old.validFrom == day {
                    try await tx.execute("update memory_versions set body = $3, kind = $4, source = $5, changed_by = $6 where memory_id = $1 and valid_during @> $2::date",
                                         [.int(memoryId), .text(day), .text(body), .text(newKind), .text(source), .text(by.rawValue)])
                } else {
                    try await tx.execute("update memory_versions set valid_during = daterange(lower(valid_during), $2::date) where memory_id = $1 and valid_during @> $2::date",
                                         [.int(memoryId), .text(day)])
                    try await tx.execute("""
                        insert into memory_versions (memory_id, valid_during, person_id, kind, body, source, changed_by)
                        values ($1, daterange($2::date, $3::date), $4::int, $5, $6, $7, $8)
                        """, [.int(memoryId), .text(day), .opt(old.validUntil), .opt(old.personId), .text(newKind), .text(body),
                              .text(source), .text(by.rawValue)])
                }
                try await tx.execute("""
                    insert into memory_edits (memory_id, who, action, before, after)
                    select $1, $3, 'change', $4::jsonb, \(Self.versionJSON) from memory_versions v where v.memory_id = $1 and v.valid_during @> $2::date
                    """, [.int(memoryId), .text(day), .text(by.rawValue), .text(found)])
            }
        }
    }

    /// The memory stops being true from `day`: the version true that day is closed, and any version starting on or
    /// after it is removed.
    public func end(_ memoryId: Int, on day: String? = nil, by: MemoryAuthor) async throws {
        let day = try Self.checkedDay(day)
        try await guarded {
            try await self.db.transaction { tx in
                try await Self.lock(memoryId, tx)
                let before = try await tx.jsonText("""
                    select coalesce(jsonb_agg(\(Self.versionJSON) order by lower(v.valid_during)), '[]')::text from memory_versions v
                    where v.memory_id = $1 and (upper_inf(v.valid_during) or upper(v.valid_during) > $2::date)
                    """, [.int(memoryId), .text(day)])
                guard before != "[]" else { throw MemoryError.notTrueThatDay }
                try await tx.execute("delete from memory_versions where memory_id = $1 and lower(valid_during) >= $2::date", [.int(memoryId), .text(day)])
                try await tx.execute("update memory_versions set valid_during = daterange(lower(valid_during), $2::date) where memory_id = $1 and valid_during @> $2::date",
                                     [.int(memoryId), .text(day)])
                try await tx.execute("""
                    insert into memory_edits (memory_id, who, action, before, after)
                    select $1, $3, 'end', $4::jsonb, coalesce(jsonb_agg(\(Self.versionJSON)), '[]')
                    from memory_versions v where v.memory_id = $1 and upper(v.valid_during) = $2::date
                    """, [.int(memoryId), .text(day), .text(by.rawValue), .text(before)])
            }
        }
    }

    /// Harsh fixing a mistake on the page: the wording of the version true on `day` (or else the latest one) is
    /// replaced in place, with no new version. The edit is logged with the old wording.
    public func correct(_ memoryId: Int, to newBody: String, on day: String? = nil) async throws {
        let body = try Self.checked(newBody), day = try Self.checkedDay(day)
        try await guarded {
            try await self.db.transaction { tx in
                try await Self.lock(memoryId, tx)
                let found = try await tx.jsonText("""
                    select (select \(Self.versionJSON)::text from memory_versions v where v.memory_id = $1
                            order by (v.valid_during @> $2::date) desc, lower(v.valid_during) desc limit 1)
                    """, [.int(memoryId), .text(day)])
                guard found != "null", let old = try? DB.decoder.decode(MemoryVersion.self, from: Data(found.utf8)) else {
                    throw MemoryError.notFound
                }
                try await tx.execute("update memory_versions set body = $3 where memory_id = $1 and lower(valid_during) = $2::date",
                                     [.int(memoryId), .text(old.validFrom), .text(body)])
                try await tx.execute("""
                    insert into memory_edits (memory_id, who, action, before, after)
                    select $1, 'you', 'correct', $3::jsonb, \(Self.versionJSON) from memory_versions v where v.memory_id = $1 and lower(v.valid_during) = $2::date
                    """, [.int(memoryId), .text(old.validFrom), .text(found)])
            }
        }
    }

    // MARK: - Reading

    /// What is true today (or on `on`). With a person: that person's memories and the whole household's.
    public func current(on day: String? = nil, person: Int? = nil) async throws -> [MemoryVersion] {
        try await trueOn(day ?? Dates.today(), person: person)
    }

    public func trueOn(_ day: String, person: Int? = nil) async throws -> [MemoryVersion] {
        let day = try Self.checkedDay(day)
        return try await guarded {
            try await self.db.rows(MemoryVersion.self, """
                select \(Self.versionColumns) from memory_versions v
                where v.valid_during @> $1::date and ($2::int is null or v.person_id = $2::int or v.person_id is null)
                order by v.memory_id
                """, [.text(day), .opt(person)])
        }
    }

    /// Every version and every edit of one memory, oldest first.
    public func history(_ memoryId: Int) async throws -> MemoryHistory {
        try await guarded {
            let versions = try await self.db.rows(MemoryVersion.self,
                "select \(Self.versionColumns) from memory_versions v where v.memory_id = $1 order by lower(v.valid_during)", [.int(memoryId)])
            let edits = try await self.db.rows(MemoryEdit.self, """
                select id, memory_id, to_char(at, 'YYYY-MM-DD"T"HH24:MI:SS.USOF') as at, who, action, before, after
                from memory_edits where memory_id = $1 order by id
                """, [.int(memoryId)])
            return MemoryHistory(versions: versions, edits: edits)
        }
    }

    /// Versions that started or ended (stopped being true) between `from` and `to`, both days included.
    public func changes(from: String, to: String) async throws -> [MemoryChange] {
        let from = try Self.checkedDay(from), to = try Self.checkedDay(to)
        return try await guarded {
            try await self.db.rows(MemoryChange.self, """
                with v as (select \(Self.versionColumns) from memory_versions v)
                select 'started' as what, valid_from as day, to_jsonb(v) as version, memory_id from v where valid_from::date between $1::date and $2::date
                union all
                select 'ended', valid_until, to_jsonb(v), memory_id from v where valid_until::date between $1::date and $2::date
                order by day, what, memory_id
                """, [.text(from), .text(to)])
        }
    }

    /// Memories matching the words, or close to them, best first. Only versions true on `on` unless `allVersions`.
    public func search(_ text: String, on day: String? = nil, allVersions: Bool = false) async throws -> [MemoryVersion] {
        let day = try Self.checkedDay(day)
        return try await guarded {
            try await self.db.transaction { tx in
                try await tx.execute("select set_config('pg_trgm.word_similarity_threshold', '0.4', true)")
                return try await tx.rows(MemoryVersion.self, """
                    select \(Self.versionColumns), greatest(ts_rank(v.search, q), word_similarity($1, v.body)) as rank
                    from memory_versions v, plainto_tsquery('simple', $1) q
                    where (v.search @@ q or ($1 <% v.body and word_similarity($1, v.body) > 0.4))
                      and ($3 or v.valid_during @> $2::date)
                    order by rank desc, v.memory_id, lower(v.valid_during)
                    """, [.text(text), .text(day), .bool(allVersions)])
            }
        }
    }

    // MARK: - Forgetting

    /// The real delete. The memory's fingerprint (its id and when it was made, no text) is written down first, so
    /// restoring an old backup can't bring it back; then its versions and edits go, and the database is cleaned
    /// until its words are in no table, index, statistic or WAL file.
    public func forget(_ memoryId: Int) async throws {
        try await guarded {
            guard let made = try await self.db.scalarText(
                "select to_char(created_at at time zone 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') from memories where id = $1", [.int(memoryId)]) else {
                throw MemoryError.notFound
            }
            try self.updateForgotten { $0.forgotten.append(.init(id: memoryId, createdAt: made)); $0.cleanupPending = true }
            try await self.db.execute("delete from memories where id = $1", [.int(memoryId)])
            try await self.cleanUp()
        }
    }

    /// Deletes again any forgotten memory that came back (after a restore), and finishes a clean-up that didn't.
    /// Runs at start-up and after every restore.
    public func reapplyForgotten() async throws {
        try await guarded {
            let list = try self.readForgotten()
            var removed = 0
            if !list.forgotten.isEmpty {
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let fingerprints = String(decoding: try encoder.encode(list.forgotten), as: UTF8.self)
                let count = try await self.db.jsonText("""
                    with d as (delete from memories m using jsonb_to_recordset($1::jsonb) f(id bigint, created_at timestamptz)
                               where m.id = f.id and m.created_at = f.created_at returning 1)
                    select count(*)::text from d
                    """, [.text(fingerprints)])
                removed = Int(count) ?? 0
            }
            if removed > 0 || list.cleanupPending {
                try self.updateForgotten { $0.cleanupPending = true }
                try await self.cleanUp()
            }
        }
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

    // MARK: - The list of forgotten memories

    struct Fingerprint: Codable, Equatable { var id: Int; var createdAt: String }
    struct ForgottenList: Codable { var forgotten: [Fingerprint] = []; var cleanupPending = false }

    var forgottenFile: URL { paths.root.appendingPathComponent("forgotten-memories.json") }

    func readForgotten() throws -> ForgottenList {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        return try readForgottenUnlocked()
    }

    private func readForgottenUnlocked() throws -> ForgottenList {
        guard FileManager.default.fileExists(atPath: forgottenFile.path) else { return ForgottenList() }
        guard let data = try? Data(contentsOf: forgottenFile), let list = try? Self.fileDecoder.decode(ForgottenList.self, from: data) else {
            throw MemoryError.unreadableForgottenList
        }
        return list
    }

    /// Read, change and write the list in one go; the file is replaced whole, so it is never half-written.
    func updateForgotten(_ change: (inout ForgottenList) -> Void) throws {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        var list = try readForgottenUnlocked()
        change(&list)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list).write(to: forgottenFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: forgottenFile.path)
    }

    private static let fileDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    // MARK: - Helpers

    /// The memory whose earlier wording (ignoring case and spacing) Harsh changed away from or corrected, if any.
    func wordingYouChanged(_ body: String) async throws -> Int? {
        try await db.scalarInt("""
            select memory_id from (
              select v.memory_id from memory_versions v
                join memory_versions n on n.memory_id = v.memory_id and lower(n.valid_during) = upper(v.valid_during) and n.changed_by = 'you'
              where \(Self.plain("v.body")) = \(Self.plain("$1")) and \(Self.plain("n.body")) <> \(Self.plain("$1"))
              union all
              select e.memory_id from memory_edits e
              where e.who = 'you' and e.action in ('change', 'correct')
                and \(Self.plain("e.before->>'body'")) = \(Self.plain("$1")) and \(Self.plain("coalesce(e.after->>'body', '')")) <> \(Self.plain("$1"))
            ) x order by memory_id limit 1
            """, [.text(body)])
    }

    static func lock(_ memoryId: Int, _ tx: Tx) async throws {
        guard try await tx.scalarText("select id::text from memories where id = $1 for update", [.int(memoryId)]) != nil else {
            throw MemoryError.notFound
        }
    }

    /// The wording as it will be saved, or the reason it can't be.
    static func checked(_ body: String) throws -> String {
        let text = body.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MemoryError.empty }
        // The database counts characters as Unicode code points.
        guard text.unicodeScalars.count <= maxLength else { throw MemoryError.tooLong }
        guard !AmountGuard.holdsAmount(text) else { throw MemoryError.holdsAmount }
        return text
    }

    static func checkedDay(_ day: String?) throws -> String {
        let d = day ?? Dates.today()
        guard d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
              let parsed = Dates.parseISO(d), Dates.iso(parsed) == d else { throw MemoryError.badDay }
        return d
    }

    /// Runs `body`, turning any database error into one that carries no text (only the database's error code).
    private func guarded<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch let error as MemoryError { throw error } catch let error as PSQLError {
            throw MemoryError.database(error.serverInfo?[.sqlState])
        } catch {
            throw MemoryError.database(nil)
        }
    }
}
