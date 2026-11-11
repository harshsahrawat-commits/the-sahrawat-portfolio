import Foundation

/// Text with personal details swapped for placeholders like [PERSON_1], [ACCT_2] or [HIDDEN_3].
/// `map` turns placeholders back into the real values, on the Mac only.
public struct Redaction: Sendable {
    public var text: String
    public var map: [String: String]

    static let tokenPattern = try! NSRegularExpression(pattern: #"\[[A-Z]+(?:_[A-Z]+)*_\d+(?:_\d+)?\]"#)

    /// Puts the real values back into a string that Claude returned.
    public func restore(_ s: String) -> String {
        guard s.contains("[") else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in Self.tokenPattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: m.range)
            guard let original = map[token] else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + original
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// Restores every string inside a JSON value.
    public func restore(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let s): return .string(restore(s))
        case .array(let a): return .array(a.map(restore))
        case .object(let o): return .object(o.mapValues(restore))
        default: return value
        }
    }
}

/// Cleans text before anything is sent to Claude. It works the safe way round: identifiers are replaced by
/// pattern (emails, UPI ids, PAN, card, Aadhaar, account and phone numbers), family names are replaced, and then
/// every remaining word that is not on the known-safe list (SafeWords) is replaced too. Names, addresses,
/// payees and places therefore never go out, even in layouts nobody has seen. Numbers, dates, amounts and
/// money words stay, and no line is ever removed, so every transaction still reaches the reader.
public final class Redactor {
    public struct FamilyMember: Sendable {
        public var personId: Int
        public var name: String
        public init(personId: Int, name: String) { self.personId = personId; self.name = name }
    }

    private let family: [FamilyMember]
    private var map: [String: String] = [:]      // token -> original
    private var reverse: [String: String] = [:]  // kind + normalised original -> token
    private var counters: [String: Int] = [:]

    public init(family: [FamilyMember]) { self.family = family }

    /// The first four letters of Indian bank IFSC codes, so bank names in narrations stay readable.
    static let bankCodes: Set<String> = ["HDFC", "ICIC", "SBIN", "PUNB", "YESB", "UTIB", "KKBK", "CNRB", "BARB", "IDIB", "UBIN", "BKID",
                                         "IOBA", "INDB", "FDRL", "IDFB", "AIRP", "PYTM", "MAHB", "CBIN", "PSIB", "UCBA", "JAKA", "KARB",
                                         "SIBL", "CIUB", "DBSS", "HSBC", "SCBL", "CITI", "RATN", "AUBL", "ESFB", "KVBL", "TMBL", "DLXB",
                                         "SRCB", "NKGS", "IBKL", "BDBL", "FINO", "JIOP", "UJVN", "SURY", "EQUB", "ICBK", "DEUT", "BOFA"]

    /// UPI ids that plainly belong to merchants (compared on the letters of the part before "@").
    static let merchantHandles: Set<String> = {
        var m: Set<String> = []
        for entry in Categorizer.builtIn { for phrase in entry.words { let w = phrase.uppercased().filter(\.isLetter); if w.count >= 4 { m.insert(w) } } }
        m.formUnion(["AMAZON", "AMAZONPAY", "FLIPKART", "SWIGGY", "ZOMATO", "UBER", "OLACABS", "IRCTC", "AIRTEL", "BESCOM",
                     "BLINKIT", "ZEPTO", "BIGBASKET", "MYNTRA", "NETFLIX", "SPOTIFY", "GOOGLE", "PHONEPE", "RAZORPAY",
                     "CASHFREE", "BILLDESK", "ZERODHA", "GROWW", "KOTAKSEC", "INDIANOIL", "BHARATGAS", "TATAPOWER"])
        return m
    }()

    static let idLabels = ["account number", "account no", "a/c no", "a/c number", "acct no", "account #", "folio number", "folio no",
                           "folio", "crn", "customer id", "cust id", "customer no", "client id", "client code", "ucc", "bo id", "boid",
                           "dp id & client id", "policy number", "policy no", "loan account number", "loan account no",
                           "loan a/c", "membership no", "card number", "card no", "pran", "uan", "virtual id", "demat account",
                           "trading account", "ckyc", "kyc no", "mobile", "mobile no", "phone", "tel"]

    public func redact(_ text: String) -> Redaction {
        var s = text
        // 1. Identifiers, by pattern.
        s = replace(regex: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, in: s, kind: "EMAIL")
        s = replaceUPI(s)
        s = replace(regex: #"(?i)\b[A-Z]{5}[0-9]{4}[A-Z]\b"#, in: s, kind: "PAN")
        s = replace(regex: #"\b(?:\d{4}[ \-]){3}\d{4}\b|\b[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?\d{4}\b"#, in: s, kind: "CARD")
        s = replace(regex: #"\b\d{4}\s\d{4}\s\d{4}\b"#, in: s, kind: "ID")
        s = replace(regex: #"\bIN\d{14}\b|\b\d{16}\b"#, in: s, kind: "ACCT")
        s = replaceLabelledIDs(s)
        s = replace(regex: #"\b\d{4,6}[Xx*]{4,8}\d{4}\b"#, in: s, kind: "CARD")
        s = replace(regex: #"\b[Xx*]{2,}\d{3,8}\b"#, in: s, kind: "ACCT")
        s = replace(regex: #"(?<![\d.,])(?:\+?91[\s\-]?)?\b[6-9]\d{4}[\s\-]?\d{5}\b(?![.,]\d)"#, in: s, kind: "PHONE")
        s = replace(regex: #"(?<![\d.,])\b\d{9,18}\b(?![.,]\d)"#, in: s, kind: "NUM")
        // 2. The family's names, each written form with its own placeholder.
        s = replaceFamilyNames(s)
        // 3. Every other word that isn't known to be safe.
        s = hideUnknownWords(s)
        // 4. PIN codes on lines that are not transactions (no amount with decimals, no date).
        s = replacePINs(s)
        return Redaction(text: s, map: map)
    }

    // MARK: - Token registry

    /// One placeholder per exact original text, so everything restores exactly as it was written.
    private func token(_ kind: String, for original: String) -> String {
        let norm = original
        if let t = reverse[kind + ":" + norm] { return t }
        let n = (counters[kind] ?? 0) + 1
        counters[kind] = n
        let t = "[\(kind)_\(n)]"
        map[t] = original
        reverse[kind + ":" + norm] = t
        return t
    }

    private func replace(regex pattern: String, in s: String, kind: String, keep: ((String) -> Bool)? = nil) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range
            let original = ns.substring(with: r)
            if original.hasPrefix("[") || (keep?(original) ?? false) { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last))
            out += token(kind, for: original)
            last = r.location + r.length
        }
        out += ns.substring(from: last)
        return out
    }

    // MARK: - Identifiers

    /// UPI ids name the person behind them, so every id is replaced unless it plainly belongs to a known
    /// merchant. Ids with four or more digits carry phone or account numbers and are always replaced.
    private func replaceUPI(_ s: String) -> String {
        replace(regex: #"\b[A-Za-z0-9._\-]{2,}@[A-Za-z]{2,}\b"#, in: s, kind: "UPI") { handle in
            let raw = handle.split(separator: "@").first.map(String.init) ?? handle
            guard raw.filter(\.isNumber).count < 4 else { return false }
            let local = raw.uppercased().filter(\.isLetter)
            guard local.count >= 4 else { return false }
            return Self.merchantHandles.contains { local == $0 || (local.hasPrefix($0) && $0.count >= 5) }
        }
    }

    private func replaceLabelledIDs(_ s: String) -> String {
        let labels = Self.idLabels.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = #"(?i)\b(?:"# + labels + #")\b\.?\s*(?:no\.?|number|#)?\s*[:\-#]?\s*([A-Z0-9][A-Z0-9/\- ]{3,24}[A-Z0-9])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 1)
            guard r.location != NSNotFound else { continue }
            var value = ns.substring(with: r)
            if let cut = value.range(of: "  ") { value = String(value[..<cut.lowerBound]) }
            let words = value.split(separator: " ")
            if let firstWord = words.first, words.count > 1, words.dropFirst().contains(where: { $0.allSatisfy(\.isLetter) }) {
                value = String(firstWord)
            }
            guard value.contains(where: \.isNumber), value.filter(\.isNumber).count >= 3, !value.hasPrefix("[") else { continue }
            let vr = NSRange(location: r.location, length: (value as NSString).length)
            out += ns.substring(with: NSRange(location: last, length: vr.location - last))
            out += token("ACCT", for: value)
            last = vr.location + vr.length
        }
        out += ns.substring(from: last)
        return out
    }

    // MARK: - Family names

    /// The full name becomes [PERSON_n]. A single word of it (as written, e.g. "ROHAN") gets its own
    /// placeholder that restores exactly that word, so "ROHAN ELECTRONICS" comes back as it was.
    private func replaceFamilyNames(_ s: String) -> String {
        var out = s
        for m in family where m.name.trimmingCharacters(in: .whitespaces).count >= 3 {
            let pattern = "(?i)(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: m.name).replacingOccurrences(of: "\\ ", with: "\\s+") + "(?![A-Za-z])"
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            // The first written form of the full name is [PERSON_n]; other forms (other case or spacing) get their own.
            let ns = out as NSString
            var result = ""
            var last = 0
            for match in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                let surface = ns.substring(with: match.range)
                let main = "[PERSON_\(m.personId)]"
                let t: String
                if map[main] == nil || map[main] == surface { map[main] = surface; reverse["PERSON_\(m.personId):" + surface] = main; t = main }
                else { t = token("PERSON_\(m.personId)", for: surface) }
                result += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + t
                last = match.range.location + match.range.length
            }
            out = result + ns.substring(from: last)
        }
        // A placeholder Claude names for a family member always comes back as that person.
        for m in family where map["[PERSON_\(m.personId)]"] == nil { map["[PERSON_\(m.personId)]"] = m.name }
        var wordOwners: [String: Set<Int>] = [:]
        for m in family {
            for w in m.name.split(separator: " ").map(String.init) where w.count >= 3 { wordOwners[w.lowercased(), default: []].insert(m.personId) }
        }
        for (word, owners) in wordOwners.sorted(by: { $0.key.count > $1.key.count }) {
            let kind = owners.count == 1 ? "PERSON_\(owners.first!)" : "FAMILY_NAME"
            guard let re = try? NSRegularExpression(pattern: "(?i)(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: word) + "(?![A-Za-z])") else { continue }
            let ns = out as NSString
            var result = ""
            var last = 0
            for match in re.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
                let surface = ns.substring(with: match.range)
                result += ns.substring(with: NSRange(location: last, length: match.range.location - last)) + token(kind, for: surface)
                last = match.range.location + match.range.length
            }
            out = result + ns.substring(from: last)
        }
        return out
    }

    // MARK: - Everything else: keep only known-safe words

    /// Replaces each run of words that aren't known to be safe with one [HIDDEN_n] placeholder. Words made of
    /// digits or mixed with digits (dates, amounts, IFSC, ISIN, references) and existing placeholders stay.
    private func hideUnknownWords(_ s: String) -> String {
        let pattern = try! NSRegularExpression(pattern: #"\[[A-Z]+(?:_[A-Z]+)*_\d+(?:_\d+)?\]|[A-Za-z0-9]+(?:['’][A-Za-z]+)?"#)
        var lines = s.components(separatedBy: "\n")
        for (li, line) in lines.enumerated() {
            let ns = line as NSString
            let matches = pattern.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            // Decide which words are safe, allowing known phrases (e.g. "ADITYA BIRLA") to keep their words.
            let words = matches.map { ns.substring(with: $0.range) }
            var safe = words.map { w -> Bool in
                if w.hasPrefix("[") || w.contains(where: \.isNumber) || w.count < 2 { return true }
                return SafeWords.words.contains(Self.base(w))
            }
            for phrase in SafeWords.phrases {
                guard phrase.count <= words.count else { continue }
                for start in 0...(words.count - phrase.count) {
                    let slice = (0..<phrase.count).map { Self.base(words[start + $0]) }
                    if slice == phrase { for k in 0..<phrase.count { safe[start + k] = true } }
                }
            }
            // Merge neighbouring unsafe words separated only by spaces into one placeholder.
            var out = ""
            var last = 0
            var i = 0
            while i < matches.count {
                guard !safe[i] else { i += 1; continue }
                var j = i
                while j + 1 < matches.count, !safe[j + 1] {
                    let gapStart = matches[j].range.location + matches[j].range.length
                    let gap = ns.substring(with: NSRange(location: gapStart, length: matches[j + 1].range.location - gapStart))
                    guard !gap.isEmpty, gap.allSatisfy({ $0 == " " || $0 == "\t" }) else { break }
                    j += 1
                }
                let start = matches[i].range.location
                let end = matches[j].range.location + matches[j].range.length
                out += ns.substring(with: NSRange(location: last, length: start - last))
                out += token("HIDDEN", for: ns.substring(with: NSRange(location: start, length: end - start)))
                last = end
                i = j + 1
            }
            lines[li] = out + ns.substring(from: last)
        }
        return lines.joined(separator: "\n")
    }

    /// Upper case, without a trailing "'S" (so "BANK'S" counts as "BANK").
    static func base(_ word: String) -> String {
        var w = word.uppercased()
        if w.hasSuffix("'S") || w.hasSuffix("’S") { w = String(w.dropLast(2)) }
        return w
    }

    private func replacePINs(_ s: String) -> String {
        let date = try! NSRegularExpression(pattern: #"\b\d{1,2}[/\-.](?:\d{1,2}|[A-Za-z]{3})[/\-.]\d{2,4}\b|\b\d{4}-\d{2}-\d{2}\b"#)
        let decimal = try! NSRegularExpression(pattern: #"\d\.\d{2}\b"#)
        var lines = s.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let r = NSRange(location: 0, length: (line as NSString).length)
            guard date.firstMatch(in: line, range: r) == nil, decimal.firstMatch(in: line, range: r) == nil else { continue }
            lines[i] = replace(regex: #"(?<![\d.,])\b[1-9]\d{2}\s?\d{3}\b(?![.,]\d)"#, in: line, kind: "PIN")
        }
        return lines.joined(separator: "\n")
    }
}
