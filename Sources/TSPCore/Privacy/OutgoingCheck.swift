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
            case .email: what = "an email address"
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
            (.pan, #"\b[A-Z]{5}[0-9]{4}[A-Z]\b"#),
            (.phone, #"(?:\+?91[\s-]?)?\b[6-9]\d{4}[\s-]?\d{5}\b"#),
            (.amount, #"(?:₹|\brs\.?|\binr\b|\$|\busd\b|\beur\b|£)\s?\d"#),
            (.amount, #"\b\d[\d,.]*\s?(?:lakhs?|lacs?|crores?|cr|k|thousand|million|mn|billion|bn)\b"#),
            (.amount, #"\b\d{1,3}(?:,\d{2,3})+(?:\.\d+)?\b"#),
            (.amount, #"\b\d{3,}\.\d+\b"#),
            (.houseNumber, #"\b(?:plot|house|h\.?\s?no|flat|door|kothi|villa|apartment|apt|unit|shop|block|khasra|survey)\b\.?\s*(?:no\.?|number|#)?\s*[A-Z]?-?\d+"#),
            (.number, #"\b\d+/\d+\b"#),
            (.number, #"\d(?:[\s-]?\d){4,}"#),
        ]
        return patterns.map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: [.caseInsensitive])) }
    }()

    /// An ISIN ("INF209K01VA7") is a fund or share code, not an account number: it is set aside before the number rules.
    static let isin = try! NSRegularExpression(pattern: #"\b[A-Z]{2}[A-Z0-9]{9}[0-9]\b"#)

    public func check(_ text: String) throws {
        let range = NSRange(text.startIndex..., in: text)
        let withoutCodes = Self.isin.stringByReplacingMatches(in: text, range: range, withTemplate: "ISIN")
        let all = NSRange(withoutCodes.startIndex..., in: withoutCodes)
        for (kind, rule) in Self.rules where rule.firstMatch(in: withoutCodes, range: all) != nil { throw kind }
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        if names.contains(where: words.contains) { throw Refused.familyName }
    }

    /// A request's address: every query value, decoded. The address and path themselves are the app's own (a fixed feed
    /// or service address, set in code), so what can carry a family detail is what the app puts in the query.
    public func check(_ url: URL) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Refused.number }
        try check((parts.queryItems ?? []).compactMap(\.value).joined(separator: " "))
    }
}
