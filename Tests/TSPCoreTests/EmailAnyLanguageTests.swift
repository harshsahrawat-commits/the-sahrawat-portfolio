import XCTest
@testable import TSPCore

/// Issue #79: an email address with letters from any language is hidden on its way to Claude, refused by the outgoing
/// check, not taken for a password by the secret guard, and hidden by the statement cleaner. Made-up addresses only.
final class EmailAnyLanguageTests: XCTestCase {
    let addresses = ["mother@exämple.in", "राम@उदाहरण.भारत", "someone@例え.jp", "Ämma@example.in",
                     "someone@xn--exmple-cua.xn--h2brj9c", "made.up@example.co.in"]

    func testTheNoteCleanerHidesThemAll() {
        for address in addresses {
            XCTAssertEqual(MemoryTools.clean("Write to \(address) today."), "Write to [email address] today.", address)
        }
        // Nothing else is touched.
        XCTAssertEqual(MemoryTools.clean("Mother's café visit at 5 @ the club"), "Mother's café visit at 5 @ the club")
    }

    func testTheOutgoingCheckRefusesThem() {
        let check = OutgoingCheck(people: [])
        for address in addresses {
            XCTAssertThrowsError(try check.check("news about \(address)", as: .any), address) { error in
                XCTAssertEqual(error as? OutgoingCheck.Refused, .email, address)
            }
            XCTAssertThrowsError(try check.check(address, as: .security), address)
        }
        XCTAssertNoThrow(try check.check("Société Générale", as: .security))
        // A dot anywhere in the site is still refused, as before.
        XCTAssertThrowsError(try check.check("news a@.example.com", as: .any))
    }

    func testTheSecretGuardSeesAnEmailNotAPassword() {
        XCTAssertFalse(SecretGuard.holdsSecret("Write to mother1@exämple.in after the meeting"))
        XCTAssertFalse(SecretGuard.holdsSecret("Write to mother1@example.in after the meeting"))
        XCTAssertTrue(SecretGuard.holdsSecret("the wifi is Kx9#mmp2"), "a password shape is still caught")
        XCTAssertTrue(SecretGuard.holdsSecret("locker is Pa55@w0rd.xn--1"), "a made-up xn-- ending isn't an address")
    }

    func testTheStatementCleanerHidesThem() {
        let redacted = Redactor().redact("Statement sent to mother@exämple.in on 1 Nov").text
        XCTAssertFalse(redacted.contains("exämple"), redacted)
        XCTAssertFalse(redacted.contains("mother@"), redacted)
        // Statements are often in capitals: an upper-case xn-- ending is hidden whole.
        let capitals = Redactor().redact("SENT TO SOMEONE@XN--EXMPLE-CUA.XN--H2BRJ9C TODAY").text
        XCTAssertFalse(capitals.contains("H2BRJ9C"), capitals)
        XCTAssertFalse(capitals.contains("SOMEONE"), capitals)
    }

    /// A long run of letters with no space (a PDF in Hindi whose spaces were lost) is read quickly, as before.
    func testALongRunOfLettersIsQuick() {
        let run = String(repeating: "क", count: 20_000)
        for text in [run, "x@" + run, run + "@" + run] {
            let start = Date()
            _ = MemoryTools.clean(text)
            _ = Redactor().redact(text)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.0, "\(text.count) characters")
        }
    }

    /// From review round 1, finding 1: the password guard lets off a real address only. Words merely shaped like one
    /// (a dot right after the @, a double dot, a made-up xn-- ending) are refused, also through a real note save.
    func testThePasswordGuardLetsOffRealAddressesOnly() async throws {
        for word in ["Raj123@.Com", "Kavita55@.In", "tiger@12..in", "Qwerty@12.xn--abc", "tiger@.in"] {
            XCTAssertTrue(SecretGuard.holdsSecret("the locker code is \(word)"), word)
        }
        for real in ["mother1@exämple.in", "mother1@example.in", "made.up7@example.co.in"] {
            XCTAssertFalse(SecretGuard.holdsSecret("write to \(real)"), real)
        }
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        try await MemorySchema.ensure(t.db)
        let memory = MemoryStore(db: t.db, paths: t.paths)
        for word in ["Raj123@.Com", "Kavita55@.In", "tiger@12..in", "Qwerty@12.xn--abc"] {
            do {
                _ = try await memory.remember(person: nil, kind: .fact, body: "The made-up locker opens with \(word)", source: "chat", by: .you)
                XCTFail("saved: \(word)")
            } catch {
                XCTAssertEqual(error as? MemoryError, .holdsSecret, word)
            }
        }
    }

    /// From review round 1, finding 2: a second address glued to the first is hidden too, whatever joins them.
    func testAGluedSecondAddressIsHidden() {
        for join in ["-", "%2C", "%20", "+", "_", "5", ",", " "] {
            let text = "Mail a@b.com\(join)mother@gmail.com today"
            let cleaned = MemoryTools.clean(text)
            XCTAssertFalse(cleaned.contains("mother"), "\(join): \(cleaned)")
            XCTAssertFalse(cleaned.contains("@"), "\(join): \(cleaned)")
            XCTAssertFalse(Redactor().redact(text).text.contains("mother@"), join)
        }
    }

    /// Main's old rules and the new ones, side by side over made-up text: everything the old cleaner or statement
    /// cleaner hid stays hidden, everything the old outgoing check refused is refused, and every word the old password
    /// guard caught is caught.
    func testNothingTheOldRulesCaughtIsLost() {
        let oldClean = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}"#, options: [.caseInsensitive])
        let oldOutgoing = try! NSRegularExpression(pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
        let oldRedactor = try! NSRegularExpression(pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#)
        let oldGuardAddress = try! NSRegularExpression(pattern: #"^[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)*\.[A-Z]{2,}$"#, options: [.caseInsensitive])
        let samples = [
            "mother@example.in", "Write to mother@example.in today", "MOTHER@EXAMPLE.IN", "first.last+tag@sub.example.co.uk",
            "a@b.com-mother@gmail.com", "a@b.com%2Cmother@gmail.com", "a@b.com%20mother@gmail.com", "a@b.com+mother@gmail.com",
            "a@b.com_mother@gmail.com", "a@b.com5mother@gmail.com", "x@y.co.in,z@w.org", "a@b.cc.dd@e.ff", "ab@cd@ef.gh",
            "Raj123@.Com", "Kavita55@.In", "tiger@12..in", "Qwerty@12.xn--abc", "a@.example.com", "a@..example.com",
            "user@localhost", "@example.com", "name@", "anand@okaxis", "9876543210@ybl", "ä.mother@example.in", "©mother@example.in",
            "https://example.com/mother@example.in", "mailto:mother@example.in", "(mother@example.in)", "mother@example.in.",
            "e-mail: a_b@c-d.example", "x@y.z", "pass: Kx9#mmp2", "Pa55@w0rd.de", "Kät3@safe.de", "a1@b2.c3.de", "someone@x.xn--h2brj9c",
            "SOMEONE@XN--EXMPLE-CUA.XN--H2BRJ9C", "मेलmother@example.in", "mother@example.inमें", "a@b.com-c@d.com-e@f.com",
        ]
        let check = OutgoingCheck(people: [])
        let symbols = CharacterSet(charactersIn: "@#$!%&*")
        let edges = CharacterSet(charactersIn: ".,;:()[]{}\"'’“”?")
        for s in samples {
            let all = NSRange(s.startIndex..., in: s)
            let cleaned = MemoryTools.clean(s)
            for m in oldClean.matches(in: s, range: all) {
                let part = String(s[Range(m.range, in: s)!])
                XCTAssertFalse(cleaned.contains(part), "the note cleaner lost \(part) in \(s): \(cleaned)")
            }
            let redacted = Redactor().redact(s).text
            for m in oldRedactor.matches(in: s, range: all) {
                let part = String(s[Range(m.range, in: s)!])
                XCTAssertFalse(redacted.contains(part), "the statement cleaner lost \(part) in \(s): \(redacted)")
            }
            if oldOutgoing.firstMatch(in: s, range: all) != nil {
                XCTAssertThrowsError(try check.check(s, as: .any), "the outgoing check lost \(s)")
            }
            // The old guard's word rule: letters, digits and a symbol, and not the old address shape.
            let oldCaught = s.split(whereSeparator: \.isWhitespace).contains { raw in
                let w = raw.trimmingCharacters(in: edges)
                return w.contains(where: \.isLetter) && w.contains(where: \.isNumber) && w.unicodeScalars.contains(where: symbols.contains)
                    && oldGuardAddress.firstMatch(in: w, range: NSRange(w.startIndex..., in: w)) == nil
            }
            // The one deliberate difference (issue #79): a real address with a non-English letter is let off like an
            // English one ("Kat3@safe.de" always was); main refused it only because it didn't know the letter.
            if oldCaught && s != "Kät3@safe.de" { XCTAssertTrue(SecretGuard.holdsSecret(s), "the password guard lost \(s)") }
        }
    }

    /// From review round 2, the rule as one invariant: every span the note cleaner would hide is a real address, or the
    /// password guard refuses the text. So the money check, which sees a hidden span only as "[email address]", is blind
    /// to real addresses and nothing else. Checked over made-up text built from every joining and wrapping character.
    static let realShapes = ["mother@example.in", "mother@exämple.in", "राम@उदाहरण.भारत", "a.b+c@sub.example.co.uk", "someone@例え.jp"]
    static let fakeShapes = ["Sunny@.Home", "tiger@..in", "x@ab..cd", "Qwerty@12.xn--abc", "a@.example.com", "Raj@.Com", "n@-.de", "z@x.y.-.ab"]
    static let wrappers: [(String, String)] = [
        ("", ""), ("‘", "’"), ("’", "‘"), ("“", "”"), ("„", "“"), ("«", "»"), ("‹", "›"), ("<", ">"), ("(", ")"), ("[", "]"), ("{", "}"),
        ("\"", "\""), ("'", "'"), ("`", "`"), ("=", ""), ("/", "/"), ("\\", ""), ("*", "*"), ("|", "|"), ("~", ""), ("^", ""), ("!", "!"),
        ("#", ""), ("&", "&"), (":", ";"), ("\n", "\n"), ("\t", "\t"), ("मेल", "में"), ("連絡先は", "まで"), ("é", "ü"), ("١", "٢"), ("—", "—"),
    ]
    static func generated() -> [String] {
        var out: [String] = []
        for shape in realShapes + fakeShapes {
            for (open, close) in wrappers {
                let core = open + shape + close
                out += [core, "The made-up locker opens with \(core) today", "\(core) is the made-up code", "Write to \(core)"]
            }
        }
        // Two shapes glued or side by side.
        for a in realShapes + fakeShapes { for b in fakeShapes + realShapes { for join in ["-", ",", " ", "\n", "‘", "%2C", "_", "+", "5"] {
            out.append("Mail \(a)\(join)\(b) now")
        } } }
        return out
    }

    func testEveryHiddenSpanIsARealAddressOrTheGuardRefuses() {
        var checked = 0, refused = 0
        for text in Self.generated() {
            let spans = EmailPattern.hiding.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .map { String(text[Range($0.range, in: text)!]) }
            if spans.contains(where: { !EmailPattern.isRealAddress($0) }) {
                XCTAssertTrue(SecretGuard.holdsSecret(text), "a span the money check can't see, and the guard let it pass: \(text.debugDescription) \(spans)")
                refused += 1
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 2_000)
        XCTAssertGreaterThan(refused, 500)
        // And the guard doesn't refuse a real address on its own, however it's wrapped. A wrapper made of digits (١…٢)
        // gives the word digits, letters and an @, the password shape main refused too, so those are left out here.
        for shape in Self.realShapes { for (open, close) in Self.wrappers where !(open + close).contains(where: \.isNumber) {
            XCTAssertFalse(SecretGuard.holdsSecret("Write to \(open)\(shape)\(close) today"), "\(open)\(shape)\(close)")
        } }
    }

    /// The two places that save or check a note both go through the guard: a fake shape in curly quotes is refused by
    /// the note store, and by the money check before anything is sent.
    func testTheNoteStoreAndTheMoneyCheckBothRefuseIt() async throws {
        let t = try TestDatabase(); defer { t.close() }
        try await Schema.migrate(t.db)
        try await MemorySchema.ensure(t.db)
        let text = "The made-up locker opens with ‘Sunny@.Home’"
        do {
            _ = try await MemoryStore(db: t.db, paths: t.paths).remember(person: nil, kind: .fact, body: text, source: "chat", by: .you)
            XCTFail("saved")
        } catch { XCTAssertEqual(error as? MemoryError, .holdsSecret) }
        let call = StandInCall(.answer(StreamCollector.Answer(text: #"{"has_money_amount": false, "has_secret": false, "field": "none"}"#,
                                                              usage: TokenUsage(), model: "claude-haiku-5-5", stopReason: "end_turn")))
        do {
            try await MoneyCheck(call: call, db: t.db).check(wording: text)
            XCTFail("passed")
        } catch { XCTAssertEqual(error as? MemoryError, .holdsSecret) }
        XCTAssertTrue(call.bodies.isEmpty, "nothing is sent")
    }
}
