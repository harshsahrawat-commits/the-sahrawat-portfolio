import Foundation

/// The agent's long-term memory tables (Harsh approved them on 14 Nov 2026): short dated sentences, never overwritten.
/// They need PostgreSQL 18 (a time period inside the primary key), so they are set up here and not in
/// `Schema.migrations`, which must keep working on PostgreSQL 17. On an older server memory is simply unavailable.
///
/// The memory tables are not in `Schema.loggedTables` and get no change-log trigger: that log keeps old text, and
/// forgetting a memory must leave no trace of it anywhere.
public enum MemorySchema {
    public static let version = 1
    public static let tables = ["memories", "memory_versions", "memory_edits"]

    public static func isSupported(serverVersionNum: Int) -> Bool { serverVersionNum >= 180000 }

    /// Sets memory up and removes again anything forgotten (also after a restore). It never stops the app starting:
    /// on an older PostgreSQL or any error, memory is unavailable (nil) and everything else carries on.
    /// `serverVersionNum` stands in for the server's own version in tests.
    public static func start(_ db: DB, paths: AppPaths, serverVersionNum: Int? = nil) async -> MemoryStore? {
        do {
            guard try await ensure(db, serverVersionNum: serverVersionNum) else {
                AppLog.shared.note("memory unavailable: it needs PostgreSQL 18")
                return nil
            }
            let store = MemoryStore(db: db, paths: paths)
            // A forgotten memory that can't be removed again must not be shown, so memory stays off until it is.
            try await store.reapplyForgotten()
            return store
        } catch {
            AppLog.shared.note("memory unavailable: it could not be set up")
            return nil
        }
    }

    /// Creates the memory tables if they are missing; safe to run at every start. Returns false on a server older than 18.
    @discardableResult
    public static func ensure(_ db: DB, serverVersionNum: Int? = nil) async throws -> Bool {
        var found = serverVersionNum
        if found == nil { found = Int(try await db.scalarText("select current_setting('server_version_num')") ?? "") }
        guard isSupported(serverVersionNum: found ?? 0) else { return false }

        // Old WAL files are deleted instead of being kept for reuse, so forgotten words don't linger in them; and the
        // server log leaves out error details, which can quote a whole row. Both take effect on a reload, no restart.
        // ALTER SYSTEM can't run inside a transaction, so these are separate statements. They are set at every start:
        // a connection can still show the old value just after a reload, so checking first would be unreliable.
        try await db.execute("alter system set wal_recycle = off")
        try await db.execute("alter system set log_error_verbosity = terse")
        try await db.execute("select pg_reload_conf()")

        let current = Int(try await db.scalarText("select value from meta where key = 'memory_schema_version'") ?? "0") ?? 0
        guard current < version else { return true }
        try await db.transaction { tx in
            for statement in Schema.splitStatements(tablesSQL) { try await tx.execute(statement) }
            try await tx.execute("insert into meta(key, value) values ('memory_schema_version', $1) on conflict (key) do update set value = excluded.value",
                                 [.text(String(version))])
        }
        return true
    }

    /// A memory is one id; what it says over time is its versions, each true for a range of days that never overlap.
    /// A change closes the old version and opens a new one. person_id null means the whole household.
    static let tablesSQL = """
    create extension if not exists btree_gist;
    create extension if not exists pg_trgm;

    create table memories (
      id bigserial primary key,
      created_at timestamptz not null default clock_timestamp()
    );

    create table memory_versions (
      memory_id bigint not null references memories(id) on delete cascade,
      valid_during daterange not null,
      person_id int references people(id) on delete restrict,
      kind text not null check (kind in ('fact', 'preference', 'plan', 'decision', 'event', 'reminder')),
      body text not null check (char_length(body) between 1 and 400),
      source text not null,
      changed_by text not null check (changed_by in ('agent', 'you')),
      search tsvector generated always as (to_tsvector('simple', body)) stored,
      primary key (memory_id, valid_during without overlaps)
    );
    create index memory_versions_search on memory_versions using gin (search);
    create index memory_versions_body_trgm on memory_versions using gin (body gin_trgm_ops);

    create table memory_edits (
      id bigserial primary key,
      memory_id bigint not null references memories(id) on delete cascade,
      at timestamptz not null default now(),
      who text check (who in ('agent', 'you')),
      action text not null,           -- remember, change, end, correct
      before jsonb,
      after jsonb
    );
    create index memory_edits_memory on memory_edits (memory_id);
    """
}
