import Foundation

/// A parsed email: who sent it, the subject, readable text, and its file attachments.
public struct MailMessage: Sendable {
    public struct Attachment: Sendable {
        public var fileName: String
        public var mimeType: String
        public var data: Data
    }
    public var from: String
    public var fromAddress: String
    public var subject: String
    public var date: Date?
    public var messageId: String?
    public var text: String
    public var attachments: [Attachment]
}

/// Reads raw RFC 822 email (as fetched from Gmail or IMAP) on the Mac.
public enum MIME {
    public static func parse(_ data: Data) -> MailMessage {
        let (headers, body) = splitHeaders(data)
        var texts: [(String, String)] = []   // (mime, text)
        var attachments: [MailMessage.Attachment] = []
        walk(headers: headers, body: body, texts: &texts, attachments: &attachments, depth: 0)
        let plain = texts.first { $0.0 == "text/plain" }?.1
        let html = texts.first { $0.0 == "text/html" }?.1
        let text = (plain?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? plain : html.map(HTMLText.strip)) ?? ""
        let from = decodeWords(headers["from"] ?? "")
        return MailMessage(from: from, fromAddress: address(from), subject: decodeWords(headers["subject"] ?? ""),
                           date: parseDate(headers["date"]), messageId: headers["message-id"], text: text, attachments: attachments)
    }

    /// Header block only (for the sender scan).
    public static func parseHeaders(_ data: Data) -> (from: String, address: String, subject: String, date: Date?) {
        let (h, _) = splitHeaders(data)
        let from = decodeWords(h["from"] ?? "")
        return (from, address(from), decodeWords(h["subject"] ?? ""), parseDate(h["date"]))
    }

    /// "Name <a@b.com>" -> "a@b.com"
    public static func address(_ from: String) -> String {
        if let l = from.lastIndex(of: "<"), let r = from.lastIndex(of: ">"), l < r {
            return String(from[from.index(after: l)..<r]).trimmingCharacters(in: .whitespaces).lowercased()
        }
        return from.trimmingCharacters(in: CharacterSet(charactersIn: " \"")).lowercased()
    }

    public static func displayName(_ from: String) -> String {
        if let l = from.lastIndex(of: "<") {
            let n = from[..<l].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            if !n.isEmpty { return n }
        }
        return address(from)
    }

    static func parseDate(_ s: String?) -> Date? {
        guard var s else { return nil }
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]) }
        s = s.trimmingCharacters(in: .whitespaces)
        for f in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z", "EEE, d MMM yyyy HH:mm:ss zzz"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    // MARK: - Structure

    static func splitHeaders(_ data: Data) -> ([String: String], Data) {
        let crlf = Data("\r\n\r\n".utf8), lf = Data("\n\n".utf8)
        var headerEnd = data.count, bodyStart = data.count
        if let r = data.range(of: crlf) { headerEnd = r.lowerBound; bodyStart = r.upperBound }
        if let r = data.range(of: lf), r.lowerBound < headerEnd { headerEnd = r.lowerBound; bodyStart = r.upperBound }
        let headerText = String(decoding: data[data.startIndex..<headerEnd], as: UTF8.self)
        var headers: [String: String] = [:]
        var currentKey: String?
        for rawLine in headerText.components(separatedBy: "\n") {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if let first = line.first, first == " " || first == "\t", let k = currentKey {
                headers[k, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if headers[k] == nil { headers[k] = v }
                currentKey = k
            }
        }
        return (headers, bodyStart < data.count ? Data(data[bodyStart...]) : Data())
    }

    /// Splits "type/sub; a=b; c="d"" into the type and its parameters (RFC 2231 names included).
    static func params(_ value: String) -> (String, [String: String]) {
        var parts: [String] = []
        var cur = "", inQuote = false
        for ch in value {
            if ch == "\"" { inQuote.toggle(); cur.append(ch) }
            else if ch == ";" && !inQuote { parts.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        parts.append(cur)
        let type = parts.first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        var out: [String: String] = [:]
        var continued: [String: [(Int, String)]] = [:]
        for p in parts.dropFirst() {
            guard let eq = p.firstIndex(of: "=") else { continue }
            var k = p[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var v = p[p.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 { v = String(v.dropFirst().dropLast()) }
            var extended = false
            if k.hasSuffix("*") { k.removeLast(); extended = true }
            if extended, let q = v.range(of: "''") {
                v = String(v[q.upperBound...]).removingPercentEncoding ?? v
            }
            if let star = k.firstIndex(of: "*"), let n = Int(k[k.index(after: star)...]) {
                continued[String(k[..<star]), default: []].append((n, v))
            } else {
                out[k] = v
            }
        }
        for (k, pieces) in continued { out[k] = pieces.sorted { $0.0 < $1.0 }.map(\.1).joined() }
        return (type, out)
    }

    static func walk(headers: [String: String], body: Data, texts: inout [(String, String)],
                     attachments: inout [MailMessage.Attachment], depth: Int) {
        guard depth < 8 else { return }
        let (type, p) = params(headers["content-type"] ?? "text/plain")
        if type.hasPrefix("multipart/"), let boundary = p["boundary"] {
            for part in split(body, boundary: boundary) {
                let (h, b) = splitHeaders(part)
                walk(headers: h, body: b, texts: &texts, attachments: &attachments, depth: depth + 1)
            }
            return
        }
        if type == "message/rfc822" {
            let (h, b) = splitHeaders(body)
            walk(headers: h, body: b, texts: &texts, attachments: &attachments, depth: depth + 1)
            return
        }
        let decoded = decodeBody(body, encoding: headers["content-transfer-encoding"]?.lowercased() ?? "7bit")
        let (disposition, dp) = params(headers["content-disposition"] ?? "")
        let fileName = decodeWords(dp["filename"] ?? p["name"] ?? "")
        let isText = type == "text/plain" || type == "text/html"
        if isText && disposition != "attachment" && fileName.isEmpty {
            texts.append((type, decodeCharset(decoded, charset: p["charset"])))
        } else if !fileName.isEmpty || disposition == "attachment" {
            attachments.append(.init(fileName: fileName.isEmpty ? "attachment" : fileName, mimeType: type, data: decoded))
        }
    }

    static func split(_ body: Data, boundary: String) -> [Data] {
        let marker = Data(("--" + boundary).utf8)
        var parts: [Data] = []
        var searchStart = body.startIndex
        var starts: [Range<Data.Index>] = []
        while let r = body.range(of: marker, in: searchStart..<body.endIndex) {
            starts.append(r)
            searchStart = r.upperBound
        }
        for (i, r) in starts.enumerated() {
            var s = r.upperBound
            if body[s...].starts(with: Data("--".utf8)) { break }
            if body[s...].starts(with: Data("\r\n".utf8)) { s += 2 } else if body[s...].starts(with: Data("\n".utf8)) { s += 1 }
            let e = i + 1 < starts.count ? starts[i + 1].lowerBound : body.endIndex
            guard s <= e else { continue }
            var part = body[s..<e]
            if part.hasSuffix(Data("\r\n".utf8)) { part = part.dropLast(2) } else if part.hasSuffix(Data("\n".utf8)) { part = part.dropLast(1) }
            parts.append(Data(part))
        }
        return parts
    }

    static func decodeBody(_ data: Data, encoding: String) -> Data {
        switch encoding {
        case "base64":
            let cleaned = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
            return Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable":
            return quotedPrintable(data)
        default:
            return data
        }
    }

    static func quotedPrintable(_ data: Data, underscoreIsSpace: Bool = false) -> Data {
        var out = Data()
        let bytes = [UInt8](data)
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b { case 48...57: return b - 48; case 65...70: return b - 55; case 97...102: return b - 87; default: return nil }
        }
        while i < bytes.count {
            let b = bytes[i]
            if b == 61 { // =
                if i + 1 < bytes.count && (bytes[i + 1] == 13 || bytes[i + 1] == 10) {
                    i += bytes[i + 1] == 13 && i + 2 < bytes.count && bytes[i + 2] == 10 ? 3 : 2
                    continue
                }
                if i + 2 < bytes.count, let h = hex(bytes[i + 1]), let l = hex(bytes[i + 2]) {
                    out.append(h << 4 | l); i += 3; continue
                }
            }
            out.append(underscoreIsSpace && b == 95 ? 32 : b)
            i += 1
        }
        return out
    }

    static func decodeCharset(_ data: Data, charset: String?) -> String {
        switch charset?.lowercased() {
        case "iso-8859-1", "latin1", "us-ascii": return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        case "windows-1252", "cp1252": return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        default: return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        }
    }

    /// Decodes =?UTF-8?B?...?= and =?UTF-8?Q?...?= words in headers.
    public static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        var lastWasWord = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            if !(lastWasWord && between.trimmingCharacters(in: .whitespaces).isEmpty) { out += between }
            let charset = ns.substring(with: m.range(at: 1))
            let enc = ns.substring(with: m.range(at: 2)).uppercased()
            let text = ns.substring(with: m.range(at: 3))
            let data = enc == "B" ? (Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data())
                                  : quotedPrintable(Data(text.utf8), underscoreIsSpace: true)
            out += decodeCharset(data, charset: charset)
            last = m.range.location + m.range.length
            lastWasWord = true
        }
        out += ns.substring(from: last)
        return out
    }
}

private extension Data {
    func hasSuffix(_ other: Data) -> Bool { count >= other.count && self[(endIndex - other.count)...].elementsEqual(other) }
}
