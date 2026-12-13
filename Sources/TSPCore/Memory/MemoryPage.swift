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

    public struct MemoryOff: LocalizedError {
        public var errorDescription: String? { "Memory is off right now, so notes can't be shown or changed." }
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
        return try await described(notes)
    }

    /// The notes true today that point at one holding, account or property, anyone's, newest first: the "Why" box on its
    /// page (memory step 3b).
    public func linked(to link: NoteLink) async throws -> [Item] {
        try await described(try await memory().current(on: today()).filter { $0.link == link })
    }

    /// The notes as the page shows them, newest first by the day their wording started.
    func described(_ notes: [MemoryNote]) async throws -> [Item] {
        let memory = try memory()
        var notes = notes
        notes.sort { ($0.validFrom, $0.noteId) > ($1.validFrom, $1.noteId) }
        let names = Dictionary(try await engine.store.people().map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        let corrected = try await memory.versionsYouCorrected()
        // A chat can be opened only while it is still there.
        var chats: Set<Int> = []
        for id in Set(notes.compactMap { Self.chat($0.source) }) where try await engine.store.db.scalarInt(
            "select count(*)::int from chats where id = $1", [.int(id)]) == 1 { chats.insert(id) }
        var items: [Item] = []
        for n in notes {
            let byYou = n.changedBy == .you || corrected.contains("\(n.noteId) \(n.validFrom)")
            items.append(Item(note: n, about: n.personId.flatMap { names[$0] } ?? "Household", link: try await linkName(n.link),
                              from: Self.from(n, byYou: byYou), chat: Self.chat(n.source).flatMap { chats.contains($0) ? $0 : nil }, byYou: byYou))
        }
        return items
    }

    /// Harsh's new wording for a note, from today: the old wording is kept as history and his starts, marked "edited by
    /// you on the page". An empty why or why-not keeps the old one. Checked first, as the agent's saves are; a refusal
    /// changes nothing and says why. `expected` is the note as the edit box opened on it: if it has changed, ended or gone
    /// since (the assistant still answering a question), nothing is written over it.
    public func edit(_ noteId: Int, wording: String, why: String? = nil, whyNot: String? = nil, expected: MemoryNote? = nil) async throws {
        let memory = try memory()
        let text = try MemoryStore.checked(wording)
        let why = try Self.blankAsNil(why).map(MemoryStore.checked), whyNot = try Self.blankAsNil(whyNot).map(MemoryStore.checked)
        let now = try await current(memory, noteId)
        // Checked here so no check is paid for, and again by the store as it writes.
        if let expected, now != expected { throw MemoryError.changedMeanwhile }
        // Nothing would change (an empty why keeps the old one): no new version, and no check paid.
        if let now, now.body == text, why == nil || why == now.why, whyNot == nil || whyNot == now.whyNot { return }
        try await check.check(wording: text, why: why, whyNot: whyNot, origin: .page)
        // Cancelled while it was checked (Cancel or the close button on the edit box): nothing is written.
        try Task.checkCancellation()
        try await memory.change(noteId, to: text, details: NoteDetails(why: why, whyNot: whyNot), source: "page", by: .you, on: today(), expected: expected)
    }

    /// Harsh fixing a mistake: the wording is replaced, not closed, so it never shows as something once true. The wrong
    /// wording stays in the note's list of fixes, with who and when, so the agent never saves it again.
    public func fix(_ noteId: Int, wording: String, expected: MemoryNote? = nil) async throws {
        let memory = try memory()
        let text = try MemoryStore.checked(wording)
        let now = try await current(memory, noteId)
        if let expected, now != expected { throw MemoryError.changedMeanwhile }
        // The same wording is no fix: nothing is written, and the note doesn't become Harsh's.
        if let now, now.body == text { return }
        try await check.check(wording: text, origin: .page)
        try Task.checkCancellation()
        try await memory.correct(noteId, to: text, on: today(), expected: expected)
    }

    /// The version true today, or else the latest.
    func current(_ memory: MemoryStore, _ noteId: Int) async throws -> MemoryNote? {
        let day = today()
        let versions = try await memory.history(noteId).versions
        return versions.first { $0.validFrom <= day && ($0.validUntil.map { day < $0 } ?? true) } ?? versions.last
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
        let origin: String
        switch n.source.split(separator: ":").first.map(String.init) ?? n.source {
        case "page": return "Edited by you on the page, \(day)"
        case "chat": origin = "From a chat, \(day)"
        case "daily": origin = "From the daily run, \(day)"
        case "document": origin = "From a document, \(day)"
        case "email": origin = "From an email, \(day)"
        default: origin = day
        }
        return byYou ? origin + ", fixed by you" : origin
    }

    static func chat(_ source: String) -> Int? {
        guard source.hasPrefix("chat:") else { return nil }
        return Int(source.dropFirst(5))
    }

    /// The name of what a note points at. Goals have no pages yet, so they aren't named.
    func linkName(_ link: NoteLink?) async throws -> String? { try await Self.linkName(link, db: engine.store.db) }

    /// The same, for the assistant's held note cards.
    static func linkName(_ link: NoteLink?, db: SQLRunner) async throws -> String? {
        guard let link else { return nil }
        struct Row: Decodable { let name: String? }
        let sql: String
        switch link.kind {
        case .holding: sql = "select name from holdings where id = $1"
        // Its own name, or its bank's, with the last four characters of its number, so two accounts at one bank differ.
        case .account: sql = "select coalesce(nullif(name, ''), institution || ' account') || coalesce(' ••' || right(number, 4), '') as name from accounts where id = $1"
        case .property: sql = "select name from properties where id = $1"
        case .goal: return nil
        }
        return try await db.row(Row.self, sql, [.int(link.id)])?.name
    }
}
