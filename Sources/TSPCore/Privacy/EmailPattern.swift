/// An email address, as every rule that hides or refuses one reads it (issue #79). The name and the site may use
/// letters and digits from any language, so "mother@exämple.in" and "राम@उदाहरण.भारत" are addresses too; a site ends in
/// letters or in a real "xn--" form, in any case. Dots anywhere in the site still count ("a@.example.com"). The name
/// starts where a run of address characters starts, so a long run of letters with no @ is read once, quickly. One shape,
/// case-proof in itself, so no rule can read an address differently from the others.
enum EmailPattern {
    static let text = #"(?<![\p{L}\p{M}\p{N}._%+-])[\p{L}\p{M}\p{N}._%+-]++@[\p{L}\p{M}\p{N}.-]*\.(?:(?i:xn--)[a-zA-Z0-9]{2,}(?:-[a-zA-Z0-9]+)*|[\p{L}\p{M}]{2,})"#
}
