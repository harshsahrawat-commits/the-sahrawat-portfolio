import XCTest
@testable import TSPCore

/// The Mac's own check that no password, PIN, one-time code or key goes into a note (CLAUDE.md's password rule): every
/// word and shape it refuses, and the ordinary words it must let through. Made-up values only.
final class SecretGuardTests: XCTestCase {
    /// The reviewer's examples from rounds 1 and 2 of #57.
    func testTheReviewersExamples() {
        for text in ["The made-up CAS PDF password is tigerpass", "Mother's UPI MPIN is tiger", "Riya's CDSL TPIN is tiger",
                     "Netbanking IPIN is tiger@12", "Net banking pwd is tiger@12", "Netbanking pw: Lotus@1987", "The pass code is tiger",
                     "Locker pass word is tiger", "The security code on the letter",
                     // Round 3.
                     "Harsh's email pass for the statements inbox is tiger", "Riya's Gmail credentials are riya and tiger", "Net banking pswd is tiger"] {
            XCTAssertTrue(SecretGuard.holdsSecret(text), text)
        }
    }

    /// Every word and phrase in the table, as written, in capitals, and as an English plural.
    func testEveryWordInTheTable() {
        XCTAssertGreaterThan(SecretGuard.words.count, 80)
        // English plurals, worked out here on their own (not by the code under test): a word ending in s, x, z, ch or sh
        // takes "es", any other "s".
        func plural(_ phrase: String) -> String {
            let last = phrase.split(separator: " ").last.map(String.init) ?? phrase
            return ["s", "x", "z", "ch", "sh"].contains(where: last.hasSuffix) ? phrase + "es" : phrase + "s"
        }
        for word in SecretGuard.words {
            for text in ["The \(word) is noted", "THE \(word.uppercased()) IS NOTED", "Both \(plural(word)) are noted", "\(word): noted"] {
                XCTAssertTrue(SecretGuard.holdsSecret(text), text)
            }
        }
    }

    /// Plurals written out in full, as people and CLAUDE.md write them.
    func testPlurals() {
        for text in ["Email passes are only in the keychain", "Harsh's email passes are tiger and lotus", "Both mail passes", "The e-mail passes",
                     "Her email passwords", "Two passkeys", "The pass-keys", "Both MPINs", "All OTPs", "The CVVs", "Riya's credentials",
                     "Old creds", "Sign-in codes", "The secret questions"] {
            XCTAssertTrue(SecretGuard.holdsSecret(text), text)
        }
    }

    /// The same words written with a hyphen, without a space, or glued to digits.
    func testTheWaysTheWordsAreWritten() {
        for text in ["Her m-pin", "Her M PIN", "the T-PIN for CDSL", "UPI-PIN", "upi_pin", "an ATM-PIN", "the one-time code", "One Time Password",
                     "2FA code", "her mpin1234", "Pass-word", "net-banking password", "Mother’s maiden name", "API_KEY", "client-secret",
                     "a seed-phrase", "the e-mail OTP", "her TOTP app", "the CVV2", "card-verification number", "pincode 122001",
                     "पासवर्ड है", "उसका पिन", "ओटीपी आया", "कूटशब्द", "कूट शब्द", "गुप्त कोड", "Kut shabd", "gupt-code",
                     "her e-mail pass", "the email_pass", "Mailpass", "his creds", "a pass-key", "the secret-code", "Access_code",
                     "the unlock code", "Sign-in code", "signin code", "Sign In Code", "the log-in code", "loginCode"] {
            XCTAssertTrue(SecretGuard.holdsSecret(text), text)
        }
    }

    /// Shapes, whatever the words: key prefixes, long mixed runs, and a word that mixes letters, digits and a symbol.
    func testTheShapesOfSecrets() {
        let filler = "a1B2c3D4e5F6g7H8i9J0kLmNoPqRsTuV"
        // Built at run time, so no key-shaped text sits in the source.
        let prefixes = ["sk-" + "ant-api03-", "sk-" + "proj-", "gh" + "p_", "gh" + "o_", "github" + "_pat_", "xo" + "xb-", "xo" + "xp-", "AK" + "IA", "AI" + "za", "ey" + "J"]
        for prefix in prefixes {
            let key = prefix + (prefix == "AK" + "IA" ? "QWERTYUIOPASDFGH" : filler)
            XCTAssertTrue(SecretGuard.holdsSecret("The key is \(key) for now"), prefix)
        }
        XCTAssertTrue(SecretGuard.holdsSecret("-----" + "BEGIN PRIVATE KEY-----"))
        XCTAssertTrue(SecretGuard.holdsSecret("It is \(filler) on the card"), "a run of 20 or more letters and digits")
        for word in ["tiger@12", "Lotus@1987", "Riya#2026", "tiger1!", "50%Lotus", "Sun&Moon7", "star*99"] {
            XCTAssertTrue(SecretGuard.holdsSecret("It is \(word)."), word)
        }
    }

    /// Ordinary words and notes that must still pass.
    func testOrdinaryWordsPass() {
        for text in ["Riya does spin class", "Mother's opinion matters", "The pinnacle of the year", "Shopping on Sunday", "Happiness first",
                     "A pine table", "The pinned list", "Her passport is renewed", "A passenger seat", "The bypass road", "A compass",
                     "A new keyboard", "The key point", "A monkey toy", "Turkey trip", "The secretary called", "Paid the token money for the flat",
                     "The key reason is the location", "Bought in 2019", "Arjun is opinionated", "Pinky plans a trip", "The spare key is with the neighbour",
                     "Keys to the flat are with Riya", "The hotpot place", "A compassionate choice", "The keypad lock", "Ottoman sofa",
                     "Statements go to riya.sharma1987@example.com", "The fund's ISIN is INE009A01021", "Riya moved to HDFC in 2025",
                     "Mother prefers paper statements", "Q3 results, #1 priority", "The flat is 3BHK", "Visit on 2026-12-01",
                     "Pine trees by the gate", "Riya bought pines", "Two spines of the book", "Pass keys to the tenant on Monday",
                     "A bus pass", "The boarding passes"] {
            XCTAssertFalse(SecretGuard.holdsSecret(text), text)
        }
    }
}
