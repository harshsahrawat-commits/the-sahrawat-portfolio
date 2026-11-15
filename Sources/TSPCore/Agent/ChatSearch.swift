import Foundation

/// One past chat that matches a search: its title, the day of the best-matching message (India time) and a short piece
/// of that message (at most 20 words).
public struct ChatSearchHit: Codable, Equatable, Sendable {
    public var chatId: Int, title: String?, date: String, snippet: String
}

/// Searches past chats by words, on the Mac, with PostgreSQL full-text search. Only the questions and the assistant's
/// written answers are searched: tool answers (which carry figures from the app) and the assistant's thinking are left
/// out. One query for both the assistant's search_past_chats tool and the Your Chats sidebar's search box.
public enum ChatSearch {
    public static let maxResults = 20
    public static let maxWords = 200

    /// Chats whose questions or answers hold the words, best match first, at most `limit` (1 to 20). Words in quotes
    /// match as a phrase, "or" offers a choice and a word after a minus sign is left out; any other text is taken as
    /// plain words, so a search never fails on its wording.
    /// `excluding` leaves one chat out: the assistant's own search skips the chat it is answering.
    public static func find(_ words: String, limit: Int = 10, excluding chat: Int? = nil, in db: SQLRunner) async throws -> [ChatSearchHit] {
        let words = String(words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWords))
        guard !words.isEmpty else { return [] }
        return try await db.rows(ChatSearchHit.self, sql, [.text(words), .int(min(max(limit, 1), maxResults)), .opt(chat)])
    }

    static let sql = """
    with query as (select websearch_to_tsquery('simple', $1) as tq),
    messages as (
      select cm.chat_id, cm.created_at,
        case jsonb_typeof(cm.content)
          when 'string' then cm.content #>> '{}'
          when 'array' then (select string_agg(b->>'text', ' ') from jsonb_array_elements(cm.content) b where b->>'type' = 'text')
        end as body
      from chat_messages cm where cm.role in ('user', 'assistant') and ($3::int is null or cm.chat_id <> $3::int)
    ),
    best as (
      select distinct on (m.chat_id) m.chat_id, m.created_at, m.body, ts_rank(to_tsvector('simple', m.body), query.tq) as rank
      from messages m, query where m.body is not null and to_tsvector('simple', m.body) @@ query.tq
      order by m.chat_id, rank desc, m.created_at desc
    )
    select c.id as chat_id, c.title, to_char(b.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD') as date,
           ts_headline('simple', b.body, query.tq, 'MaxWords=20, MinWords=6, MaxFragments=1, StartSel="", StopSel=""') as snippet
    from best b join chats c on c.id = b.chat_id, query
    order by b.rank desc, b.created_at desc
    limit $2
    """
}

extension Store {
    /// Past chats matching the words, best first: the same search the assistant's search_past_chats tool uses.
    public func searchChats(_ words: String, limit: Int = 10) async throws -> [ChatSearchHit] {
        try await ChatSearch.find(words, limit: limit, in: db)
    }
}
