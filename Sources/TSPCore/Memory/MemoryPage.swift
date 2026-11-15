import Foundation

/// The memory page, "What the agent remembers" (memory step 3a): every current note, newest first, by person and by
/// words; and Harsh's own edits, fixes and removals. An edit runs the same checks as the agent's saves (the secret and
/// amount checks on the Mac, then the Haiku money check), skipping only the spending guard.
public struct MemoryPage: Sendable {
    /// Which notes to show.
    public enum Filter: Hashable, Sendable { case everyone, person(Int), household }

    /// One note as the page shows it.
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: Int { note.noteId }
        public let note: MemoryNote
        /// Whose note: a person's label, or "Household".
        public let about: String
        /// What it points at, in words ("Infosys", "HDFC Bank account", "Flat in Pune"); nil when nothing, or a goal.
        public let link: String?
        /// Where it came from, in words.
        public let from: String
        /// The chat it came from, to open it.
        public let chat: Int?
        /// The wording is Harsh's: written or corrected by him.
        public let byYou: Bool
    }

    let engine: Engine
    let check: MoneyCheck
    let today: @Sendable () -> String

    /// `check` is the money check for page edits: the real one, or the sample family's stand-in.
    public init(engine: Engine, check: MoneyCheck, today: @escaping @Sendable () -> String = { Dates.today() }) {
        self.engine = engine
        self.check = check
        self.today = today
    }

    struct MemoryOff: LocalizedError {
        var errorDescription: String? { "Memory is off right now, so notes can't be shown or changed." }
    }

    func memory() throws -> MemoryStore {
        guard let memory = engine.memory else { throw MemoryOff() }
        return memory
    }

    /// The notes that are true today, newest first (by the day their wording started), for `filter`, matching `words` when
    /// given (exact words or close to them, as the memory search finds).
    public func items(_ filter: Filter = .everyone, words: String = "") async throws -> [Item] {
        let memory = try memory()
        let day = today()
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        var notes = words.isEmpty ? try await memory.current(on: day) : try await memory.search(words, on: day)
        switch filter {
        case .everyone: break
        case .person(let id): notes = notes.filter { $0.personId == id }
        case .household: notes = notes.filter { $0.personId == nil }
        }
        notes.sort { ($0.validFrom, $0.noteId) > ($1.validFrom, $1.noteId) }
        let names = Dictionary(try await engine.store.people().map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let corrected = try await memory.versionsYouCorrected()
        var items: [Item] = []
        for n in notes {
            let byYou = n.changedBy == .you || corrected.contains("\(n.noteId) \(n.validFrom)")
            items.append(Item(note: n, about: n.personId.flatMap { names[$0] } ?? "Household", link: try await linkName(n.link),
                              from: Self.from(n, byYou: byYou), chat: Self.chat(n.source), byYou: byYou))
        }
        return items
    }

    /// Harsh's new wording for a note, from today: the old wording is kept as history and his starts, marked "edited by
    /// you on the page". An empty why or why-not keeps the old one. Checked first, as the agent's saves are; a refusal
    /// changes nothing and says why.
    public func edit(_ noteId: Int, wording: String, why: String? = nil, whyNot: String? = nil) async throws {
        let memory = try memory()
        let text = try MemoryStore.checked(wording)
        let why = try Self.blankAsNil(why).map(MemoryStore.checked), whyNot = try Self.blankAsNil(whyNot).map(MemoryStore.checked)
        try await check.check(wording: text, why: why, whyNot: whyNot, origin: .page)
        try await memory.change(noteId, to: text, details: NoteDetails(why: why, whyNot: whyNot), source: "page", by: .you, on: today())
    }

    /// Harsh fixing a mistake: the wording is replaced, not closed, so it never shows as something once true. The wrong
    /// wording stays in the note's list of fixes, with who and when, so the agent never saves it again.
    public func fix(_ noteId: Int, wording: String) async throws {
        let memory = try memory()
        let text = try MemoryStore.checked(wording)
        try await check.check(wording: text, origin: .page)
        try await memory.correct(noteId, to: text, on: today())
    }

    /// The real delete, after Harsh's "Remove for good?": every version and edit goes, with the clean-up and fingerprint
    /// that stop it coming back.
    public func remove(_ noteId: Int) async throws {
        try await memory().forget(noteId)
    }

    static func blankAsNil(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// Where a note came from, in words.
    static func from(_ n: MemoryNote, byYou: Bool) -> String {
        let day = Dates.short(n.validFrom)
        switch n.source.split(separator: ":").first.map(String.init) ?? n.source {
        case "page": return "Edited by you on the page, \(day)"
        case "chat": return byYou ? "From a chat, \(day), fixed by you" : "From a chat, \(day)"
        case "daily": return "From the daily run, \(day)"
        case "document": return "From a document, \(day)"
        case "email": return "From an email, \(day)"
        default: return day
        }
    }

    static func chat(_ source: String) -> Int? {
        guard source.hasPrefix("chat:") else { return nil }
        return Int(source.dropFirst(5))
    }

    /// The name of what a note points at. Goals have no pages yet, so they aren't named.
    func linkName(_ link: NoteLink?) async throws -> String? {
        guard let link else { return nil }
        struct Row: Decodable { let name: String? }
        let sql: String
        switch link.kind {
        case .holding: sql = "select name from holdings where id = $1"
        case .account: sql = "select institution || ' account' as name from accounts where id = $1"
        case .property: sql = "select name from properties where id = $1"
        case .goal: return nil
        }
        return try await engine.store.db.row(Row.self, sql, [.int(link.id)])?.name
    }
}
