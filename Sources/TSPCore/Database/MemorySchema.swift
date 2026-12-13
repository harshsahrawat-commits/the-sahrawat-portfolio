import Foundation

/// The agent's long-term memory: dated notes, never overwritten (Harsh approved the plan on 15 Nov 2026). They are set
/// up by a start-up step of their own, not a numbered migration, so that if anything about memory fails, memory is
/// simply off and the app still opens.
///
/// The memory tables are not in `Schema.loggedTables` and get no change-log trigger: that log keeps old text, and
/// forgetting a note must leave no trace of it in the database folder or in later backups (Harsh, 15 Nov 2026, in
/// CLAUDE.md). Backups made before a note was forgotten still hold it; restoring one deletes it again.
public enum MemorySchema {
    public static let version = 1
    public static let tables = ["memory_notes", "memory_edits"]

    /// Sets memory up and removes again anything forgotten (also after a restore). It never stops the app starting:
    /// on any error memory is unavailable (nil) and everything else carries on.
    /// `afterRestore` runs the clean-up whenever any note was ever forgotten: a restore writes the backup's notes into
    /// the change journal even when it then changes nothing.
    public static func start(_ db: DB, paths: AppPaths, afterRestore: Bool = false) async -> MemoryStore? {
        do {
            try await ensure(db)
            let store = MemoryStore(db: db, paths: paths)
            // A forgotten note that can't be removed again must not be shown, so memory stays off until it is.
            try await store.reapplyForgotten(afterRestore: afterRestore)
            return store
        } catch {
            AppLog.shared.note("memory unavailable: it could not be set up")
            return nil
        }
    }

    /// Creates the memory tables if they are missing; safe to run at every start.
    public static func ensure(_ db: DB) async throws {
        // Old WAL files are deleted instead of being kept for reuse, so forgotten words don't linger in them; and the
        // server log leaves out error details, which can quote a whole row. Both take effect on a reload, no restart.
        // ALTER SYSTEM can't run inside a transaction, so these are separate statements. They are set at every start:
        // a connection can still show the old value just after a reload, so checking first would be unreliable.
        try await db.execute("alter system set wal_recycle = off")
        try await db.execute("alter system set log_error_verbosity = terse")
        try await db.execute("select pg_reload_conf()")

        let current = Int(try await db.scalarText("select value from meta where key = 'memory_schema_version'") ?? "0") ?? 0
        guard current < version else { return }
        try await db.transaction { tx in
            for statement in Schema.splitStatements(tablesSQL) { try await tx.execute(statement) }
            try await tx.execute("insert into meta(key, value) values ('memory_schema_version', $1) on conflict (key) do update set value = excluded.value",
                                 [.text(String(version))])
        }
    }

    /// One row per version of a note. A note's versions share its note_id and created_at (when the note was first
    /// made) and are each true for a range of days; the ranges never overlap. A change closes the old version and opens
    /// a new one. person_id null means the whole household. The link to a goal is loose: there is no goals table yet.
    static let tablesSQL = """
    create extension if not exists btree_gist;
    create extension if not exists pg_trgm;
    create sequence memory_note_ids;

    create table memory_notes (
      id bigserial primary key,
      note_id bigint not null,
      created_at timestamptz not null,
      valid_during daterange not null check (not isempty(valid_during)),
      person_id int references people(id) on delete restrict,
      kind text not null check (kind in ('decision', 'preference', 'plan', 'fact')),
      body text not null check (char_length(body) between 1 and 400),
      why text check (char_length(why) between 1 and 400),
      why_not text check (char_length(why_not) between 1 and 400),
      link_kind text check (link_kind in ('holding', 'account', 'property', 'goal')),
      link_id bigint,
      look_again_on date,
      source text not null check (source ~ '^(chat|page|daily|document|email)(:[0-9]{1,12})?$'),
      changed_by text not null check (changed_by in ('agent', 'you')),
      search tsvector generated always as (to_tsvector('simple', body)) stored,
      check ((link_kind is null) = (link_id is null)),
      exclude using gist (note_id with =, valid_during with &&)
    );
    create index memory_notes_search on memory_notes using gin (search);
    create index memory_notes_body_trgm on memory_notes using gin (body gin_trgm_ops);

    create table memory_edits (
      id bigserial primary key,
      note_id bigint not null,        -- no foreign key: a note's edits are deleted with it, in the same transaction
      at timestamptz not null default now(),
      who text check (who in ('agent', 'you')),
      action text not null,           -- remember, change, end, correct
      before jsonb,
      after jsonb
    );
    create index memory_edits_note on memory_edits (note_id);
    """
}
