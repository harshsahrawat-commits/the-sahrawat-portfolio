import Foundation

/// The one check before anything goes to an address that is not Anthropic, or into the research room (the AI agent
/// build plan, section 8). It refuses text that looks like an amount, an account, folio or card number, a PAN, an email
/// address, a phone number, a house or plot number, or a name from the people list. Names of shares, funds and
/// property areas ("Sector 150, Noida") pass. A refusal never repeats what it found, so the refusal itself leaks nothing.
public struct OutgoingCheck: Sendable {
    /// Each family member's name, split into words of three letters or more, lowercased.
    let names: [String]

    public init(people: [String]) {
        let words = people.flatMap { $0.lowercased().split { !$0.isLetter } }.map(String.init).filter { $0.count >= 3 }
        names = Array(Set(words)).sorted()
    }

    /// The check with the family's names from the app's own people list.
    public static func forFamily(_ db: SQLRunner) async throws -> OutgoingCheck {
        struct Row: Decodable { let name: String }
        return OutgoingCheck(people: try await db.rows(Row.self, "select name from people").map(\.name))
    }

    public enum Refused: Error, LocalizedError, Equatable {
        case amount, number, pan, email, phone, houseNumber, familyName

        public var errorDescription: String? {
            let what: String
            switch self {
            case .amount: what = "an amount"
            case .number: what = "an account, card or folio number"
            case .pan: what = "a PAN"
            case .email: what = "an email address or UPI id"
            case .phone: what = "a phone number"
            case .houseNumber: what = "a house or plot number"
            case .familyName: what = "a family member's name"
            }
            return "Not sent: it looked like it held \(what)."
        }
    }

    /// Patterns, checked in order. Each is case-insensitive.
    static let rules: [(Refused, NSRegularExpression)] = {
        let patterns: [(Refused, String)] = [
            (.email, #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#),
            // A UPI id: "name@okaxis", with no dot after the @.
            (.email, #"[A-Z0-9._-]+@[A-Z]{2,}\b"#),
            (.pan, #"\b[A-Z]{5}\s?[0-9]{4}\s?[A-Z]\b"#),
            // A masked card or account: "XXXX XXXX 1234", "**** 1234", "••1234".
            (.number, #"(?:[X*•]{2,}[\s-]?)+\d{2,4}\b"#),
            (.phone, #"(?:\+?91[\s-]?)?\b[6-9]\d{4}[\s-]?\d{5}\b"#),
            (.amount, #"(?:₹|\brs\.?|\binr\b|\$|\busd\b|\beur\b|£)\s?\d"#),
            (.amount, #"\b\d[\d,.]*\s?(?:lakhs?|lacs?|crores?|cr|l|k|thousand|million|mn|billion|bn)\b"#),
            (.amount, #"\b\d{1,3}(?:,\d{2,3})+(?:\.\d+)?\b"#),
            (.amount, #"\b\d{3,}\.\d+\b"#),
            (.houseNumber, #"\b(?:plot|house|h\.?\s?no|flat|door|kothi|villa|apartment|apt|unit|shop|block|khasra|survey|tower|wing|floor)\b\.?\s*(?:no\.?|number|#)?\s*[A-Z]?\s?-?\d+"#),
            (.number, #"\b\d+/\d+\b"#),
            (.number, #"\d(?:[\s-]?\d){4,}"#),
            // An address without a keyword: "B-12, Green Park", "B12, Green Park", or one that starts with its number,
            // "12 Model Town".
            (.houseNumber, #"\b[A-Z]{1,2}-\d{1,4}\b"#),
            (.houseNumber, #"^\s*[A-Z]\d{1,4}\s*,"#),
            (.houseNumber, #"^\s*\d{1,4}[A-Z]?\b[\s,]"#),
        ]
        return patterns.map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: [.caseInsensitive])) }
    }()

    /// An Indian or US ISIN ("INF209K01VA7") is a fund or share code, not an account number: one whose check digit is
    /// right is set aside before the number rules. Anything else shaped like it is checked as written.
    static let isinShape = try! NSRegularExpression(pattern: #"\b(?:IN[EF9]|US[A-Z0-9])[A-Z0-9]{8}[0-9]\b"#)

    static func isISIN(_ code: String) -> Bool {
        guard code.count == 12 else { return false }
        // Letters become two digits (A = 10 … Z = 35), then the Luhn check runs over all the digits.
        let digits = code.uppercased().flatMap { c -> [Int] in
            if let d = c.wholeNumberValue { return [d] }
            guard let a = c.asciiValue, c.isLetter else { return [] }
            return String(Int(a) - 55).compactMap(\.wholeNumberValue)
        }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() { sum += i % 2 == 1 ? (d * 2 > 9 ? d * 2 - 9 : d * 2) : d }
        return sum % 10 == 0
    }

    public func check(_ text: String) throws {
        var withoutCodes = text
        for m in Self.isinShape.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: withoutCodes), Self.isISIN(String(withoutCodes[r])) else { continue }
            withoutCodes.replaceSubrange(r, with: "ISIN")
        }
        let all = NSRange(withoutCodes.startIndex..., in: withoutCodes)
        for (kind, rule) in Self.rules where rule.firstMatch(in: withoutCodes, range: all) != nil { throw kind }
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        if names.contains(where: words.contains) { throw Refused.familyName }
    }

    /// A request's address: each query value on its own, decoded and without the quotes a search adds, so a rule that
    /// reads the start of a name ("12 Model Town") sees it as the name. The address and path themselves are the app's own
    /// (a fixed feed or service address, set in code), so what can carry a family detail is what the app puts in the query.
    public func check(_ url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Refused.number }
        for value in (parts.queryItems ?? []).compactMap(\.value) {
            try check(value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines)))
        }
    }
}
