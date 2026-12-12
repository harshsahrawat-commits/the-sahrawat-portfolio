import Foundation

/// "Look again on" dates (memory step 4): a note that is still true, whose day to look again has come (India time), is
/// brought back as a card in "Needs you" until Done is pressed. Done changes nothing about the note: the app keeps a
/// small list of note and day pairs Harsh has finished with, so a new day set on the note later brings it back on that
/// day. The list keeps only pairs of notes still there, so a note removed for good leaves no entry behind once Done is
/// next pressed. Nothing here leaves the Mac, and nothing here writes a note.
public enum LookAgain {
    /// At most this many cards at once, the oldest day first; Done on one lets the next show.
    static let shown = 5

    public static func cards(_ memory: MemoryStore?, db: SQLRunner, today: String = Dates.today()) async -> [NeedsYou] {
        guard let memory, let notes = try? await memory.current(on: today) else { return [] }
        // Days are stored as "yyyy-MM-dd", so comparing the text compares the days.
        let due = notes.filter { ($0.lookAgainOn ?? "9999-12-31") <= today }
        guard !due.isEmpty else { return [] }
        let finished = Set(await doneList(db))
        struct Person: Decodable { let id: Int; let label: String }
        let people = (try? await db.rows(Person.self, "select id, label from people")) ?? []
        let labels = Dictionary(people.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        return due.filter { !finished.contains(key($0)) }
            .sorted { ($0.lookAgainOn ?? "", $0.noteId) < ($1.lookAgainOn ?? "", $1.noteId) }
            .prefix(shown)
            .map { note in
                let day = note.lookAgainOn ?? today
                let about = note.personId.map { labels[$0] ?? "Someone" } ?? "Household"
                return NeedsYou(id: "look-again-\(key(note))", kind: .lookAgain, title: MemoryTools.shortened(note.body, to: 160),
                                detail: "\(kindLabel(note.kind)) · \(about) · look again on \(Dates.short(day, today: today))", refId: note.noteId)
            }
    }

    /// Done on a card: that note and day aren't brought back again. The note itself is untouched. Each pair is kept
    /// once, and only while a version of that note with that day is still there.
    public static func done(_ db: SQLRunner, cardID: String) async throws {
        guard cardID.hasPrefix("look-again-") else { return }
        let entry = String(cardID.dropFirst("look-again-".count))
        guard entry.range(of: #"^\d+:\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return }
        let list = String(decoding: try JSONEncoder().encode([entry]), as: UTF8.self)
        try await db.execute("""
        insert into meta(key, value) values ('setting.look_again.done', $1) on conflict (key)
        do update set value = (select coalesce(jsonb_agg(to_jsonb(x) order by n), '[]'::jsonb) from (
          select x, min(n) as n from jsonb_array_elements_text($1::jsonb || coalesce(nullif(meta.value, '')::jsonb, '[]'::jsonb)) with ordinality as e(x, n)
          where x ~ '^\\d+:\\d{4}-\\d{2}-\\d{2}$' and exists (select 1 from memory_notes v
            where v.note_id = split_part(x, ':', 1)::bigint and v.look_again_on = split_part(x, ':', 2)::date)
          group by x) kept)::text
        """, [.text(list)])
    }

    /// A card's words as they may go to Claude: any email address in the note hidden, as wherever a note goes to Claude,
    /// before the words are cut, so a cut never leaves part of an address. The card on Harsh's own screen keeps the
    /// note as written.
    public static func forClaude(_ body: String) -> String {
        MemoryTools.shortened(MemoryTools.clean(body), to: 160)
    }

    /// "Ask about this": the question box's opening words. Pressing Ask sends them to Claude, so an email address in the
    /// note is hidden here too.
    public static func askDraft(_ body: String) -> String {
        "Looking again at my note: \"\(MemoryTools.clean(body))\". "
    }

    static func doneList(_ db: SQLRunner) async -> [String] {
        guard let text = try? await db.scalarText("select value from meta where key = 'setting.look_again.done'"),
              let list = JSONValue.parse(text)?.array else { return [] }
        return list.compactMap(\.string)
    }

    static func key(_ note: MemoryNote) -> String { "\(note.noteId):\(note.lookAgainOn ?? "")" }

    static func kindLabel(_ kind: MemoryKind) -> String {
        switch kind {
        case .decision: return "Decision"
        case .preference: return "Preference"
        case .plan: return "Plan"
        case .fact: return "Fact"
        }
    }
}
