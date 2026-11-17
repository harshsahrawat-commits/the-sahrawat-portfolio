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
}
