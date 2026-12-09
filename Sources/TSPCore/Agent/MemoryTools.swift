import Foundation

/// The assistant's memory tools that only read (memory step 2a), given to the assistant with the tools that write
/// (Assistant.standardTools). Both answer from the Mac; nothing here writes. Like the other read tools they aren't in
/// Claude's strict mode: the request's limit on optional fields across strict tools is kept for the change tools, and
/// the app checks every input itself.
public enum MemoryTools {
    public static let read: [AgentTool] = [lookBack, searchPastChats]

    struct MemoryOff: LocalizedError {
        var errorDescription: String? { "Memory is off right now, so there is nothing to look back at." }
    }

    static func date(_ description: String) -> JSONValue { ["type": "string", "format": "date", "description": .string(description)] }

    /// Tool answers never carry an email address (CLAUDE.md: never the email addresses the app keeps), so every one is hidden.
    static let email = EmailPattern.hiding
    static func clean(_ text: String) -> String {
        email.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "[email address]")
    }

    // MARK: look_back

    static let lookBack = AgentTool(
        name: "look_back",
        description: """
        Look back in the notes the app keeps for you. Elsewhere you see only each note's current wording; this shows the \
        past. note_history: one note's versions and edits, oldest first (each edit says what it changed, with the old \
        and new values, and who made it). true_on: the notes that were true on one day. changes: the notes that \
        started, stopped being true, were reworded (new wording) or had their details changed (the same wording with a \
        new reason, kind, link or day to look again) between two days, with the old and new values. Each version is \
        true from true_from until the day before no_longer_true_from. Notes about one person come with the whole \
        household's.
        """,
        inputSchema: ToolSchema.object([
            "what": ToolSchema.choice(["note_history", "true_on", "changes"], "What to look back at."),
            "note_id": ToolSchema.integer("For note_history: the note's number."),
            "date": date("For true_on: the day, YYYY-MM-DD. Leave out for today."),
            "from": date("For changes: the first day, YYYY-MM-DD."),
            "to": date("For changes: the last day, YYYY-MM-DD. Leave out for today."),
            "person": ToolSchema.text("For true_on and changes: whose notes, a person's label or name from the family. Leave out for everyone."),
            "limit": ToolSchema.integer("Most notes or changes to list (1 to 100, default 30). The count always covers them all."),
        ], required: ["what"])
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
            // A change ends the old version on the day the new one starts: that is one entry, "reworded" when the wording
            // differs and "details changed" when only the reason, kind, link or day to look again does.
            let key = { (c: MemoryChange) in "\(c.day) \(c.version.noteId)" }
            let ended = Dictionary(list.filter { $0.what == "ended" }.map { (key($0), $0.version) }, uniquingKeysWith: { a, _ in a })
            let started = Set(list.filter { $0.what == "started" }.map(key))
            var entries: [JSONValue] = []
            for change in list where !(change.what == "ended" && started.contains(key(change))) {
                guard case .object(var o) = note(change.version, names) else { continue }
                o["day"] = .string(change.day)
                o["what"] = .string(change.what)
                if change.what == "started", let old = ended[key(change)] {
                    o["what"] = .string(old.body == change.version.body ? "details changed" : "reworded")
                    o["changed"] = changed(old, change.version)
                }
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

    /// One logged edit: when, by whom and what was done. A change or correction gives the old and new value of each
    /// field it changed; a new note gives its wording; ending a note can touch several versions, so its wordings come as
    /// a list.
    static func edit(_ e: MemoryEdit) -> JSONValue {
        var o: [String: JSONValue] = ["day": .string(String(e.at.prefix(10))), "by": .text(e.who.map { $0 == .you ? "user" : "assistant" }),
                                      "action": .string(e.action)]
        if let before = version(e.before), let after = version(e.after) {
            o["changed"] = changed(before, after)
        } else if let after = version(e.after) {
            o["wording"] = .string(clean(after.body))
        } else {
            func wordings(_ v: JSONValue?) -> JSONValue {
                guard case .array(let a)? = v else { return .null }
                return .array(a.compactMap { $0["body"]?.string.map { .string(clean($0)) } })
            }
            o["old_wording"] = wordings(e.before)
            o["new_wording"] = wordings(e.after)
        }
        return .object(o)
    }

    /// A version as the edit list keeps it (one JSON object), read back as a note; nil for anything else.
    static func version(_ v: JSONValue?) -> MemoryNote? {
        guard case .object? = v, let data = try? JSONEncoder().encode(v) else { return nil }
        return try? DB.decoder.decode(MemoryNote.self, from: data)
    }

    /// The old and new value of each field that differs between two versions of a note.
    static func changed(_ old: MemoryNote, _ new: MemoryNote) -> JSONValue {
        var out: [String: JSONValue] = [:]
        func field(_ name: String, _ a: JSONValue, _ b: JSONValue) { if a != b { out[name] = ["old": a, "new": b] } }
        func link(_ l: NoteLink?) -> JSONValue { l.map { ["kind": .string($0.kind.rawValue), "id": .int($0.id)] } ?? .null }
        field("wording", .string(clean(old.body)), .string(clean(new.body)))
        field("kind", .string(old.kind.rawValue), .string(new.kind.rawValue))
        field("why", .text(old.why.map(clean)), .text(new.why.map(clean)))
        field("why_not", .text(old.whyNot.map(clean)), .text(new.whyNot.map(clean)))
        field("points_at", link(old.link), link(new.link))
        field("look_again_on", .text(old.lookAgainOn), .text(new.lookAgainOn))
        return .object(out)
    }

    // MARK: search_past_chats

    static let searchPastChats = AgentTool(
        name: "search_past_chats",
        description: """
        Search your earlier chats with the user by words, for example to find what was said about a loan or a plan. It \
        leaves out the chat you are in. It \
        searches the questions and your written answers, not tool answers. Gives each matching chat's number, title, the \
        day of the best match and a short piece of it, best first. Words match exactly (loan doesn't find loans), so try \
        other forms when nothing comes back. Words in quotes match as a phrase; a word after a minus sign is left out.
        """,
        inputSchema: ToolSchema.object([
            "words": ToolSchema.text("What to look for, for example: car loan, or \"Riya's PPF\"."),
            "limit": ToolSchema.integer("Most chats to list (1 to 20, default 10)."),
        ], required: ["words"])
    ) { input, ctx in
        guard let words = try input.string("words") else { throw ToolError.badInput("words is needed: what to look for") }
        guard words.count <= ChatSearch.maxWords else { throw ToolError.badInput("words can be at most \(ChatSearch.maxWords) characters") }
        let limit = try input.int("limit", default: 10, range: 1...ChatSearch.maxResults)
        let hits = try await ChatSearch.find(words, limit: limit, excluding: ctx.chat, in: ctx.store.db)
        // A chat that had words from the web passes the mark on (its questions and answers may quote them), read by the
        // same rule as the chat itself (`WebNews.marked`).
        struct Saved: Decodable { let role: String; let content: String }
        var marked = false
        for chat in Set(hits.map(\.chatId)) where !marked {
            // Each saved message's blocks, read leniently (a message saved as plain words is one text block), so an odd row
            // never stops a search.
            let rows = try await ctx.store.db.rows(Saved.self, "select role, content::text as content from chat_messages where chat_id = $1 order by seq", [.int(chat)])
            marked = WebNews.marked(rows.map { r in
                let value = JSONValue.parse(r.content)
                return ChatMessage(role: r.role, content: value?.array ?? [["type": "text", "text": .string(value?.string ?? r.content)]])
            })
        }
        // Addresses are hidden before a snippet is shortened, so a cut can't leave part of one behind.
        var out: [String: JSONValue] = ["words": .string(words), "count": .int(hits.count), "chats": .array(hits.map {
            ["chat_id": .int($0.chatId), "title": .text($0.title.map(clean)), "day": .string($0.date), "snippet": .string(String(clean($0.snippet).prefix(240)))]
        })]
        if marked { out[WebNews.key] = true }
        return .object(out)
    }
}
