/// An email address, as every rule that hides or refuses one reads it (issue #79). The name and the site may use
/// letters and digits from any language, so "mother@exämple.in" and "राम@उदाहरण.भारत" are addresses too; a site ends in
/// letters or in its "xn--" form. One shape for all of them, so a rule can't fall behind the others.
enum EmailPattern {
    static let text = #"[\p{L}\p{M}\p{N}._%+-]+@[\p{L}\p{M}\p{N}-]+(?:\.[\p{L}\p{M}\p{N}-]+)*\.(?:xn--[\p{L}\p{M}\p{N}-]+|[\p{L}\p{M}]{2,})"#
}
