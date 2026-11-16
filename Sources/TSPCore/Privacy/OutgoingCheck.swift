import Foundation

/// The one check before anything goes to an address that is not Anthropic, or into the research room (the AI agent
/// build plan, section 8). It refuses text that looks like an amount, an account, folio or card number, a PAN, an email
/// address or UPI id, a phone number, a house or plot number, or a name from the people list.
///
/// What is checked depends on what the text is. A security's name ("3M India Limited", "Sovereign Gold Bond 2023-24")
/// is checked for personal details and the usual written house, plot and folio forms, but not for numbers at its start
/// ("3M", "20 Microns"). A place is sent only when every number in it is a sector, phase or stage
/// number or an ordinal ("Sector 150, Noida", "5th Block, Koramangala"): any other number may be a house or plot, and
/// when unsure, nothing is sent. Anything else gets every rule. A refusal never repeats what it found.
public struct OutgoingCheck: Sendable {
    /// What a piece of outgoing text is, which decides the rules it meets.
    public enum Kind: Sendable { case security, place, any }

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

        /// What it looked like, in a few words: "a PAN", "a house or plot number".
        public var what: String {
            switch self {
            case .amount: return "an amount"
            case .number: return "an account, card or folio number"
            case .pan: return "a PAN"
            case .email: return "an email address or UPI id"
            case .phone: return "a phone number"
            case .houseNumber: return "a house or plot number"
            case .familyName: return "a family member's name"
            }
        }

        public var errorDescription: String? { "Not sent: it looked like it held \(what)." }
    }

    static func compile(_ patterns: [(Refused, String)]) -> [(Refused, NSRegularExpression)] {
        patterns.map { ($0.0, try! NSRegularExpression(pattern: $0.1, options: [.caseInsensitive])) }
    }

    /// Personal details and amounts: every kind of text meets these.
    static let personal = compile([
        (.email, #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#),
        // A UPI id: "name@okaxis", with no dot after the @.
        (.email, #"[A-Z0-9._-]+@[A-Z]{2,}\b"#),
        (.pan, #"\b[A-Z]{5}\s?[0-9]{4}\s?[A-Z]\b"#),
        (.phone, #"(?:\+?91[\s-]?)?\b[6-9]\d{4}[\s-]?\d{5}\b"#),
        // A masked card or account: "XXXX XXXX 1234", "**** 1234", "••1234".
        (.number, #"(?:[X*•]{2,}[\s-]?)+\d{2,4}\b"#),
        (.number, #"\d(?:[\s-]?\d){8,}"#),
        (.amount, #"(?:₹|\brs\.?|\binr\b|\$|\busd\b|\beur\b|£)\s?\d"#),
        // "5 lakh", "45L", "1.5Cr": a figure and its unit, never a list ("Sector 2, L Block" is not "2L").
        (.amount, #"\b\d+(?:[.,]\d+)*\s?(?:lakhs?|lacs?|crores?|cr|l|k|thousand|million|mn|billion|bn)\b"#),
        (.amount, #"\b\d{1,3}(?:,\d{2,3})+(?:\.\d+)?\b"#),
        (.amount, #"\b\d{3,}\.\d+\b"#),
    ])

    /// A security's name also meets these: a house or plot number written with its word ("Plot 45", "Flat B-12"), the
    /// "B-12" shape, a folio's slash ("91045678/12") and five or more digits in a row. Ordinary share, fund and bond names
    /// have none of them, so a place or a folio typed into a name (a new watchlist item opens as a share) never goes out.
    static let written = compile([
        (.houseNumber, #"\b(?:plot|house|h\.?\s?no|flat|door|kothi|villa|apartment|apt|unit|shop|block|khasra|survey|tower|wing|floor)\b\.?\s*(?:no\.?|number|#)?\s*[A-Z]?\s?-?\d+"#),
        (.houseNumber, #"\b[A-Z]{1,2}-\d{1,4}\b"#),
        (.number, #"\b\d+/\d+\b"#),
        (.number, #"\d{5,}"#),
    ])

    /// Free text that is neither a security nor a place also meets these: number runs with spaces or dashes, and an
    /// address that starts with its number.
    static let general = compile([
        (.number, #"\d(?:[\s-]?\d){4,}"#),
        (.houseNumber, #"^\s*[A-Z]\d{1,4}\s*,"#),
        (.houseNumber, #"^\s*\d{1,4}[A-Z]?\b[\s,]"#),
    ])

    /// In a place, a number is allowed only as a sector, phase or stage number, or as an ordinal ("5th", "3rd").
    static let allowedNumber = try! NSRegularExpression(
        pattern: #"(?:\b(?:sector|sec|phase|stage|nh)\s*-?\s*\d+[A-Z]?\b)|(?:\b\d+(?:st|nd|rd|th)\b)"#, options: [.caseInsensitive])
    static let anyDigit = try! NSRegularExpression(pattern: #"\d"#)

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

    public func check(_ text: String, as kind: Kind = .any) throws {
        var withoutCodes = text
        for m in Self.isinShape.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: withoutCodes), Self.isISIN(String(withoutCodes[r])) else { continue }
            withoutCodes.replaceSubrange(r, with: "ISIN")
        }
        let all = NSRange(withoutCodes.startIndex..., in: withoutCodes)
        for (refused, rule) in Self.personal where rule.firstMatch(in: withoutCodes, range: all) != nil { throw refused }
        switch kind {
        case .security:
            for (refused, rule) in Self.written where rule.firstMatch(in: withoutCodes, range: all) != nil { throw refused }
        case .place:
            // Every number must be an allowed one: take the allowed ones out, and anything with a digit left isn't sent.
            let left = Self.allowedNumber.stringByReplacingMatches(in: withoutCodes, range: all, withTemplate: " ")
            if Self.anyDigit.firstMatch(in: left, range: NSRange(left.startIndex..., in: left)) != nil { throw Refused.houseNumber }
        case .any:
            for (refused, rule) in Self.written + Self.general where rule.firstMatch(in: withoutCodes, range: all) != nil { throw refused }
        }
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        if names.contains(where: words.contains) { throw Refused.familyName }
    }

    /// A request's address: each query value on its own, decoded and without the quotes a search adds, so a rule that
    /// reads the start of a name sees it as the name. The address and path themselves are the app's own (a fixed feed
    /// or service address, set in code), so what can carry a family detail is what the app puts in the query.
    public func check(_ url: URL, as kind: Kind = .any) throws {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Refused.number }
        for item in parts.queryItems ?? [] {
            guard let value = item.value else { continue }
            // The search's own settings (language, region) are the app's; the search words are checked as `kind`.
            let words = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ").union(.whitespacesAndNewlines))
            try check(words, as: item.name == "q" ? kind : .any)
        }
    }
}
