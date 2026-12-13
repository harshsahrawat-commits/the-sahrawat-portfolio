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
        XCTAssertTrue(first.answer.contains("The family is worth ₹"), first.answer)
        XCTAssertEqual(first.dollars, 0, "the stand-in costs nothing")
        let chat = try XCTUnwrap(first.chat)
        let newest = try await assistant.newestChat(since: started)
        XCTAssertEqual(newest, chat)

        let deposits = try await assistant.ask(.init("Which deposits mature in the next 90 days?"), in: chat)
        XCTAssertTrue(deposits.answer.contains("fixed deposit"), deposits.answer)

        let payments = try await assistant.ask(.init("What do we have to pay in the next month?"), in: chat)
        XCTAssertTrue(payments.answer.contains("coming up"), payments.answer)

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

        // Removing it is the app's own question: typing doesn't remove it, the Yes on its card does.
        let remove = try await assistant.ask(.init("Remove Example Share from the watchlist"), in: chat)
        XCTAssertTrue(remove.answer.contains("The app is asking you below"), remove.answer)
        var held = try await assistant.heldChanges(in: chat)
        XCTAssertEqual(held.map(\.status), ["waiting"])
        XCTAssertEqual(held.first?.ask, "Remove Example Share (EXMPL.NS) from the watchlist?")
        let typed = try await assistant.ask(.init("yes"), in: chat)
        XCTAssertTrue(typed.answer.contains("press Yes or No on its card"), typed.answer)
        var watched = try await engine.store.watchlist(person: nil).filter { $0.name == "Example Share" }
        XCTAssertEqual(watched.count, 1, "a typed yes removes nothing")
        try await assistant.release(try XCTUnwrap(held.first).id)
        held = try await assistant.heldChanges(in: chat)
        XCTAssertEqual(held.first?.status, "done")
        watched = try await engine.store.watchlist(person: nil).filter { $0.name == "Example Share" }
        XCTAssertTrue(watched.isEmpty, "the Yes removed it")
        let cards = try await assistant.changes(in: chat)
        XCTAssertEqual(cards.map(\.label), ["Add to watchlist: Example Share", "Remove Example Share (EXMPL.NS) from the watchlist"])

        // A Yes cut off part way shows as stuck after a few minutes, and can then be answered again, here with No.
        _ = try await assistant.ask(.init("Remove Example Share from the watchlist"), in: chat)
        let heldNow = try await assistant.heldChanges(in: chat)
        let waiting = try XCTUnwrap(heldNow.last)
        try await engine.db.execute("update held_changes set status = 'releasing', decided_at = now() - interval '6 minutes' where id = $1",
                                    [.int(waiting.id)])
        let stuck = try await assistant.heldChanges(in: chat).last
        XCTAssertEqual(stuck?.stuck, true)
        try await assistant.decline(waiting.id)
        let declined = try await assistant.heldChanges(in: chat).last
        XCTAssertEqual(declined?.status, "declined")

        // The removal's Undo card puts it back.
        let removal = try XCTUnwrap(cards.last)
        _ = try await engine.store.undo(batch: removal.id)
        let back = try await engine.store.watchlist(person: nil).filter { $0.name == "Example Share" }
        XCTAssertEqual(back.count, 1)
        let after = try await assistant.changes(in: chat)
        XCTAssertEqual(after.last?.undone, true)
        await engine.stop()
    }
}

/// Your Chats (build step 5b): titles, the list newest first with the page a chat began on, rename, search, and delete
/// for good. Made-up chats on the stand-in only.
final class YourChatsTests: XCTestCase {
    func testTheChatList() async throws {
        let root = URL(fileURLWithPath: "/tmp/tspy-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let engine = Engine(paths: AppPaths(root: root), secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        defer { Task { await engine.stop(); try? FileManager.default.removeItem(at: root) } }
        let model = StandInAssistant([], repeating: StandInAssistant.say("Made up answer."))
        let assistant = Assistant(engine: engine, model: model, today: { "2026-11-15" })
        XCTAssertEqual(Assistant.title(for: "Which deposits mature in the next ninety days for my mother please"),
                       "Which deposits mature in the next ninety days")
        let first = try await assistant.ask(.init("What is the family worth today?", page: "home"))
        let fromPage = try XCTUnwrap(first.chat)
        let second = try await assistant.ask(.init("Made up question about gold coins"))
        let fromChats = try XCTUnwrap(second.chat)
        var list = try await assistant.chats()
        XCTAssertEqual(list.map(\.id), [fromChats, fromPage], "newest first")
        XCTAssertEqual(list.map(\.title), ["Made up question about gold coins", "What is the family worth today?"])
        XCTAssertEqual(list.map(\.startedOnPage), [nil, "home"], "a chat begun in the Ask tab names its page")

        try await assistant.rename(chat: fromPage, to: "  Net worth  ")
        _ = try await assistant.ask(.init("And last month?"), in: fromPage)
        list = try await assistant.chats()
        XCTAssertEqual(list.first?.title, "Net worth", "renamed, and moved to the top when used again")

        let hits = try await ChatSearch.find("gold coins", in: engine.db)
        XCTAssertEqual(hits.map(\.chatId), [fromChats])

        // Deleting is for good, and waits while the chat is answering.
        XCTAssertTrue(ChatsInUse.shared.claim(fromChats))
        do {
            try await assistant.deleteChat(fromChats)
            XCTFail("not while it answers")
        } catch { XCTAssertEqual(error as? AssistantError, .chatBusy) }
        ChatsInUse.shared.release(fromChats)
        try await assistant.deleteChat(fromChats)
        list = try await assistant.chats()
        XCTAssertEqual(list.map(\.id), [fromPage])
        let gone = try await engine.db.scalarInt("select count(*)::int from chat_messages where chat_id = $1", [.int(fromChats)])
        XCTAssertEqual(gone, 0)
        XCTAssertEqual(AssistantInstructions.chatsNote(person: "Mother"), "Asked in Your Chats, with no page open; the person chosen at the top is Mother.")
        await engine.stop()
    }
}
