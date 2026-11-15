import Foundation

/// Memory never holds a password, PIN, one-time code or key (CLAUDE.md: passwords are never in the database or in
/// anything sent to Claude). This fixed check runs on the Mac before a note is saved and before the Haiku check, so an
/// obvious secret is never stored or sent. It refuses any note that names one, even only to say where it is kept
/// ("keeps his passwords in the keychain"): a tight word list that errs towards refusing. Words are bordered by letters
/// only, as in AmountGuard, so "PIN1234" counts but "opinion", "spinning" and "hotpot" don't. A bare "token" is left
/// out, since "token money" is the usual advance on a property.
public enum SecretGuard {
    private static let patterns: [NSRegularExpression] = [
        // password, passwd, passcode, passphrase, PIN, OTP, CVV or CVC (with an optional 2), in any case.
        #"(?<![a-z])(?:passwords?|passwd|passcodes?|passphrases?|pins?|otps?|cvv2?|cvc2?)(?![a-z])"#,
        // one-time code, one time PIN (one-time password and passcode are caught above).
        #"(?<![a-z])one[\s-]*time[\s-]*(?:codes?|pins?)(?![a-z])"#,
        // API key, secret key, private key, access key.
        #"(?<![a-z])(?:api|secret|private|access)[\s_-]*keys?(?![a-z])"#,
        // API, access, auth, bearer, refresh, session or secret token.
        #"(?<![a-z])(?:api|access|auth|bearer|refresh|session|secret)[\s_-]*tokens?(?![a-z])"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    public static func holdsSecret(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, options: [], range: range) != nil }
    }
}
