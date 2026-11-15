import Foundation

/// The assistant's memory tools that only read (memory step 2a). They are not given to the assistant yet: memory step 2
/// registers them, with the tools that save, change and forget notes, once the assistant's engine has merged. Both
/// answer from the Mac; nothing here writes.
public enum MemoryTools {
    public static let read: [AgentTool] = [lookBack, searchPastChats]

    struct MemoryOff: LocalizedError {
        var errorDescription: String? { "Memory is off right now, so there is nothing to look back at." }
    }

    static func date(_ description: String) -> JSONValue { ["type": "string", "format": "date", "description": .string(description)] }

    /// Tool answers never carry an email address (CLAUDE.md: never the email addresses the app keeps), so every one is hidden.
    static let email = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}"#, options: [.caseInsensitive])
    static func clean(_ text: String) -> String {
        email.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[email address]")
    }

    // MARK: look_back

    static let lookBack = AgentTool(
        name: "look_back",
        description: """
        Look back in the notes the app keeps for you. Elsewhere you see only each note's current wording; this shows the \
        past. note_history: one note's versions and edits, oldest first (its earlier wordings, and who changed them). \
        true_on: the notes that were true on one day. changes: the notes that started, were reworded or stopped being \
        true between two days. Each version is true from true_from until the day before no_longer_true_from. Notes \
        about one person come with the whole household's.
        """,
        inputSchema: ToolSchema.object([
            "what": ToolSchema.choice(["note_history", "true_on", "changes"], "What to look back at."),
            "note_id": ToolSchema.integer("For note_history: the note's number."),
            "date": date("For true_on: the day, YYYY-MM-DD. Leave out for today."),
            "from": date("For changes: the first day, YYYY-MM-DD."),
            "to": date("For changes: the last day, YYYY-MM-DD. Leave out for today."),
            "person": ToolSchema.text("For true_on and changes: whose notes, a person's label or name from the family. Leave out for everyone."),
            "limit": ToolSchema.integer("Most notes or changes to list (1 to 100, default 30). The count always covers them all."),
        ], required: ["what"]),
        strict: true
    ) { input, ctx in
        guard let memory = ctx.engine.memory else { throw MemoryOff() }
        let names = try await ReadTools.names(ctx)
        switch try input.choice("what", ["note_history", "true_on", "changes"]) {
        case "note_history":
            guard let n = try input.number("note_id") else { throw ToolError.badInput("note_history needs note_id, the note's number") }
            guard n == n.rounded(), n >= 1, n <= 1e12 else { throw ToolError.badInput("note_id must be a note's number") }
            let history = try await memory.history(Int(n))
            guard !history.versions.isEmpty else { throw ToolError.badInput("There is no note \(Int(n)).") }
            return ["note_id": .int(Int(n)), "versions": .array(history.versions.map { note($0, names) }), "edits": .array(history.edits.map(edit))]
        case "true_on":
            let day = try input.date("date") ?? ctx.today
            let limit = try input.int("limit", default: 30, range: 1...100)
            let who = try await ReadTools.person(input, ctx)
            let notes = try await memory.trueOn(day, person: who?.id)
            return ["date": .string(day), "for": .string(who?.label ?? "Everyone"), "count": .int(notes.count),
                    "notes": .array(notes.prefix(limit).map { note($0, names) })]
        case "changes":
            guard let from = try input.date("from") else { throw ToolError.badInput("changes needs from, a day like 2026-01-01") }
            let to = try input.date("to") ?? ctx.today
            guard from <= to else { throw ToolError.badInput("from must be on or before to") }
            let limit = try input.int("limit", default: 30, range: 1...100)
            let who = try await ReadTools.person(input, ctx)
            let list = try await memory.changes(from: from, to: to)
                .filter { who == nil || $0.version.personId == nil || $0.version.personId == who?.id }
            // A new wording ends the old version on the day the new one starts: that is one "reworded" entry.
            let key = { (c: MemoryChange) in "\(c.day) \(c.version.noteId)" }
            let ended = Dictionary(list.filter { $0.what == "ended" }.map { (key($0), $0.version.body) }, uniquingKeysWith: { a, _ in a })
            let started = Set(list.filter { $0.what == "started" }.map(key))
            var entries: [JSONValue] = []
            for change in list where !(change.what == "ended" && started.contains(key(change))) {
                guard case .object(var o) = note(change.version, names) else { continue }
                o["day"] = .string(change.day)
                o["what"] = .string(change.what)
                if change.what == "started", let old = ended[key(change)] { o["what"] = "reworded"; o["old_wording"] = .string(clean(old)) }
                entries.append(.object(o))
            }
            return ["from": .string(from), "to": .string(to), "for": .string(who?.label ?? "Everyone"), "count": .int(entries.count),
                    "changes": .array(Array(entries.prefix(limit)))]
        default:
            throw ToolError.badInput("what is needed: note_history, true_on or changes")
        }
    }

    /// One version of a note as the assistant reads it. "user" is the person using the app.
    static func note(_ n: MemoryNote, _ names: [Int: String]) -> JSONValue {
        var o: [String: JSONValue] = [
            "note_id": .int(n.noteId), "kind": .string(n.kind.rawValue), "wording": .string(clean(n.body)),
            "about": .string(n.personId.flatMap { names[$0] } ?? "the whole household"),
            "true_from": .string(n.validFrom), "no_longer_true_from": .text(n.validUntil),
            "written_by": .string(n.changedBy == .you ? "user" : "assistant"),
        ]
        if let why = n.why { o["why"] = .string(clean(why)) }
        if let whyNot = n.whyNot { o["why_not"] = .string(clean(whyNot)) }
        if let link = n.link { o["points_at"] = ["kind": .string(link.kind.rawValue), "id": .int(link.id)] }
        if let day = n.lookAgainOn { o["look_again_on"] = .string(day) }
        return .object(o)
    }

    /// One logged edit: when, by whom, what was done, and the wording before and after. Ending a note can touch several
    /// versions, so its wordings come as a list.
    static func edit(_ e: MemoryEdit) -> JSONValue {
        func wording(_ v: JSONValue?) -> JSONValue {
            switch v {
            case .object(let o)?: return o["body"]?.string.map { .string(clean($0)) } ?? .null
            case .array(let a)?: return .array(a.compactMap { $0["body"]?.string.map { .string(clean($0)) } })
            default: return .null
            }
        }
        return ["day": .string(String(e.at.prefix(10))), "by": .text(e.who.map { $0 == .you ? "user" : "assistant" }), "action": .string(e.action),
                "old_wording": wording(e.before), "new_wording": wording(e.after)]
    }

    // MARK: search_past_chats

    static let searchPastChats = AgentTool(
        name: "search_past_chats",
        description: """
        Search your earlier chats with the user by words, for example to find what was said about a loan or a plan. It \
        searches the questions and your written answers, not tool answers. Gives each matching chat's number, title, the \
        day of the best match and a short piece of it, best first. Words match exactly (loan doesn't find loans), so try \
        other forms when nothing comes back. Words in quotes match as a phrase; a word after a minus sign is left out.
        """,
        inputSchema: ToolSchema.object([
            "words": ToolSchema.text("What to look for, for example: car loan, or \"Riya's PPF\"."),
            "limit": ToolSchema.integer("Most chats to list (1 to 20, default 10)."),
        ], required: ["words"]),
        strict: true
    ) { input, ctx in
        guard let words = try input.string("words") else { throw ToolError.badInput("words is needed: what to look for") }
        guard words.count <= ChatSearch.maxWords else { throw ToolError.badInput("words can be at most \(ChatSearch.maxWords) characters") }
        let limit = try input.int("limit", default: 10, range: 1...ChatSearch.maxResults)
        let hits = try await ChatSearch.find(words, limit: limit, in: ctx.store.db)
        // Addresses are hidden before a snippet is shortened, so a cut can't leave part of one behind.
        return ["words": .string(words), "count": .int(hits.count), "chats": .array(hits.map {
            ["chat_id": .int($0.chatId), "title": .text($0.title.map(clean)), "day": .string($0.date), "snippet": .string(String(clean($0.snippet).prefix(240)))]
        })]
    }
}
