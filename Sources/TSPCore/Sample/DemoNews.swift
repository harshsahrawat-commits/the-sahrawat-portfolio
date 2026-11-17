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
