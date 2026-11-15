import XCTest
@testable import TSPCore

/// What the Ask tab reads and sends (build step 5a): the page note, a chat's messages with ids, its change cards, and
/// the sample family's stand-in assistant. Made-up records only; nothing reaches Claude.
final class AskTabTests: XCTestCase {
    func testThePageNote() {
        XCTAssertEqual(AssistantInstructions.pageNote(page: "Fixed deposits", person: nil),
                       "Asked on the Fixed deposits page, showing everyone's figures.")
        XCTAssertEqual(AssistantInstructions.pageNote(page: "Properties", person: "Mother", item: "the property with id 4"),
                       "Asked on the Properties page, showing Mother's figures. Open: the property with id 4.")
    }

    /// The sample family's stand-in looks figures up and makes changes with the real tools; the chat shows each change
    /// with its card after the message that asked for it, and Undo marks the card undone.
    func testTheSampleStandInAndChangeCards() async throws {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspk-\(UUID().uuidString.prefix(6)) Sample", isDirectory: true))
        let engine = SampleHousehold.engine(paths: paths)
        try await engine.start()
        defer { Task { await engine.stop(); try? SampleHousehold.remove(paths) } }
        _ = try await SampleHousehold.load(into: engine)
        let assistant = Assistant(engine: engine, model: DemoAssistant(), today: { "2026-11-15" })
        let started = Date().addingTimeInterval(-1)

        let first = try await assistant.ask(.init("What is the family worth today?", pageNote: AssistantInstructions.pageNote(page: "Home", person: nil)))
        XCTAssertEqual(first.ending, .answered)
        XCTAssertTrue(first.answer.contains("The sample family is worth ₹"), first.answer)
        XCTAssertEqual(first.dollars, 0, "the stand-in costs nothing")
        let chat = try XCTUnwrap(first.chat)
        let newest = try await assistant.newestChat(since: started)
        XCTAssertEqual(newest, chat)

        let deposits = try await assistant.ask(.init("Which deposits mature in the next 90 days?"), in: chat)
        XCTAssertTrue(deposits.answer.contains("fixed deposit"), deposits.answer)

        let second = try await assistant.ask(.init("Watch Example Share for me"), in: chat)
        XCTAssertTrue(second.answer.hasPrefix("Done."), second.answer)
        let saved = try await assistant.savedMessages(in: chat)
        let changes = try await assistant.changes(in: chat)
        XCTAssertEqual(changes.count, 1)
        let change = try XCTUnwrap(changes.first)
        XCTAssertEqual(change.label, "Add to watchlist: Example Share")
        XCTAssertFalse(change.undone)
        XCTAssertFalse(change.isUndo)
        let asked = try XCTUnwrap(saved.first { $0.id == change.messageId })
        XCTAssertEqual(asked.message.toolUses.first?["name"], "change_watchlist", "the card goes after the message that asked for it")

        _ = try await engine.store.undo(batch: change.id)
        let after = try await assistant.changes(in: chat)
        XCTAssertEqual(after.first?.undone, true)
        let watched = try await engine.store.watchlist(person: nil).filter { $0.name == "Example Share" }
        XCTAssertTrue(watched.isEmpty)
        await engine.stop()
    }
}
