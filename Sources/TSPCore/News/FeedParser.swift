import Foundation

/// One item of a news feed: an announcement, a press release or a story.
public struct FeedItem: Equatable, Sendable {
    public var title: String
    public var link: String
    public var published: Date?
    public var summary: String
}

/// Reads an RSS 2.0 or Atom feed, as BSE, NSE, SEBI, RBI, Mint, Economic Times and Google News publish them. Anything
/// in a feed is reading material only: titles and summaries are kept as plain text, with tags taken out.
public enum FeedParser {
    public static func parse(_ data: Data) -> [FeedItem] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        return reader.items.filter { !$0.title.isEmpty && !$0.link.isEmpty }
    }

    final class Reader: NSObject, XMLParserDelegate {
        var items: [FeedItem] = []
        private var current: [String: String]?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let tag = name.lowercased()
            if tag == "item" || tag == "entry" { current = [:] }
            // Atom gives its link as an attribute.
            if tag == "link", current != nil, let href = attributes["href"], current?["link"] == nil { current?["link"] = href }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let tag = name.lowercased()
            guard current != nil else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch tag {
            case "title", "pubdate", "published", "updated", "description", "summary", "guid":
                if current?[tag] == nil, !value.isEmpty { current?[tag] = value }
            case "link":
                if current?["link"] == nil, !value.isEmpty { current?["link"] = value }
            case "item", "entry":
                if let c = current {
                    let link = c["link"] ?? (c["guid"].flatMap { $0.hasPrefix("http") ? $0 : nil } ?? "")
                    items.append(FeedItem(title: FeedParser.plain(c["title"] ?? "", limit: 300), link: link,
                                          published: FeedParser.date(c["pubdate"] ?? c["published"] ?? c["updated"]),
                                          summary: FeedParser.plain(c["description"] ?? c["summary"] ?? "", limit: 600)))
                }
                current = nil
            default: break
            }
            text = ""
        }
    }

    /// Plain text: tags and common entities taken out, spaces collapsed, cut to `limit` characters.
    static func plain(_ s: String, limit: Int) -> String {
        // Entities first (with &amp; last, so nothing is decoded twice), then tags: HTML escaped in a feed comes out as
        // text, never as tags.
        var t = s
        for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: entity, with: char)
        }
        t = t.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return String(t.prefix(limit))
    }

    /// The date formats the feeds use: RSS's "Mon, 16 Nov 2026 10:00:00 +0530" (RBI leaves out the zone: India's time),
    /// Atom's ISO 8601, and the exchanges' own "16-Nov-2026 10:00:00".
    static func date(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if let d = iso.date(from: s) { return d }
        for f in formatters { if let d = f.date(from: s) { return d } }
        return nil
    }

    static let iso = ISO8601DateFormatter()
    /// Made once: a formatter is costly to make, and a feed can have a thousand items.
    static let formatters: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
                                              "dd MMM yyyy HH:mm:ss Z", "dd-MMM-yyyy HH:mm:ss", "dd-MMM-yyyy", "yyyy-MM-dd HH:mm:ss",
                                              "EEE, dd MMM yyyy HH:mm Z", "EEE, dd MMM yyyy HH:mm:ss"].map { format in
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Kolkata")
        f.dateFormat = format
        return f
    }
}
