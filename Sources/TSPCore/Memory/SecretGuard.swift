import Foundation

/// Memory never holds a password, PIN, one-time code or key (CLAUDE.md: passwords are never in the database or in
/// anything sent to Claude). This fixed check runs on the Mac before a note is saved and before the Haiku check. It
/// promises only what it names, and errs towards refusing within that:
/// - any note that names a secret in the word table below, even only to say where it is kept ("keeps his passwords in
///   the keychain"). Words are bordered by anything but a letter, so "MPIN1234" counts but "opinion", "spinning" and
///   "hotpot" don't;
/// - the shapes listed: a known key prefix (sk-, ghp_, AKIA, eyJ and the like, or a PEM block), one unbroken run of 20 or
///   more letters and digits that has both, and a word that mixes letters, digits and a symbol such as @ # $ ! % & *, the
///   way passwords are made ("tiger@12"). Email addresses are left out of the last one: they are hidden wherever a note
///   goes to Claude.
/// A secret written any other way ("logs in with tiger and his birth year") is left to the Haiku check, by design.
public enum SecretGuard {
    /// The words and phrases refused. A space between parts may be written as a space, a hyphen, an underscore or
    /// nothing; a hyphen only as a hyphen, an underscore or nothing ("pass-key": passkey and pass_key, but not "pass
    /// keys to the tenant"). Each may take its English plural: "es" after s, x, z, ch or sh (passes), "s" otherwise.
    /// Each is a whole word, bordered by anything but a letter.
    static let words: [String] = [
        // Passwords, with common misspellings.
        "password", "passwd", "pwd", "pw", "pass word", "pass code", "passcode", "passphrase", "pass phrase",
        "pasword", "passward", "passwrd", "paswd", "paswrd",
        // PINs, as whole words, never "pin" inside another word. "PIN code" is refused too; the postal number would be anyway.
        "pin", "m pin", "t pin", "ipin", "upipin", "upi pin", "atm pin", "card pin", "debit card pin", "login pin", "app pin",
        "kite pin", "2fa pin", "pin no", "pin number", "pincode",
        // One-time and login codes.
        "otp", "totp", "one time password", "one time code", "verification code", "security code", "auth code",
        "authentication code", "2fa code", "backup code", "recovery code",
        // Bank and broker secrets.
        "transaction password", "txn password", "trading password", "login password", "profile password", "secondary password",
        "net banking password", "grid card", "grid value", "secret question", "secret answer", "security question",
        "security answer", "memorable word", "mother's maiden name",
        // Card.
        "cvv", "cvv2", "cvc", "cvn", "card verification",
        // Keys. A bare "token" stays allowed: "token money" is the usual advance on a property.
        "api key", "secret key", "private key", "access key", "api token", "access token", "auth token", "bearer token",
        "refresh token", "session token", "secret token", "client secret", "seed phrase", "recovery phrase",
        // Hindi in Devanagari, and Hinglish.
        "पासवर्ड", "पिन", "ओटीपी", "कूटशब्द", "कूट शब्द", "गुप्त कोड", "kut shabd", "gupt code",
        // Round 3: email passes (CLAUDE.md's own term), credentials, and other codes.
        "email pass", "e mail pass", "email password", "mail pass", "credential", "creds", "pswd", "pass-key",
        "secret code", "access code", "unlock code", "sign in code", "login code", "log in code",
    ]

    /// The words as one pattern, each phrase with its parts' joins and its own plural.
    private static let wordPattern: NSRegularExpression = {
        let phrases = words.map { phrase -> String in
            let lower = phrase.lowercased()
            let body = lower.split(separator: " ").map { part in
                part.split(separator: "-")
                    .map { NSRegularExpression.escapedPattern(for: String($0)).replacingOccurrences(of: "'", with: "['’]?") }
                    .joined(separator: "[_-]?")
            }.joined(separator: #"[\s_-]*"#)
            let plural = ["s", "x", "z", "ch", "sh"].contains(where: lower.hasSuffix) ? "(?:es)?" : "s?"
            return body + plural
        }
        let pattern = #"(?<![\p{L}\p{M}])(?:"# + phrases.joined(separator: "|") + #")(?![\p{L}\p{M}])"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// The shapes of keys, case as written.
    private static let shapes: [NSRegularExpression] = [
        // Anthropic and other sk- keys, GitHub, Slack, AWS, Google and JWT tokens, by their prefixes.
        #"(?<![A-Za-z0-9])(?:sk-[A-Za-z0-9_-]{8,}|gh[po]_[A-Za-z0-9]{8,}|github_pat_[A-Za-z0-9_]{8,}|xox[bp]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{12,}|AIza[0-9A-Za-z_-]{16,}|eyJ[A-Za-z0-9_-]{10,})"#,
        // A PEM block.
        #"-----BEGIN"#,
        // One unbroken run of 20 or more letters and digits (base64 included) that has both.
        #"(?<![A-Za-z0-9+/=_])(?=[A-Za-z0-9+/=_]*[A-Za-z])(?=[A-Za-z0-9+/=_]*[0-9])[A-Za-z0-9+/=_]{20,}"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// A real address is let off; a word only shaped like one (a dot right after the @, a made-up ending) is not. Such a
    /// word would be hidden on its way to the money check, so that check couldn't judge it either.
    private static let address = try! NSRegularExpression(pattern: "^" + EmailPattern.strict + "$")
    private static let addressShaped = try! NSRegularExpression(pattern: "^" + EmailPattern.text + "$")
    private static let symbols = CharacterSet(charactersIn: "@#$!%&*")
    private static let edges = CharacterSet(charactersIn: ".,;:()[]{}\"'’“”?")

    public static func holdsSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if wordPattern.firstMatch(in: text, options: [], range: range) != nil { return true }
        if shapes.contains(where: { $0.firstMatch(in: text, options: [], range: range) != nil }) { return true }
        return text.split(whereSeparator: \.isWhitespace).contains { raw in
            let word = raw.trimmingCharacters(in: edges)
            let whole = NSRange(word.startIndex..., in: word)
            let isAddress = address.firstMatch(in: word, options: [], range: whole) != nil
            if !isAddress && addressShaped.firstMatch(in: word, options: [], range: whole) != nil { return true }
            guard word.contains(where: \.isLetter), word.contains(where: \.isNumber), word.unicodeScalars.contains(where: symbols.contains) else {
                return false
            }
            return !isAddress
        }
    }
}
