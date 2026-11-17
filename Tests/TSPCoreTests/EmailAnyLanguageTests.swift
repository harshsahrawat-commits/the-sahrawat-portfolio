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
    }

    func testTheSecretGuardSeesAnEmailNotAPassword() {
        XCTAssertFalse(SecretGuard.holdsSecret("Write to mother1@exämple.in after the meeting"))
        XCTAssertFalse(SecretGuard.holdsSecret("Write to mother1@example.in after the meeting"))
        XCTAssertTrue(SecretGuard.holdsSecret("the wifi is Kx9#mmp2"), "a password shape is still caught")
    }

    func testTheStatementCleanerHidesThem() {
        let redacted = Redactor().redact("Statement sent to mother@exämple.in on 1 Nov").text
        XCTAssertFalse(redacted.contains("exämple"), redacted)
        XCTAssertFalse(redacted.contains("mother@"), redacted)
    }
}
