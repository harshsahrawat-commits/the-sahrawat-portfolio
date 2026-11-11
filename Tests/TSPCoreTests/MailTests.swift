import XCTest
@testable import TSPCore

final class MailTests: XCTestCase {
    /// Google's redirect back to the Mac is caught on 127.0.0.1 and answered with a "done" page.
    func testLoopbackListenerCatchesRedirect() async throws {
        let listener = try LoopbackListener()
        let port = try await listener.start()
        defer { listener.stop() }
        XCTAssertGreaterThan(port, 0)
        async let query = listener.waitForRedirect(timeout: 10)
        try await Task.sleep(nanoseconds: 200_000_000)
        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/?code=made-up-code&state=abc")!)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("You can close this tab"))
        let q = try await query
        XCTAssertEqual(q["code"], "made-up-code")
        XCTAssertEqual(q["state"], "abc")
    }

    func testIMAPUIDParsing() {
        XCTAssertEqual(IMAPClient.uid(in: "* 12 FETCH (UID 4567 BODY[HEADER.FIELDS (FROM)] "), 4567)
        XCTAssertEqual(IMAPClient.quote("a\"b\\c"), "\"a\\\"b\\\\c\"")
    }

    func testTimestampParsing() {
        XCTAssertNotNil(Timestamp.parse("2026-11-11T15:30:00.123456+05:30"))
        XCTAssertNotNil(Timestamp.parse("2026-11-11 15:30:00+05"))
        XCTAssertNotNil(Timestamp.parse("2026-11-11T10:00:00Z"))
    }
}
