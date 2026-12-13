import Foundation

/// The sample family's news, all made up and all on the Mac: a made-up exchange feed about two of its shares, quiet
/// other feeds, and a stand-in for Haiku and Sonnet. Nothing goes online and nothing is spent.
public struct DemoNewsFetcher: NewsFetcher {
    public init() {}

    public func get(_ url: URL) async throws -> Data {
        guard url.host == "www.bseindia.com" else { return Data(Self.quiet.utf8) }
        return Data(Self.exchange.utf8)
    }

    static let quiet = #"<?xml version="1.0"?><rss version="2.0"><channel><title>Made-up quiet feed</title></channel></rss>"#
    static let exchange = """
    <?xml version="1.0"?><rss version="2.0"><channel><title>Made-up exchange feed for the sample family</title>
    <item><title>Infosys Ltd - Made-up: record date for an interim dividend</title><link>https://example.com/sample/infosys-dividend</link>
    <description>A made-up announcement for the sample family.</description></item>
    <item><title>HDFC Bank Ltd - Made-up: board meeting to consider results</title><link>https://example.com/sample/hdfc-bank-results</link>
    <description>A made-up announcement for the sample family.</description></item>
    <item><title>Unrelated Made-up Industries Ltd - Allotment</title><link>https://example.com/sample/unrelated</link></item>
    </channel></rss>
    """
}

/// A stand-in for the news sorter and the brief writer: it reads the items in the request and answers in the same
/// fixed shapes Claude would, so the sample family's cards look real.
struct DemoNewsCall: ClaudeCall {
    func send(_ body: JSONValue) async throws -> StreamCollector.Answer {
        let content = body["messages"]?.array?.first?["content"]?.string ?? ""
        let given = JSONValue.parse(content)
        let text: String
        if body["model"]?.string == ModelMix.haiku.id {
            let items: [JSONValue] = (given?.array ?? []).map { item in
                let title = item["title"]?.string ?? ""
                let dividend = title.lowercased().contains("dividend")
                return ["id": item["id"] ?? .null, "relevant": .bool(item["about"]?.string != nil),
                        "kind": .string(dividend ? "dividend" : title.lowercased().contains("result") ? "results" : "other"),
                        "importance": .number(dividend ? 8 : 5), "plain_line": .string("Made-up: " + title)]
            }
            text = JSONValue.object(["items": .array(items)]).encodedString()
        } else {
            let items = given?["items"]?.array ?? []
            let lines: [JSONValue] = items.prefix(4).map { ["text": .string($0["line"]?.string ?? $0["title"]?.string ?? ""), "items": .array([$0["id"] ?? .null])] }
            text = JSONValue.object(["headline": .string("Today's news: \(items.count) thing\(items.count == 1 ? "" : "s") about what you own"),
                                     "lines": .array(lines)]).encodedString()
        }
        return StreamCollector.Answer(text: text, usage: TokenUsage(), model: "stand-in", stopReason: "end_turn")
    }
}

extension DailyNews {
    /// The sample family's run: made-up feeds and the stand-in, so it works offline and costs nothing.
    public static func sample(db: SQLRunner) -> DailyNews {
        DailyNews(db: db, call: DemoNewsCall(), feeds: NewsFeeds(db: db, fetcher: DemoNewsFetcher(), pause: 0))
    }
}

/// A stand-in for the research room, for the sample family: it answers on the Mac in the shape Claude's web search
/// answers in (text with citations, the search results, the searches made), all made up. Nothing goes online.
struct DemoResearchCall: ResearchCall {
    func send(_ body: JSONValue) async throws -> JSONValue {
        let content = body["messages"]?.array?.first?["content"]?.string ?? ""
        let names = JSONValue.parse(content)?["names"]?.array?.compactMap(\.string) ?? []
        let name = names.first ?? "the item"
        let slug = name.lowercased().filter { $0.isLetter || $0.isNumber }
        let url = "https://example.com/sample/\(slug)-news"
        let title = "Made-up: \(name) news for the sample family"
        let wider = JSONValue.parse(content)?["wider_web"]?.array?.first?["title"]?.string.map { " \($0). [W1]" } ?? ""
        return [
            "model": "stand-in", "stop_reason": "end_turn",
            "content": [
                ["type": "server_tool_use", "id": "srvtoolu_demo", "name": "web_search", "input": ["query": .string(name)]],
                ["type": "web_search_tool_result", "tool_use_id": "srvtoolu_demo",
                 "content": [["type": "web_search_result", "url": .string(url), "title": .string(title), "page_age": "today"]]],
                ["type": "text", "text": .string("Made-up for the sample family: \(name) announced its quarterly results this week.\(wider)"),
                 "citations": [["type": "web_search_result_location", "url": .string(url), "title": .string(title), "cited_text": "Made-up results."]]],
            ],
            "usage": ["input_tokens": 0, "output_tokens": 0, "server_tool_use": ["web_search_requests": 0]],
        ]
    }
}

/// A stand-in for Firecrawl, for the sample family: one made-up headline in the shape its news search answers in. Nothing
/// goes online, and any made-up key typed in the sample's Settings works.
struct DemoWiderCall: WiderCall {
    func send(_ body: JSONValue, key: String) async throws -> JSONValue {
        let query = body["query"]?.string ?? ""
        return ["success": true, "creditsUsed": 2, "data": ["news": [
            ["title": .string("Made-up headline for \(query)"), "url": "https://example.org/sample/wider-news", "date": "2 days ago", "snippet": "Made up."],
        ]]]
    }
}
