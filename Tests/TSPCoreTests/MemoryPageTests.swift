import XCTest
@testable import TSPCore

/// The memory page (memory step 3a) on made-up notes about a made-up family: Arjun ("Me"), Kavita ("Mother") and Riya
/// ("Sister"). The money check is a stand-in that never leaves the Mac.
final class MemoryPageTests: XCTestCase {
    struct Setup { let engine: Engine; let memory: MemoryStore; let call: StandInCall; let page: MemoryPage; let arjun: Int; let riya: Int }

    static let clean = #"{"has_money_amount": false, "has_secret": false, "field": "none"}"#
    static func answer(_ text: String) -> StandInCall.Then {
        .answer(StreamCollector.Answer(text: text, usage: TokenUsage(input: 300, output: 20), model: "claude-haiku-5-5", stopReason: "end_turn"))
    }

    func make(_ then: StandInCall.Then = answer(clean), guardCheck: @escaping @Sendable () async throws -> Void = {}) async throws -> Setup {
        let paths = AppPaths(root: URL(fileURLWithPath: "/tmp/tspmp-\(UUID().uuidString.prefix(6))", isDirectory: true))
        addTeardownBlock { try? FileManager.default.removeItem(at: paths.root) }
        let engine = Engine(paths: paths, secrets: MemorySecretStore(), model: FakeModel([:]))
        try await engine.start()
        addTeardownBlock { await engine.stop() }
        let arjun = try await engine.store.add("people", ["name": "Arjun", "label": "Me", "sort": 0], label: "Add person")
        _ = try await engine.store.add("people", ["name": "Kavita", "label": "Mother", "sort": 1], label: "Add person")
        let riya = try await engine.store.add("people", ["name": "Riya", "label": "Sister", "sort": 2], label: "Add person")
        let call = StandInCall(then)
        let page = MemoryPage(engine: engine, check: MoneyCheck(call: call, db: engine.db, guardCheck: guardCheck), today: { "2026-11-15" })
        return Setup(engine: engine, memory: try XCTUnwrap(engine.memory), call: call, page: page, arjun: arjun, riya: riya)
    }

    static let cleanAnswer = StreamCollector.Answer(text: clean, usage: TokenUsage(input: 300, output: 20), model: "claude-haiku-5-5", stopReason: "end_turn")
    static let moneyAnswer = StreamCollector.Answer(text: #"{"has_money_amount": true, "has_secret": false, "field": "wording"}"#,
                                                    usage: TokenUsage(input: 300, output: 20), model: "claude-haiku-5-5", stopReason: "end_turn")

    func saved(_ r: RememberResult) throws -> Int {
        guard case .saved(let id) = r else { throw XCTSkip("not saved") }
        return id
    }

    func testListFilterAndSearch() async throws {
        let s = try await make()
        let flat = try await s.engine.store.add("properties", ["name": "Flat in Pune", "kind": "flat"], label: "Add property")
        let chat = try await s.engine.db.insert("chats", ["title": "Made-up chat"])
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 10th",
                                                         details: NoteDetails(why: "Her salary comes on the 1st"), source: "chat:\(chat)", by: .agent, on: "2026-01-01"))
        let home = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "page", by: .you, on: "2026-03-01"))
        let plan = try saved(try await s.memory.remember(person: s.arjun, kind: .plan, body: "Arjun wants to sell the flat in Pune",
                                                          details: NoteDetails(link: NoteLink(.property, flat), lookAgainOn: "2027-01-01"),
                                                          source: "chat", by: .agent, on: "2026-02-01"))
        let old = try saved(try await s.memory.remember(person: nil, kind: .plan, body: "Sell the old car", source: "chat", by: .agent, on: "2025-01-01"))
        try await s.memory.end(old, on: "2026-01-01", by: .agent)

        // Every note true today, newest first; an ended note isn't shown.
        let all = try await s.page.items()
        XCTAssertEqual(all.map(\.id), [home, plan, sip])
        XCTAssertEqual(all.map(\.about), ["Household", "Me", "Sister"])
        XCTAssertEqual(all[1].link, "Flat in Pune")
        XCTAssertTrue(all[0].from.hasPrefix("Edited by you on the page, "), all[0].from)
        XCTAssertTrue(all[0].byYou)
        XCTAssertTrue(all[2].from.hasPrefix("From a chat, "), all[2].from)
        XCTAssertEqual(all[2].chat, chat)
        XCTAssertNil(all[1].chat)
        XCTAssertFalse(all[2].byYou)

        // By person, the household alone, and by words.
        let hers = try await s.page.items(.person(s.riya))
        XCTAssertEqual(hers.map(\.id), [sip])
        let household = try await s.page.items(.household)
        XCTAssertEqual(household.map(\.id), [home])
        let pune = try await s.page.items(words: "Pune")
        XCTAssertEqual(pune.map(\.id), [plan])
        let nothing = try await s.page.items(.person(s.riya), words: "Pune")
        XCTAssertTrue(nothing.isEmpty)
    }

    // MARK: The edit box (review of #68)

    /// Cancel or the close button while the box says "Checking…" stops the save: the note stays as it was, for an edit
    /// and for a fix, even though the check's answer comes in after.
    @MainActor func testCancelWhileCheckingLeavesTheNoteUnchanged() async throws {
        for fixing in [false, true] {
            let gate = Gate()
            let s = try await make(.gated(gate, Self.cleanAnswer))
            let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                             source: "chat", by: .agent, on: "2026-01-01"))
            let model = MemoryPageModel()
            await model.reload(s.page)
            model.edit(try XCTUnwrap(model.items.first))
            model.editing?.fixing = fixing
            model.editing?.wording = "Riya likes her SIP on the 10th"
            let saving = Task { await model.save(s.page) {} }
            try await gate.untilHeld()
            model.cancelEdit()
            XCTAssertNil(model.editing)
            gate.release()
            await saving.value
            let history = try await s.memory.history(sip)
            XCTAssertEqual(history.versions.map(\.body), ["Riya likes her SIP on the 5th"], "fixing: \(fixing)")
            let fixed = try await s.memory.versionsYouCorrected()
            XCTAssertTrue(fixed.isEmpty, "fixing: \(fixing)")
            XCTAssertNil(model.editing)
        }
    }

    /// A save that ends, saved or refused, leaves alone a box opened since for another note, and what was typed in it.
    @MainActor func testAnEndingSaveLeavesAnotherNotesBoxAlone() async throws {
        for answer in [Self.cleanAnswer, Self.moneyAnswer] {
            let gate = Gate()
            let s = try await make(.gated(gate, answer))
            let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                             source: "chat", by: .agent, on: "2026-01-01"))
            let home = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram",
                                                              source: "chat", by: .agent, on: "2026-02-01"))
            let model = MemoryPageModel()
            await model.reload(s.page)
            model.edit(try XCTUnwrap(model.items.first { $0.id == sip }))
            model.editing?.wording = "Riya likes her SIP on the 10th"
            let saving = Task { await model.save(s.page) {} }
            try await gate.untilHeld()
            // Another note's box is open, with Harsh typing in it, when the first save ends.
            model.edit(try XCTUnwrap(model.items.first { $0.id == home }))
            model.editing?.wording = "The family moved to Gurugram in June"
            gate.release()
            await saving.value
            XCTAssertEqual(model.editing?.id, home)
            XCTAssertEqual(model.editing?.wording, "The family moved to Gurugram in June")
            XCTAssertEqual(model.editing?.saving, false)
            XCTAssertNil(model.editing?.error)
        }
    }

    /// A save from the box still saves, closes the box and lists the new wording.
    @MainActor func testASaveFromTheBoxStillSaves() async throws {
        let s = try await make()
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                         source: "chat", by: .agent, on: "2026-01-01"))
        let model = MemoryPageModel()
        await model.reload(s.page)
        model.edit(try XCTUnwrap(model.items.first))
        model.editing?.wording = "Riya likes her SIP on the 10th"
        var after = false
        await model.save(s.page) { after = true }
        XCTAssertNil(model.editing)
        XCTAssertTrue(after)
        XCTAssertEqual(model.items.first { $0.id == sip }?.note.body, "Riya likes her SIP on the 10th")
    }

    /// The "Why" box on a property or holding page (memory step 3b): the notes true today that point at it, anyone's,
    /// newest first; never a note about something else, one that has ended, or one that no longer points at it.
    func testNotesLinkedToOnePropertyOrHolding() async throws {
        let s = try await make()
        let flat = try await s.engine.store.add("properties", ["name": "Flat in Pune", "kind": "flat"], label: "Add property")
        let plot = try await s.engine.store.add("properties", ["name": "Plot in Nashik", "kind": "land"], label: "Add property")
        let fund = try await s.engine.store.add("holdings", ["kind": "mutual_fund", "name": "Example Index Fund", "units": 10], label: "Add holding")
        let other = try await s.engine.store.add("holdings", ["kind": "stock_in", "name": "Example Share", "units": 5], label: "Add holding")
        let sell = try saved(try await s.memory.remember(person: s.arjun, kind: .plan, body: "Arjun wants to sell the flat in Pune",
                                                          details: NoteDetails(why: "He is moving to Gurugram", whyNot: "Not before the lease ends",
                                                                               link: NoteLink(.property, flat)), source: "chat", by: .agent, on: "2026-02-01"))
        let rent = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The flat in Pune is let to a teacher",
                                                          details: NoteDetails(link: NoteLink(.property, flat)), source: "chat", by: .agent, on: "2026-05-01"))
        let old = try saved(try await s.memory.remember(person: nil, kind: .plan, body: "Paint the flat in Pune",
                                                         details: NoteDetails(link: NoteLink(.property, flat)), source: "chat", by: .agent, on: "2025-01-01"))
        try await s.memory.end(old, on: "2026-01-01", by: .agent)
        let moved = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The family may build on a plot",
                                                           details: NoteDetails(link: NoteLink(.property, flat)), source: "chat", by: .agent, on: "2026-03-01"))
        try await s.memory.change(moved, to: "The family may build on the plot in Nashik", details: NoteDetails(link: NoteLink(.property, plot)),
                                  source: "chat", by: .agent, on: "2026-04-01")
        let keep = try saved(try await s.memory.remember(person: s.riya, kind: .decision, body: "Riya keeps the index fund for ten years",
                                                          details: NoteDetails(link: NoteLink(.holding, fund)), source: "chat", by: .agent, on: "2026-06-01"))
        _ = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "page", by: .you, on: "2026-03-01"))

        let onFlat = try await s.page.linked(to: NoteLink(.property, flat))
        XCTAssertEqual(onFlat.map(\.id), [rent, sell])
        XCTAssertEqual(onFlat.map(\.about), ["Household", "Me"])
        XCTAssertEqual(onFlat.last?.note.why, "He is moving to Gurugram")
        XCTAssertEqual(onFlat.last?.note.whyNot, "Not before the lease ends")
        XCTAssertEqual(onFlat.last?.note.validFrom, "2026-02-01")
        let onPlot = try await s.page.linked(to: NoteLink(.property, plot))
        XCTAssertEqual(onPlot.map(\.note.body), ["The family may build on the plot in Nashik"])
        let onFund = try await s.page.linked(to: NoteLink(.holding, fund))
        XCTAssertEqual(onFund.map(\.id), [keep])
        XCTAssertEqual(onFund.first?.about, "Sister")
        // A holding and a property may share a number; only the kind asked for counts.
        let sameNumber = try await s.page.linked(to: NoteLink(.holding, flat))
        XCTAssertFalse(sameNumber.contains { $0.note.link?.kind == .property })
        let none = try await s.page.linked(to: NoteLink(.holding, other))
        XCTAssertTrue(none.isEmpty)
    }

    // MARK: The edit box (review of #68, round 2)

    /// While the box checks, what Harsh types and the "Fixing a mistake" switch are refused, so what is saved is exactly
    /// what the box showed when he pressed Save, and nothing he did meanwhile is dropped unseen.
    @MainActor func testNothingChangesInTheBoxWhileItChecks() async throws {
        let gate = Gate()
        let s = try await make(.gated(gate, Self.cleanAnswer))
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                         details: NoteDetails(why: "Her salary comes on the 1st"), source: "chat", by: .agent, on: "2026-01-01"))
        let model = MemoryPageModel()
        await model.reload(s.page)
        model.edit(try XCTUnwrap(model.items.first))
        model.set(.wording, "Riya likes her SIP on the 10th")
        let saving = Task { await model.save(s.page) {} }
        try await gate.untilHeld()
        model.set(.wording, "Riya likes her SIP on the 10th, from next month")
        model.set(.why, "Her salary moved")
        model.set(.whyNot, "Not the 1st")
        model.setFixing(true)
        XCTAssertEqual(model.editing?.wording, "Riya likes her SIP on the 10th")
        XCTAssertEqual(model.editing?.why, "Her salary comes on the 1st")
        XCTAssertEqual(model.editing?.whyNot, "")
        XCTAssertEqual(model.editing?.fixing, false)
        gate.release()
        await saving.value
        let history = try await s.memory.history(sip)
        XCTAssertEqual(history.versions.map(\.body), ["Riya likes her SIP on the 5th", "Riya likes her SIP on the 10th"])
        XCTAssertEqual(history.versions.last?.why, "Her salary comes on the 1st")
        XCTAssertNil(model.editing)
    }

    /// The assistant changes, ends or deletes the note while its box is open (a question still being answered): Harsh's
    /// save is refused with the reason, his typing stays, and nothing is written over the newer state. Edits and fixes.
    @MainActor func testANoteChangedMeanwhileIsNotSavedOver() async throws {
        for (meanwhile, fixing) in [("changed", false), ("changed", true), ("ended", false), ("ended", true), ("deleted", false), ("deleted", true)] {
            let s = try await make()
            let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                             source: "chat", by: .agent, on: "2026-01-01"))
            let model = MemoryPageModel()
            await model.reload(s.page)
            model.edit(try XCTUnwrap(model.items.first))
            model.setFixing(fixing)
            model.set(.wording, "Riya likes her SIP on the 10th")
            switch meanwhile {
            case "changed": try await s.memory.change(sip, to: "Riya likes her SIP on the 12th", source: "chat", by: .agent, on: "2026-11-15")
            case "ended": try await s.memory.end(sip, on: "2026-11-15", by: .agent)
            default: try await s.memory.forget(sip)
            }
            let before = try await s.memory.history(sip).versions
            await model.save(s.page) {}
            let label = "\(meanwhile), fixing: \(fixing)"
            XCTAssertEqual(model.editing?.error, MemoryError.changedMeanwhile.errorDescription, label)
            XCTAssertEqual(model.editing?.wording, "Riya likes her SIP on the 10th", label)
            XCTAssertEqual(model.editing?.saving, false, label)
            let after = try await s.memory.history(sip).versions
            XCTAssertEqual(after, before, label)
            let fixed = try await s.memory.versionsYouCorrected()
            XCTAssertTrue(fixed.isEmpty, label)
            // The list shows the note as it is now, so closing the box and opening it again, as the message says, works.
            let listed = model.items.first { $0.id == sip }
            if meanwhile == "changed" {
                XCTAssertEqual(listed?.note.body, "Riya likes her SIP on the 12th", label)
                model.cancelEdit()
                model.edit(try XCTUnwrap(listed))
                model.set(.wording, "Riya likes her SIP on the 15th")
                await model.save(s.page) {}
                XCTAssertNil(model.editing?.error, label)
                XCTAssertNil(model.editing, label)
            } else {
                XCTAssertNil(listed, label)
            }
        }
    }

    /// The note deleted while its save is being checked: refused with the same plain reason, nothing written.
    @MainActor func testANoteDeletedDuringTheCheckIsNotSavedOver() async throws {
        for fixing in [false, true] {
            let gate = Gate()
            let s = try await make(.gated(gate, Self.cleanAnswer))
            let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                             source: "chat", by: .agent, on: "2026-01-01"))
            let model = MemoryPageModel()
            await model.reload(s.page)
            model.edit(try XCTUnwrap(model.items.first))
            model.setFixing(fixing)
            model.set(.wording, "Riya likes her SIP on the 10th")
            let saving = Task { await model.save(s.page) {} }
            try await gate.untilHeld()
            try await s.memory.forget(sip)
            gate.release()
            await saving.value
            XCTAssertEqual(model.editing?.error, MemoryError.changedMeanwhile.errorDescription, "fixing: \(fixing)")
            let versions = try await s.memory.history(sip).versions
            XCTAssertTrue(versions.isEmpty, "fixing: \(fixing)")
        }
    }

    /// Return and a double click send Save twice: one check and one new version.
    @MainActor func testTwoSavePressesSaveOnce() async throws {
        let gate = Gate()
        let s = try await make(.gated(gate, Self.cleanAnswer))
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                         source: "chat", by: .agent, on: "2026-01-01"))
        let model = MemoryPageModel()
        await model.reload(s.page)
        model.edit(try XCTUnwrap(model.items.first))
        model.set(.wording, "Riya likes her SIP on the 10th")
        let first = Task { await model.save(s.page) {} }
        let second = Task { await model.save(s.page) {} }
        try await gate.untilHeld()
        gate.release()
        await first.value
        await second.value
        XCTAssertEqual(s.call.bodies.count, 1)
        let versions = try await s.memory.history(sip).versions
        XCTAssertEqual(versions.map(\.body), ["Riya likes her SIP on the 5th", "Riya likes her SIP on the 10th"])
    }

    /// A refused save keeps the box; more typing and Save again saves the new wording.
    @MainActor func testARefusedSaveCanBeFixedAndSavedAgain() async throws {
        let s = try await make()
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                         source: "chat", by: .agent, on: "2026-01-01"))
        let model = MemoryPageModel()
        await model.reload(s.page)
        model.edit(try XCTUnwrap(model.items.first))
        model.set(.wording, "Riya puts ₹5,000 in her SIP on the 10th")
        await model.save(s.page) {}
        XCTAssertEqual(model.editing?.error, MemoryError.holdsAmount.errorDescription)
        model.set(.wording, "Riya likes her SIP on the 10th")
        await model.save(s.page) {}
        XCTAssertNil(model.editing)
        let versions = try await s.memory.history(sip).versions
        XCTAssertEqual(versions.last?.body, "Riya likes her SIP on the 10th")
    }

    /// An edit keeps the old wording as history and starts Harsh's; fixing a mistake replaces the wording and keeps the
    /// wrong one in the list of fixes. Either way the agent can't save the old wording again.
    func testEditAndFixAMistake() async throws {
        let s = try await make()
        let sip = try saved(try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th",
                                                         details: NoteDetails(why: "Her salary comes on the 1st"), source: "chat", by: .agent, on: "2026-01-01"))
        try await s.page.edit(sip, wording: "Riya likes her SIP on the 10th", why: "Her salary moved", whyNot: "")
        var history = try await s.memory.history(sip)
        XCTAssertEqual(history.versions.map(\.body), ["Riya likes her SIP on the 5th", "Riya likes her SIP on the 10th"])
        XCTAssertEqual(history.versions.last?.why, "Her salary moved")
        XCTAssertEqual([history.versions.last?.source, history.versions.last?.changedBy.rawValue], ["page", "you"])
        XCTAssertEqual(history.versions.first?.validUntil, "2026-11-15")
        var items = try await s.page.items()
        XCTAssertTrue(items[0].from.hasPrefix("Edited by you on the page"), items[0].from)
        let again = try await s.memory.remember(person: s.riya, kind: .preference, body: "Riya likes her SIP on the 5th", source: "chat", by: .agent)
        XCTAssertEqual(again, .matchesWordingYouChanged(sip))

        let car = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", source: "chat", by: .agent, on: "2026-02-01"))
        try await s.page.fix(car, wording: "The car is dark blue")
        history = try await s.memory.history(car)
        XCTAssertEqual(history.versions.map(\.body), ["The car is dark blue"], "replaced, not closed")
        items = try await s.page.items()
        let fixed = try XCTUnwrap(items.first { $0.id == car })
        XCTAssertTrue(fixed.byYou)
        XCTAssertTrue(fixed.from.hasSuffix("fixed by you"), fixed.from)
        let wrong = try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", source: "chat", by: .agent)
        XCTAssertEqual(wrong, .matchesWordingYouChanged(car))
    }

    /// A page edit runs the same checks as the agent's saves; a refusal, or a check that can't be reached, changes nothing
    /// and says why.
    func testRefusedEditsChangeNothing() async throws {
        let cases: [(StandInCall.Then, String, MemoryError, Bool)] = [
            (Self.answer(Self.clean), "The netbanking password is tiger@12", .holdsSecret, false),
            (Self.answer(Self.clean), "Riya's rent is 25000 now", .holdsAmount, false),
            (Self.answer(#"{"has_money_amount": true, "has_secret": false, "field": "wording"}"#), "Riya keeps a couple of grand at home", .holdsAmount, true),
            (.fail(ClaudeError.busy(529, "Overloaded", nil)), "Riya keeps cash at home", .couldNotCheck, true),
        ]
        for (then, wording, expected, asked) in cases {
            let s = try await make(then)
            let id = try saved(try await s.memory.remember(person: s.riya, kind: .fact, body: "Riya keeps cash in the bank", source: "chat", by: .agent, on: "2026-01-01"))
            for attempt in [{ try await s.page.edit(id, wording: wording) }, { try await s.page.fix(id, wording: wording) }] as [() async throws -> Void] {
                do { try await attempt(); XCTFail("saved: \(wording)") } catch { XCTAssertEqual(error as? MemoryError, expected, wording) }
            }
            let history = try await s.memory.history(id)
            XCTAssertEqual(history.versions.map(\.body), ["Riya keeps cash in the bank"], wording)
            XCTAssertEqual(!s.call.bodies.isEmpty, asked, wording)
        }
    }

    /// Page edits skip the spending guard, so they are still checked while spending is paused.
    func testPageEditsSkipTheSpendingGuard() async throws {
        struct Paused: Error {}
        let s = try await make(guardCheck: { throw Paused() })
        let id = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", source: "chat", by: .agent, on: "2026-01-01"))
        try await s.page.edit(id, wording: "The car is red")
        XCTAssertEqual(s.call.bodies.count, 1)
    }

    /// An edit or fix that changes nothing is skipped: no new version, no "fixed by you", and no check paid.
    func testAChangeThatChangesNothingIsSkipped() async throws {
        let s = try await make()
        let id = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The car is blue", details: NoteDetails(why: "Riya chose it"),
                                                       source: "chat", by: .agent, on: "2026-05-02"))
        try await s.page.edit(id, wording: "The car is blue  ", why: "", whyNot: " ")
        try await s.page.edit(id, wording: "The car is blue", why: "Riya chose it")
        try await s.page.fix(id, wording: " The car is blue")
        let history = try await s.memory.history(id)
        XCTAssertEqual(history.versions.map(\.validFrom), ["2026-05-02"])
        XCTAssertEqual(history.edits.map(\.action), ["remember"])
        XCTAssertTrue(s.call.bodies.isEmpty)
        let items = try await s.page.items()
        XCTAssertFalse(items[0].byYou)
    }

    /// Where a note came from and what it points at, told apart.
    func testWhereFromAndWhatItIsAbout() async throws {
        let s = try await make()
        let chat = try await s.engine.db.insert("chats", ["title": "Made-up chat"])
        let salary = try await s.engine.store.add("accounts", ["kind": "bank", "institution": "Example Bank", "name": "Salary account", "number": "XXXX4321"], label: "Add account")
        let savings = try await s.engine.store.add("accounts", ["kind": "bank", "institution": "Example Bank", "number": "XXXX8765"], label: "Add account")
        let daily = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The rent is paid on the 5th", source: "daily", by: .agent, on: "2026-04-01"))
        try await s.memory.correct(daily, to: "The rent is paid on the 7th")
        let gone = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "Riya likes tea", source: "chat:999", by: .agent, on: "2026-04-02"))
        let here = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "Riya likes coffee", source: "chat:\(chat)", by: .agent, on: "2026-04-03"))
        let a = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "Salary comes here", details: NoteDetails(link: NoteLink(.account, salary)), source: "chat", by: .agent, on: "2026-04-04"))
        let b = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "Savings stay here", details: NoteDetails(link: NoteLink(.account, savings)), source: "chat", by: .agent, on: "2026-04-05"))
        let items = Dictionary(try await s.page.items().map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        XCTAssertTrue(items[daily]?.from.hasSuffix("fixed by you") ?? false, items[daily]?.from ?? "")
        XCTAssertNil(items[gone]?.chat, "a deleted chat can't be opened")
        XCTAssertEqual(items[here]?.chat, chat)
        XCTAssertEqual(items[a]?.link, "Salary account ••4321")
        XCTAssertEqual(items[b]?.link, "Example Bank account ••8765")
    }

    func testRemoveForGood() async throws {
        let s = try await make()
        let id = try saved(try await s.memory.remember(person: nil, kind: .fact, body: "The spare key is with the neighbour", source: "chat", by: .agent, on: "2026-01-01"))
        try await s.page.remove(id)
        let history = try await s.memory.history(id)
        XCTAssertTrue(history.versions.isEmpty)
        let items = try await s.page.items()
        XCTAssertTrue(items.isEmpty)
    }
}
