import XCTest
@testable import TSPCore

/// The live check's own checks, on stand-ins: nothing is sent and nothing is spent.
final class AskCheckTests: XCTestCase {
    func testAmountsAreReadAsPeopleWriteThem() {
        XCTAssertTrue(AskCheck.says("about ₹8.05 lakh", 804_923.75))
        XCTAssertTrue(AskCheck.says("₹8,04,924 is left", 804_923.75))
        XCTAssertTrue(AskCheck.says("**₹1.35 crore**", 13_500_000))
        XCTAssertTrue(AskCheck.says("₹1.35 Cr", 13_500_000))
        XCTAssertTrue(AskCheck.says("35 shares", 35))
        XCTAssertFalse(AskCheck.says("₹8.15 lakh", 804_923.75))
        XCTAssertFalse(AskCheck.says("₹1 crore", 13_500_000))
        XCTAssertFalse(AskCheck.says("36 shares", 35))
        XCTAssertFalse(AskCheck.says("8.3%", 8.4))
        XCTAssertTrue(AskCheck.says("120g of gold", 120))
        XCTAssertFalse(AskCheck.says("120th", 12))
    }

    func testDatesAreReadAsPeopleWriteThem() {
        for said in ["on 7 January 2027", "January 7, 2027", "7th Jan", "2027-01-07"] { XCTAssertTrue(AskCheck.says(said, day: "2027-01-07"), said) }
        for said in ["17 January 2027", "January 17", "7 June"] { XCTAssertFalse(AskCheck.says(said, day: "2027-01-07"), said) }
    }

    struct NoNews: ResearchCall { func send(_ body: JSONValue) async throws -> JSONValue { throw URLError(.notConnectedToInternet) } }
    struct NoWider: WiderCall { func send(_ body: JSONValue, key: String) async throws -> JSONValue { throw URLError(.notConnectedToInternet) } }

    func services(_ model: StandInAssistant) -> AskCheck.Services {
        .init(model: model, money: DemoNewsCall(), research: NoNews(), wider: NoWider(), secrets: MemorySecretStore())
    }

    /// An assistant that only says "Done." is found out: a question that asks for a figure or a change is marked wrong,
    /// and every right answer was found in the sample family's records.
    func testAnEmptyAnswerIsMarkedWrong() async throws {
        let r = try await AskCheck.run(services(StandInAssistant([], repeating: StandInAssistant.say("Done."))), stopAt: 100)
        let right = r.lines.filter(\.passed).map(\.name)
        XCTAssertEqual(right, ["The daily news run"])
        XCTAssertFalse(r.lines.flatMap(\.problems).contains { $0.contains("The sample has no figure") }, "\(r.lines.flatMap(\.problems))")
        XCTAssertGreaterThanOrEqual(r.lines.count, 40)
        XCTAssertTrue(AskCheck.report(r).contains("WRONG: Net worth"))
    }

    /// Once the limit is spent, nothing more is sent to Claude.
    func testItStopsAtItsLimit() async throws {
        let model = StandInAssistant([], repeating: StandInAssistant.say("Done."))
        let r = try await AskCheck.run(services(model), stopAt: 0.001)
        XCTAssertEqual(model.requests.count, 1)
        XCTAssertTrue(r.lines.last!.problems.joined().contains("spending limit"), "\(r.lines.last!.problems)")
    }
}
