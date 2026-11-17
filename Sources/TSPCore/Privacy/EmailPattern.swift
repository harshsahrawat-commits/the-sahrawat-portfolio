import Foundation

/// An email address, as every rule reads it (issue #79). The name and the site may use letters and digits from any
/// language, so "mother@exämple.in" and "राम@उदाहरण.भारत" are addresses too.
enum EmailPattern {
    /// For hiding and refusing: anything shaped like an address. A site ends in letters or an "xn--" form, in any case,
    /// and dots anywhere in it still count ("a@.example.com"). A match starts where a run of address characters starts,
    /// so a long run of letters with no @ is read once, quickly; or right where the last match ended, so a second
    /// address glued to the first ("a@b.com-mother@example.com") is hidden too.
    static let text = #"(?:\G|(?<![\p{L}\p{M}\p{N}._%+-]))[\p{L}\p{M}\p{N}._%+-]++@[\p{L}\p{M}\p{N}.-]*\.(?:(?i:xn--)[a-zA-Z0-9]{2,}(?:-[a-zA-Z0-9]+)*|[\p{L}\p{M}]{2,})"#

    /// For letting a word off as an address (the password guard): a real address only, every part of the site
    /// non-empty and the site ending in letters, as before issue #79 but in any language.
    static let strict = #"[\p{L}\p{M}\p{N}._%+-]++@[\p{L}\p{M}\p{N}-]+(?:\.[\p{L}\p{M}\p{N}-]+)*\.[\p{L}\p{M}]{2,}"#

    /// What the note cleaner hides, compiled once: the password guard reads the very same spans, so the two can't differ.
    static let hiding = try! NSRegularExpression(pattern: text, options: [.caseInsensitive])
    /// A whole span that is a real address.
    static let strictWhole = try! NSRegularExpression(pattern: "^" + strict + "$", options: [.caseInsensitive])

    static func isRealAddress(_ span: String) -> Bool {
        strictWhole.firstMatch(in: span, range: NSRange(span.startIndex..., in: span)) != nil
    }
}
