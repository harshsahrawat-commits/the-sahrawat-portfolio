import Foundation

/// Text with personal details swapped for placeholders like [PERSON_1] or [ACCT_2].
/// `map` turns placeholders back into the real values, on the Mac only.
public struct Redaction: Sendable {
    public var text: String
    public var map: [String: String]

    /// Puts the real values back into a string that Claude returned.
    public func restore(_ s: String) -> String {
        guard s.contains("[") else { return s }
        var out = s
        for (token, original) in map.sorted(by: { $0.key.count > $1.key.count }) where out.contains(token) {
            out = out.replacingOccurrences(of: token, with: original)
        }
        return out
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

/// Removes names, PAN, account/folio/card numbers, emails, phone numbers and addresses before
/// anything is sent to Claude. Amounts, dates and security names stay so the statement can be read.
public final class Redactor {
    public struct FamilyMember: Sendable {
        public var personId: Int
        public var name: String
        public init(personId: Int, name: String) { self.personId = personId; self.name = name }
    }

    private let family: [FamilyMember]
    private var map: [String: String] = [:]      // token -> original
    private var reverse: [String: String] = [:]  // normalised original -> token
    private var counters: [String: Int] = [:]

    public init(family: [FamilyMember]) { self.family = family }

    /// Words that are never personal names, so labelled-name and payee rules leave them alone.
    static let businessWords: Set<String> = [
        "PVT", "PRIVATE", "LTD", "LIMITED", "LLP", "BANK", "STORE", "STORES", "MART", "SERVICES", "SERVICE", "TECHNOLOGIES",
        "TECHNOLOGY", "PAY", "PAYMENTS", "UPI", "NEFT", "IMPS", "RTGS", "INDIA", "FUND", "FUNDS", "MUTUAL", "INSURANCE", "SALARY",
        "PENSION", "INTEREST", "CHARGES", "CHARGE", "GST", "TAX", "REFUND", "CASHBACK", "ATM", "CASH", "TRANSFER", "SELF", "FOODS",
        "FOOD", "RETAIL", "ENTERPRISES", "TRADERS", "COMPANY", "CORPORATION", "INDUSTRIES", "MOTORS", "PETROLEUM", "FUELS",
        "HOSPITAL", "PHARMACY", "MEDICAL", "SCHOOL", "COLLEGE", "UNIVERSITY", "ELECTRICITY", "WATER", "GAS", "TELECOM", "AIRTEL",
        "JIO", "VODAFONE", "AMAZON", "FLIPKART", "SWIGGY", "ZOMATO", "UBER", "OLA", "RAPIDO", "PAYTM", "PHONEPE", "GOOGLE", "APPLE",
        "NETFLIX", "SPOTIFY", "BLINKIT", "ZEPTO", "BIGBASKET", "MYNTRA", "NYKAA", "RELIANCE", "TATA", "ADITYA", "BIRLA", "HDFC",
        "ICICI", "SBI", "KOTAK", "AXIS", "CANARA", "ZERODHA", "GROWW", "CLEARING", "CORP", "NSE", "BSE", "CDSL", "NSDL", "DIRECT",
        "PLAN", "GROWTH", "OPTION", "IDCW", "DIVIDEND", "REGULAR", "SCHEME", "EQUITY", "DEBT", "GOLD", "SILVER", "ETF", "INDEX",
        "NIFTY", "SENSEX", "MIDCAP", "SMALLCAP", "LARGECAP", "FLEXI", "CAP", "HYBRID", "LIQUID", "BALANCE", "OPENING", "CLOSING",
        "TOTAL", "STATEMENT", "ACCOUNT", "SAVINGS", "CURRENT", "DEPOSIT", "WITHDRAWAL", "CREDIT", "DEBIT", "NARRATION", "DATE",
        "VALUE", "AMOUNT", "BRANCH", "IFSC", "MICR", "CUSTOMER", "NOMINEE", "REGISTERED", "SUMMARY", "PORTFOLIO", "HOLDING",
        "TRANSACTION", "PURCHASE", "REDEMPTION", "SIP", "SWITCH", "UNITS", "NAV", "FOLIO", "PAGE", "PERIOD", "FROM", "TO",
    ]

    /// Labels whose value is a name, unless preceded by words like "Scheme" or "Bank".
    static let nameLabels = ["customer name", "account holder name", "account holder", "holder name", "investor name", "nominee name",
                             "nominee", "joint holder", "first holder", "second holder", "third holder", "sole holder", "insured name",
                             "name of the insured", "policy holder", "policyholder", "proposer", "borrower", "applicant", "guardian",
                             "beneficiary name", "name"]
    static let notNamePrefixes = ["scheme", "security", "company", "bank", "branch", "fund", "plan", "product", "amc", "registrar",
                                  "broker", "member", "instrument", "stock", "script", "scrip", "issuer", "sub broker", "arn", "distributor", "insurer"]

    static let idLabels = ["account number", "account no", "a/c no", "a/c number", "acct no", "account #", "folio number", "folio no",
                           "folio", "crn", "customer id", "cust id", "customer no", "client id", "client code", "ucc", "bo id", "boid",
                           "dp id & client id", "client id", "policy number", "policy no", "loan account number", "loan account no",
                           "loan a/c", "membership no", "card number", "card no", "pran", "uan", "virtual id", "demat account",
                           "trading account", "ckyc", "kyc no", "mobile", "mobile no", "phone", "tel"]

    public func redact(_ text: String) -> Redaction {
        var s = text
        s = replace(regex: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, in: s, kind: "EMAIL")
        s = replaceUPI(s)
        s = replace(regex: #"\b[A-Z]{5}[0-9]{4}[A-Z]\b"#, in: s, kind: "PAN")
        s = replace(regex: #"\b(?:\d{4}[ \-]){3}\d{4}\b|\b[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?[Xx*]{4}[ \-]?\d{4}\b"#, in: s, kind: "CARD")
        s = replace(regex: #"\b\d{4}\s\d{4}\s\d{4}\b"#, in: s, kind: "ID")
        s = replace(regex: #"\bIN\d{14}\b|\b\d{16}\b"#, in: s, kind: "ACCT")
        s = replaceLabelledIDs(s)
        s = replace(regex: #"\b[Xx*]{2,}\d{3,8}\b"#, in: s, kind: "ACCT")
        s = replace(regex: #"(?:\+91[\s\-]?)?\b[6-9]\d{9}\b"#, in: s, kind: "PHONE")
        s = replace(regex: #"(?<![\d.,])\b\d{9,18}\b(?![.,]\d)"#, in: s, kind: "NUM")
        s = replaceFamilyNames(s)
        s = replaceTitledNames(s)
        s = replaceLabelledNames(s)
        s = replaceAddresses(s)
        s = replacePayees(s)
        return Redaction(text: s, map: map)
    }

    // MARK: - Token registry

    private func token(_ kind: String, for original: String) -> String {
        let norm = original.uppercased().filter { !$0.isWhitespace }
        if let t = reverse[kind + ":" + norm] { return t }
        let n = (counters[kind] ?? 0) + 1
        counters[kind] = n
        let t = "[\(kind)_\(n)]"
        map[t] = original
        reverse[kind + ":" + norm] = t
        return t
    }

    private func fixedToken(_ t: String, original: String) -> String {
        if map[t] == nil { map[t] = original }
        return t
    }

    private func replace(regex pattern: String, in s: String, kind: String, group: Int = 0,
                         keep: ((String) -> Bool)? = nil) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: group)
            guard r.location != NSNotFound else { continue }
            let original = ns.substring(with: r)
            if original.hasPrefix("[") || (keep?(original) ?? false) { continue }
            out += ns.substring(with: NSRange(location: last, length: r.location - last))
            out += token(kind, for: original)
            last = r.location + r.length
        }
        out += ns.substring(from: last)
        return out
    }

    // MARK: - Rules

    /// UPI handles that carry a phone number or a family name are personal; merchant handles stay.
    private func replaceUPI(_ s: String) -> String {
        replace(regex: #"\b[A-Za-z0-9._\-]{2,}@[A-Za-z]{2,}\b"#, in: s, kind: "UPI") { [family] handle in
            let local = handle.split(separator: "@").first.map(String.init) ?? handle
            let digits = local.filter(\.isNumber).count
            if digits >= 4 { return false }
            let lower = local.lowercased()
            let personal = family.contains { m in
                m.name.lowercased().split(separator: " ").contains { $0.count >= 3 && lower.contains($0) }
            }
            return !personal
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
            // Stop at a double space or at words that start the next column.
            if let cut = value.range(of: "  ") { value = String(value[..<cut.lowerBound]) }
            let words = value.split(separator: " ")
            if let firstWordEnd = words.first, words.count > 1, words.dropFirst().contains(where: { $0.allSatisfy(\.isLetter) }) {
                value = String(firstWordEnd)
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

    private func replaceFamilyNames(_ s: String) -> String {
        var out = s
        // Full names first, then each person's own words, then words they share (like a surname).
        for m in family where m.name.trimmingCharacters(in: .whitespaces).count >= 3 {
            out = replaceWord(m.name, in: out, with: fixedToken("[PERSON_\(m.personId)]", original: m.name))
        }
        var wordOwners: [String: Set<Int>] = [:]
        for m in family {
            for w in m.name.split(separator: " ").map(String.init) where w.count >= 3 {
                wordOwners[w.lowercased(), default: []].insert(m.personId)
            }
        }
        for (word, owners) in wordOwners.sorted(by: { $0.key.count > $1.key.count }) {
            let t = owners.count == 1 ? "[PERSON_\(owners.first!)]" : "[FAMILY_NAME]"
            let original = family.first { owners.contains($0.personId) }.map { m in
                m.name.split(separator: " ").first { $0.lowercased() == word }.map(String.init) ?? word
            } ?? word
            out = replaceWord(word, in: out, with: fixedToken(t, original: original))
        }
        return out
    }

    private func replaceWord(_ word: String, in s: String, with token: String) -> String {
        let pattern = "(?i)(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: word).replacingOccurrences(of: "\\ ", with: "\\s+") + "(?![A-Za-z])"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: token))
    }

    private func replaceTitledNames(_ s: String) -> String {
        replace(regex: #"\b(?:Mr|Mrs|Ms|Miss|Shri|Smt|Kumari|Dr)\.?\s+((?:[A-Z][A-Za-z]+\.?\s?){1,4})"#, in: s, kind: "NAME", group: 1) { name in
            name.split(separator: " ").contains { Self.businessWords.contains($0.uppercased().trimmingCharacters(in: .punctuationCharacters)) }
        }
    }

    private func replaceLabelledNames(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let lower = line.lowercased()
            for label in Self.nameLabels {
                guard let r = lower.range(of: label) else { continue }
                let before = lower[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                if Self.notNamePrefixes.contains(where: { before.hasSuffix($0) }) { continue }
                if before.last?.isLetter == true { continue }
                let afterIndex = line.index(line.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
                var rest = String(line[afterIndex...])
                guard let colon = rest.firstIndex(where: { $0 == ":" || $0 == "-" }) ?? (rest.first == " " ? rest.startIndex : nil) else { continue }
                rest = String(rest[rest.index(after: colon)...])
                let value = rest.trimmingCharacters(in: .whitespaces)
                    .components(separatedBy: "  ").first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                let words = value.split(separator: " ")
                guard (1...5).contains(words.count), value.count >= 3, !value.hasPrefix("["),
                      words.allSatisfy({ $0.allSatisfy { $0.isLetter || $0 == "." } }),
                      !words.contains(where: { Self.businessWords.contains($0.uppercased().trimmingCharacters(in: .punctuationCharacters)) })
                else { continue }
                lines[i] = line.replacingOccurrences(of: value, with: token("NAME", for: value))
                break
            }
        }
        return lines.joined(separator: "\n")
    }

    /// An "Address" label and the lines after it, and any line holding a 6-digit PIN code with place words.
    private func replaceAddresses(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        var i = 0
        let pinRegex = try! NSRegularExpression(pattern: #"\b[1-9]\d{2}\s?\d{3}\b"#)
        let placeWords = ["road", "nagar", "colony", "sector", "street", "lane", "marg", "flat", "house", "floor", "apartment", "apts",
                          "society", "village", "dist", "district", "near", "opp", "block", "phase", "pin", "india", "delhi", "mumbai",
                          "bangalore", "bengaluru", "pune", "kochi", "chennai", "gurgaon", "gurugram", "noida", "haryana", "maharashtra",
                          "karnataka", "kerala", "goa", "hyderabad", "kolkata", "vizag", "visakhapatnam", "state"]
        while i < lines.count {
            let lower = lines[i].lowercased()
            if lower.contains("address") && !lower.contains("email address") && !lower.contains("e-mail address") {
                var block = [lines[i]]
                var j = i + 1
                while j < lines.count && j <= i + 4 {
                    let l = lines[j].trimmingCharacters(in: .whitespaces)
                    if l.isEmpty || l.contains("[") && l.count < 12 { break }
                    let ll = l.lowercased()
                    if ll.contains("statement") || ll.contains("balance") || ll.contains("date") || ll.contains("ifsc") || ll.contains("branch") { break }
                    block.append(lines[j])
                    j += 1
                }
                let original = block.joined(separator: "\n")
                let t = token("ADDRESS", for: original)
                lines[i] = (lines[i].components(separatedBy: ":").first.map { $0 + ": " } ?? "") + t
                for k in (i + 1)..<j { lines[k] = "" }
                i = j
                continue
            }
            let ns = lines[i] as NSString
            if pinRegex.firstMatch(in: lines[i], range: NSRange(location: 0, length: ns.length)) != nil,
               placeWords.contains(where: { lower.contains($0) }), !lower.contains("₹"), lines[i].filter({ $0 == "." }).count < 3 {
                lines[i] = token("ADDRESS", for: lines[i])
            }
            i += 1
        }
        return lines.joined(separator: "\n")
    }

    /// Names of people paid or paying, inside UPI/NEFT/IMPS/RTGS descriptions.
    private func replacePayees(_ s: String) -> String {
        var lines = s.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            let upper = line.uppercased()
            guard ["UPI", "NEFT", "IMPS", "RTGS", "MMT", "BIL/", "INF/"].contains(where: { upper.contains($0) }) else { continue }
            var newLine = line
            let segments = line.components(separatedBy: CharacterSet(charactersIn: "/|:-*"))
            for raw in segments {
                let seg = raw.trimmingCharacters(in: .whitespaces)
                let words = seg.split(separator: " ")
                guard (2...4).contains(words.count), seg.count >= 5,
                      words.allSatisfy({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }),
                      !words.contains(where: { Self.businessWords.contains($0.uppercased()) }),
                      !seg.hasPrefix("[") else { continue }
                newLine = newLine.replacingOccurrences(of: seg, with: token("PAYEE", for: seg))
            }
            lines[i] = newLine
        }
        return lines.joined(separator: "\n")
    }
}
