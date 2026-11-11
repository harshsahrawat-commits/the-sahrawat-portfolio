import Foundation

/// Text with identifiers swapped for placeholders like [PAN_1], [ACCT_2] or [ADDRESS_3].
/// `map` turns placeholders back into the real values, on the Mac only.
public struct Redaction: Sendable {
    public var text: String
    public var map: [String: String]

    static let tokenPattern = try! NSRegularExpression(pattern: #"\[[A-Z]+_\d+\]"#)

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

/// Hides what a fraudster could use before anything is sent to Claude: PAN, account, folio and card numbers,
/// Aadhaar, phone numbers, email addresses and postal addresses.
/// Names, shop names and fund names go as they are (Harsh's decision, 2026-11-11, option b).
/// UPI ids go as they are too, even ones built on a phone number (Harsh, 2026-11-11: "I don't see any issue sharing UPI IDs with Claude").
/// Cleaning only swaps text for placeholders; it never removes a line, and amounts and dates are never touched.
public final class Redactor {
    public struct FamilyMember: Sendable {
        public var personId: Int
        public var name: String
        public init(personId: Int, name: String) { self.personId = personId; self.name = name }
    }

    private var map: [String: String] = [:]      // token -> original
    private var reverse: [String: String] = [:]  // kind + original -> token
    private var counters: [String: Int] = [:]
    private var keptUPI: [String: String] = [:]  // UPI id -> stand-in used while the other rules run
    private let family: [FamilyMember]

    /// Names are not hidden; the family's names are used only to leave the holder's name line visible above an address.
    public init(family: [FamilyMember] = []) { self.family = family }

    /// UPI ids are shared with Claude as they are (Harsh's decision, 2026-11-11). Set to true to hide every UPI id again;
    /// then ReadingSchema.system must list UPI ids among the hidden details again too.
    public static let hideUPIIds = false

    /// Mail providers: "name@gmail" is an email address broken by line-wrapping or a scan, never a UPI id.
    static let mailProviders = ["gmail", "googlemail", "yahoo", "ymail", "rocketmail", "outlook", "hotmail", "live", "msn", "icloud",
                                "rediffmail", "rediff", "aol", "proton", "zoho", "yandex"]

    /// A hyphen joins narration parts ("UPI-ANAND KRISHNAN-ANANDK@OKAXIS"), so it counts as part of a UPI id
    /// only before digits ("paytm-12345@ptys").
    static let upiPattern = #"\b[A-Za-z0-9._]{2,}(?:-\d+)?@[A-Za-z]{2,}\b"#

    static let idLabels = ["account number", "account no", "a/c no", "a/c number", "acct no", "account #", "folio number", "folio no",
                           "folio", "crn", "customer id", "cust id", "customer no", "cif no", "cif", "client id", "client code", "ucc",
                           "bo id", "boid", "dp id & client id", "policy number", "policy no", "loan account number", "loan account no",
                           "loan a/c", "membership no", "card number", "card no", "pran", "uan", "virtual id", "demat account",
                           "trading account", "ckyc", "kyc no", "mobile", "mobile no", "phone", "tel"]

    public func redact(_ text: String) -> Redaction {
        var s = text
        s = replace(regex: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, in: s, kind: "EMAIL")
        // UPI ids are set aside first, so the phone and number rules below leave the digits inside them alone.
        s = Self.hideUPIIds ? replace(regex: Self.upiPattern, in: s, kind: "UPI") : setAsideUPIIds(s)
        s = replace(regex: #"(?i)\b[A-Z]{5}[0-9]{4}[A-Z]\b"#, in: s, kind: "PAN")
        s = replace(regex: #"\b(?:\d{4}[ \-]){3}\d{4}\b|\b[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?\d{4}\b"#, in: s, kind: "CARD")
        s = replace(regex: #"\b\d{4,6}[Xx*]{4,8}\d{4}\b"#, in: s, kind: "CARD")
        s = replace(regex: #"\b3[47]\d{2}[ \-]?\d{6}[ \-]?\d{5}\b"#, in: s, kind: "CARD")      // Amex 4-6-5
        s = replace(regex: #"\b\d{4}\s\d{4}\s\d{4}\b|\b[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?\d{4}\b"#, in: s, kind: "ID")  // Aadhaar, masked too
        s = replace(regex: #"\bIN\d{14}\b|\b\d{16}\b"#, in: s, kind: "ACCT")
        s = replaceLabelledIDs(s)
        s = replace(regex: #"\b[Xx*]{2,}\d{3,8}\b"#, in: s, kind: "ACCT")
        s = replace(regex: #"(?<![\d.,])(?:\+?91[\s\-]?)?\b[6-9]\d{4}[\s\-]?\d{5}\b(?![.,]\d)"#, in: s, kind: "PHONE")
        s = replace(regex: #"(?<![\d.,])\b\d{9,18}\b(?![.,]\d)"#, in: s, kind: "NUM")
        s = replaceAddresses(s)
        s = putBackUPIIds(s)
        // A UPI id caught inside a hidden address block stays hidden there, written as it was.
        for (t, original) in map where original.contains("[KEEPUPI_") { map[t] = putBackUPIIds(original) }
        return Redaction(text: s, map: map)
    }

    // MARK: - UPI ids that go as they are

    /// Swaps each UPI id for a stand-in shaped like a placeholder, so the address rules treat the line just as before.
    private func setAsideUPIIds(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: Self.upiPattern) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let original = ns.substring(with: m.range)
            let end = m.range.location + m.range.length
            let after = ns.substring(with: NSRange(location: end, length: min(16, ns.length - end)))
            let line = Self.line(around: m.range, in: ns)
            // Shared only when it clearly is a UPI id: a known payment handle, or on a UPI payment line. Anything else
            // shaped like name@something may be an email, so it is hidden (Harsh, 2026-11-12: "share a UPI ID only when
            // it clearly is one").
            if Self.looksLikeBrokenEmail(original, after: after, line: line) || !Self.clearlyUPI(original, line: line) {
                out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + token("EMAIL", for: original)
                last = m.range.location + m.range.length
                continue
            }
            let standIn: String
            if let known = keptUPI[original] { standIn = known } else {
                standIn = "[KEEPUPI_\(keptUPI.count + 1)]"
                keptUPI[original] = standIn
            }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + standIn
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// UPI handles (the part after @) of the payment apps and banks, from the lists of UPI apps and NPCI's PSP banks
    /// as of 2026-11-12. An id with a handle that isn't here is still shared when it sits on a UPI payment line.
    static let upiHandles: Set<String> = [
        // PhonePe, Google Pay, Paytm, Amazon Pay, BHIM, WhatsApp, MobiKwik, Cred, Navi, Jupiter, Fi, Groww, Super.money and others
        "ybl", "ibl", "axl", "oksbi", "okaxis", "okhdfcbank", "okicici", "okbizaxis", "okbizicici", "okbizhdfcbank", "okbizsbi",
        "paytm", "ptys", "ptaxis", "pthdfc", "ptsbi", "ptyes", "apl", "yapl", "rapl", "upi", "waaxis", "wahdfcbank", "waicici", "wasbi",
        "ikwik", "axisb", "yescred", "naviaxis", "jupiteraxis", "fifederal", "yesg", "superyes", "tapicici", "pingpay", "hfaxis",
        "freecharge", "airtel", "jio", "yespay", "abfspay", "timecosmos",
        // Bank handles
        "sbi", "icici", "hdfcbank", "axisbank", "kotak", "kmbl", "yesbank", "idfcbank", "idfcfirst", "indus", "federal", "fbl",
        "sib", "rbl", "kbl", "kvb", "cub", "dcb", "dlb", "aubank", "equitas", "ujjivan", "bandhan", "csbpay", "jkb", "tmb",
        "pnb", "boi", "barodampay", "cnrb", "unionbank", "ubi", "centralbank", "cbin", "indianbank", "iob", "uco", "mahb", "psb",
        "idbi", "dbs", "sc", "citi", "hsbc", "pockets", "postbank", "ippb",
    ]

    static func clearlyUPI(_ match: String, line: String) -> Bool {
        let handle = match.split(separator: "@").last.map { $0.lowercased() } ?? ""
        if upiHandles.contains(handle) { return true }
        let words = Set(line.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return words.contains("UPI") || words.contains("VPA")
    }

    /// An email address that the whole-address rule missed because line-wrapping or a scan broke it:
    /// "rohan.t@gmail com", "ROHAN.T@GMAILCOM", "rohan.t@madeup.\nin", "rohan.t@yahoo,co.in", "rohan.t@madeup io",
    /// or anything on a line labelled email. Hiding a real UPI id by mistake is the safe side.
    static func looksLikeBrokenEmail(_ match: String, after: String, line: String) -> Bool {
        let domain = match.split(separator: "@").last.map { $0.lowercased() } ?? ""
        if mailProviders.contains(where: { domain.hasPrefix($0) }) { return true }
        // A dot, maybe a space or a line break, then letters: the rest of the domain, whatever it is.
        if after.range(of: #"^[ \t]*\.[ \t]*\r?\n?[ \t]*[A-Za-z]{2,}"#, options: .regularExpression) != nil { return true }
        // A comma or spaces, then a common ending.
        if after.range(of: #"^[ \t]*[, \t]\s*(?:com|in|co\s*[.,]?\s*in|co\s*[.,]?\s*uk|io|net|org)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil { return true }
        let l = line.lowercased()
        return ["email", "e-mail", "e mail", "mail id", "mailid"].contains { l.contains($0) }
    }

    static func line(around range: NSRange, in ns: NSString) -> String {
        ns.substring(with: ns.lineRange(for: range))
    }

    private func putBackUPIIds(_ s: String) -> String {
        guard s.contains("[KEEPUPI_") else { return s }
        var out = s
        for (original, standIn) in keptUPI {
            out = out.replacingOccurrences(of: standIn, with: original)
        }
        return out
    }

    // MARK: - Token registry

    /// One placeholder per exact original text, so everything restores exactly as it was written.
    private func token(_ kind: String, for original: String) -> String {
        if let t = reverse[kind + ":" + original] { return t }
        let n = (counters[kind] ?? 0) + 1
        counters[kind] = n
        let t = "[\(kind)_\(n)]"
        map[t] = original
        reverse[kind + ":" + original] = t
        return t
    }

    private func replace(regex pattern: String, in s: String, kind: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range
            let original = ns.substring(with: r)
            if original.hasPrefix("[") { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last))
            out += token(kind, for: original)
            last = r.location + r.length
        }
        out += ns.substring(from: last)
        return out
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

    // MARK: - Postal addresses

    /// Whole words that mark a line as part of a postal address.
    static let addressWords: Set<String> = [
        "FLAT", "FLATS", "HOUSE", "HNO", "PLOT", "DOOR", "FLOOR", "TOWER", "WING", "BLOCK", "BLDG", "BUILDING", "APARTMENT",
        "APARTMENTS", "APTS", "APT", "SOCIETY", "RESIDENCY", "ENCLAVE", "COMPLEX", "VILLA", "VILLAS", "ROAD", "RD", "STREET",
        "LANE", "MARG", "CROSS", "LAYOUT", "NAGAR", "COLONY", "SECTOR", "PHASE", "EXTENSION", "EXTN", "VIHAR", "PURAM",
        "GALI", "MOHALLA", "CHOWK", "NEAR", "OPPOSITE", "BEHIND", "VILLAGE", "VILL", "TEHSIL", "TALUK", "TALUKA",
        "DIST", "DISTT", "DISTRICT", "PINCODE", "CANTT", "CANTONMENT", "VPO", "AVENUE", "TEH",
    ]
    static let stateWords: Set<String> = [
        "INDIA", "DELHI", "HARYANA", "PUNJAB", "MAHARASHTRA", "KARNATAKA", "KERALA", "GOA", "GUJARAT", "RAJASTHAN", "TAMIL", "NADU",
        "TELANGANA", "ANDHRA", "PRADESH", "UTTAR", "MADHYA", "HIMACHAL", "UTTARAKHAND", "BIHAR", "JHARKHAND", "ODISHA", "BENGAL", "ASSAM",
        "CHANDIGARH", "BENGALURU", "BANGALORE", "MUMBAI", "PUNE", "CHENNAI", "HYDERABAD", "KOLKATA", "KOCHI", "GURUGRAM", "GURGAON",
        "NOIDA", "VISAKHAPATNAM", "AHMEDABAD", "JAIPUR", "LUCKNOW", "BHOPAL",
    ]
    static let addressLabel = try! NSRegularExpression(pattern: #"(?i)\b(?:registered\s+|communication\s+|mailing\s+|correspondence\s+|permanent\s+|residential\s+)?address\b\s*[:\-]?\s*"#)
    static let datePattern = try! NSRegularExpression(pattern: #"\b\d{1,2}[/\-.](?:\d{1,2}|[A-Za-z]{3})[/\-.]\d{2,4}\b|\b\d{4}-\d{2}-\d{2}\b|\b\d{1,2}\s+[A-Za-z]{3}\s+\d{4}\b"#)
    static let amountPattern = try! NSRegularExpression(pattern: #"\d\.\d{2}\b"#)
    static let pinPattern = try! NSRegularExpression(pattern: #"(?<![\d.,])\b[1-9]\d{2}\s?\d{3}\b(?![.,]\d)"#)

    /// A transaction or table row: it has a date or an amount with paise. These are never treated as addresses.
    static func isRow(_ line: String) -> Bool {
        let r = NSRange(location: 0, length: (line as NSString).length)
        return datePattern.firstMatch(in: line, range: r) != nil || amountPattern.firstMatch(in: line, range: r) != nil
    }

    static func looksLikeAddress(_ line: String) -> Bool {
        guard !isRow(line) else { return false }
        let words = Set(line.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        if !words.isDisjoint(with: addressWords) { return true }
        let r = NSRange(location: 0, length: (line as NSString).length)
        return pinPattern.firstMatch(in: line, range: r) != nil && !words.isDisjoint(with: stateWords)
    }

    /// Replaces an address after an "Address" label (with the lines that continue it), and any line outside
    /// transaction rows that reads as an address. Each line keeps its place; only its address text is swapped.
    private func replaceAddresses(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        let original = lines
        let pinBlocks = addressBlocksAroundPINs(original)
        func swapContent(_ k: Int, from start: String.Index? = nil) {
            let line = lines[k]
            let begin = start ?? line.startIndex
            guard let contentStart = line[begin...].firstIndex(where: { !$0.isWhitespace }) else { return }
            let content = String(line[contentStart...]).trimmingCharacters(in: .whitespaces)
            guard !content.isEmpty, !(content.hasPrefix("[") && content.hasSuffix("]") && !content.contains(" ")) else { return }
            let contentEnd = line.index(contentStart, offsetBy: content.count)
            lines[k] = String(line[..<contentStart]) + token("ADDRESS", for: content) + String(line[contentEnd...])
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let ns = line as NSString
            let lower = line.lowercased()
            if let m = Self.addressLabel.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
               !lower.contains("email address"), !lower.contains("e-mail address"), !Self.isRow(line) {
                let afterLabel = line.index(line.startIndex, offsetBy: m.range.location + m.range.length)
                swapContent(i, from: afterLabel)
                // The lines that continue the address (up to four): not blank, not a row, no new label.
                var j = i + 1
                while j < lines.count && j <= i + 4 {
                    let next = lines[j].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty || Self.isRow(next) { break }
                    let upper = next.uppercased()
                    let startsSomethingElse = next.contains(":") ||
                        ["STATEMENT", "ACCOUNT", "BALANCE", "PERIOD", "IFSC", "BRANCH", "EMAIL", "MOBILE", "PHONE", "DATE", "FOLIO", "DEAR"]
                            .contains(where: upper.contains)
                    if startsSomethingElse && !Self.looksLikeAddress(next) { break }
                    swapContent(j)
                    j += 1
                }
                i = j
                continue
            }
            if Self.looksLikeAddress(line) { swapContent(i) }
            i += 1
        }
        for k in pinBlocks { swapContent(k) }
        return lines.joined(separator: "\n")
    }

    // MARK: - Addresses found by their PIN code

    static let pinLabelled = try! NSRegularExpression(pattern: #"(?i)\bpin(?:\s*code)?\b\s*[:\-]?\s*[1-9]\d{2}\s?\d{3}\b"#)
    static let moneyWords: Set<String> = ["RS", "INR", "BALANCE", "AMOUNT", "TOTAL", "UNITS", "NAV", "VALUE", "CREDIT", "DEBIT", "CHQ",
                                          "CHEQUE", "REF", "FOLIO", "ACCOUNT", "AC", "CUSTOMER", "CIF", "ID", "TXN", "NO", "NUMBER", "PAGE",
                                          "ARN", "EUIN", "ISIN", "SCHEME", "FUND", "PLAN", "UCC", "BSE", "NSE", "SIP", "MICR", "IFSC",
                                          // Labels of whole-rupee amounts ("Sum Assured 500000", "Principal 200000"), so the amount
                                          // and the lines above it are not taken for an address.
                                          "PRINCIPAL", "OUTSTANDING", "SANCTIONED", "PREMIUM", "ASSURED", "SUM", "COVER", "MATURITY",
                                          "DEPOSIT", "LOAN", "EMI", "INSTALMENT", "INSTALLMENT", "INTEREST", "LIMIT", "PAYABLE", "PAID",
                                          "DUE", "CHARGES", "TAX", "GST", "TDS", "SALARY", "GROSS", "INVESTED", "COST", "PRICE", "GAIN",
                                          "CORPUS", "QUANTITY", "QTY", "SHARES"]
    static let headingWords: Set<String> = ["STATEMENT", "CONSOLIDATED", "ACCOUNT", "PERIOD", "SUMMARY", "PAGE", "CAS", "BANK", "LIMITED",
                                            "LTD", "ISSUED", "DATE", "DEAR", "PORTFOLIO", "HOLDINGS", "TRANSACTIONS"]

    static func words(_ line: String) -> Set<String> { Set(line.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init)) }

    /// A line holding a PIN code (with or without a "PIN" label) that isn't a transaction row or a money line.
    static func isPINLine(_ line: String) -> Bool {
        guard !isRow(line), words(line).isDisjoint(with: moneyWords.subtracting(["NO"])) else { return false }
        let r = NSRange(location: 0, length: (line as NSString).length)
        if pinLabelled.firstMatch(in: line, range: r) != nil { return true }
        return !line.contains(":") && pinPattern.firstMatch(in: line, range: r) != nil
    }

    /// The holder's own name on a line by itself (it stays visible; names go as they are).
    func isFamilyNameLine(_ line: String) -> Bool {
        let w = Self.words(line)
        guard !line.contains(where: \.isNumber), !line.contains(","), w.isDisjoint(with: Self.addressWords) else { return false }
        return family.contains { m in
            let parts = m.name.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 3 }
            guard let first = parts.first else { return false }
            return w.contains(first) && (parts.count == 1 || parts.dropFirst().contains(where: w.contains))
        }
    }

    /// Statements usually print the address with no label: a few lines ending in "CITY PIN", sometimes followed by
    /// the state. For each PIN line, the PIN line, the lines just above it (up to four, stopping at a blank line, a
    /// row, a "label:" line or a heading, and leaving the holder's own name line visible) and up to two state or
    /// country lines just below are swapped for placeholders.
    private func addressBlocksAroundPINs(_ lines: [String]) -> [Int] {
        func stops(_ l: String) -> Bool {
            let t = l.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || Self.isRow(t) || t.contains(":") || t.hasPrefix("[") || !Self.words(t).isDisjoint(with: Self.headingWords)
        }
        var out: [Int] = []
        for p in lines.indices where Self.isPINLine(lines[p]) {
            var above: [Int] = []
            var k = p - 1
            while k >= 0 && above.count < 4 && !stops(lines[k]) { above.insert(k, at: 0); k -= 1 }
            while let top = above.first, isFamilyNameLine(lines[top]) { above.removeFirst() }
            var below: [Int] = []
            var j = p + 1
            while j < lines.count && below.count < 2 {
                let t = lines[j].trimmingCharacters(in: .whitespaces)
                guard !stops(t), t.allSatisfy({ $0.isLetter || $0 == " " || $0 == "," || $0 == "-" || $0 == "." }),
                      !Self.words(t).isDisjoint(with: Self.stateWords) else { break }
                below.append(j)
                j += 1
            }
            out += above + [p] + below
        }
        return out
    }
}
