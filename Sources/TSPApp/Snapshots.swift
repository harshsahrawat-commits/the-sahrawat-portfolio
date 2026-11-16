#if DEBUG
import SwiftUI
import AppKit
import TSPCore

/// Debug builds only: with TSP_SNAPSHOT_DIR set, the app photographs each of its own screens and quits.
/// The app captures only its own window, so no screen-recording permission is involved.
@MainActor
enum Snapshots {
    static func runIfRequested(_ app: AppState) {
        // Only ever photographs a throwaway folder of made-up data, never the real data.
        guard let dir = ProcessInfo.processInfo.environment["TSP_SNAPSHOT_DIR"], AppState.throwaway != nil else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if let w = NSApp.windows.first(where: { $0.isVisible }) {
                w.setContentSize(NSSize(width: 1440, height: 900))
                w.center()
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_MEMORY"] == "1" {
                // The memory page with the sample family and made-up notes: the list, a filter, a search, an edit, a fix,
                // a refused edit and a removal, each through the page's own model, as its buttons do.
                app.locked = false
                if !app.sampleMode { await app.showSample() }
                app.screen = .memory
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let model = AppState.memoryModel, page = app.memoryPage
                let ids = app.people.map(\.id)
                let flat = try? await app.store.properties().first?.id
                if let memory = app.engine.memory, ids.count >= 3 {
                    _ = try? await memory.remember(person: nil, kind: .fact, body: "The spare key is with the neighbour", source: "chat", by: .agent, on: "2026-05-01")
                    _ = try? await memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "chat", by: .agent, on: "2026-06-01")
                    _ = try? await memory.remember(person: ids[2], kind: .decision, body: "Sister keeps her SIP date on the 10th", source: "page", by: .you, on: "2026-08-01")
                    _ = try? await memory.remember(person: ids[0], kind: .plan, body: "Kabir plans to sell the flat", details: NoteDetails(link: flat.map { NoteLink(.property, $0) }, lookAgainOn: "2027-01-15"),
                                                   source: "chat", by: .agent, on: "2026-09-10")
                    _ = try? await memory.remember(person: ids[1], kind: .preference, body: "Mother prefers fixed deposits over shares",
                                                   details: NoteDetails(why: "She wants her money safe", whyNot: "Not small caps: too risky"), source: "chat", by: .agent, on: "2026-10-02")
                }
                @MainActor func shot(_ name: String) async {
                    await model.reload(page)
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    capture(to: out.appendingPathComponent(name))
                }
                @MainActor func item(_ words: String) -> MemoryPage.Item? { model.items.first { $0.note.body.contains(words) } }
                model.filter = .everyone; model.words = ""
                await shot("memory-list.png")
                if ids.count >= 2 { model.filter = .person(ids[1]); await shot("memory-filter.png") }
                model.filter = .household; await shot("memory-household.png")
                model.filter = .everyone; model.words = "Gurugram"; await shot("memory-search.png")
                // The page reloads on its own when the words change; wait for it to settle on the whole list.
                model.words = ""; try? await Task.sleep(nanoseconds: 1_500_000_000); await model.reload(page)
                if let m = item("Mother prefers") {
                    model.edit(m); model.editing?.wording = "Mother is fine with some index funds now"
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-edit.png"))
                    await model.save(page) {}; await shot("memory-edited.png")
                }
                if let k = item("Kabir plans") {
                    model.edit(k); model.editing?.fixing = true; model.editing?.wording = "Kabir plans to sell the flat next year"
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-fix.png"))
                    await model.save(page) {}; await shot("memory-fixed.png")
                }
                if let sis = item("Sister keeps") {
                    model.edit(sis); model.editing?.wording = "Sister's UPI PIN is in her diary"
                    await model.save(page) {}
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-refused.png"))
                    model.editing = nil
                }
                if let key = item("spare key") {
                    model.removing = key
                    try? await Task.sleep(nanoseconds: 1_500_000_000); captureSheet(to: out.appendingPathComponent("memory-remove-ask.png"))
                    capture(to: out.appendingPathComponent("memory-remove-ask-window.png"))
                    await model.remove(key, page); await shot("memory-removed.png")
                }
                // With the assistant paused by its monthly spending guard (#67), Harsh's own edits still go through:
                // a made-up cost past the guard brings up the pause card in Needs you beside the page.
                _ = try? await app.engine.db.execute("""
                    insert into ai_costs (purpose, model, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, dollars)
                    values ('question', 'made-up', 0, 0, 0, 0, 16)
                    """, [])
                await app.afterChange()
                if let g = item("Gurugram") {
                    model.edit(g); model.editing?.wording = "The family moved to Gurugram in June"
                    await model.save(page) { await app.afterChange() }; await shot("memory-paused-edit.png")
                }
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) { w.setContentSize(NSSize(width: 1100, height: 820)) }
                await shot("memory-narrow.png")
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_MEMORY_SLOW"] == "1" {
                // The edit box while a slow stand-in check runs (TSP_SLOW_CHECK seconds): Cancel, the close button, another
                // note's box opened meanwhile, and a normal save. Save, Cancel and close are pressed with clicks in the box.
                app.locked = false
                if !app.sampleMode { await app.showSample() }
                app.screen = .memory
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let env = ProcessInfo.processInfo.environment
                let model = AppState.memoryModel, page = app.memoryPage, delay = AppState.slowCheck
                let ids = app.people.map(\.id)
                if let memory = app.engine.memory, ids.count >= 2 {
                    _ = try? await memory.remember(person: nil, kind: .fact, body: "The family moved to Gurugram", source: "chat", by: .agent, on: "2026-06-01")
                    _ = try? await memory.remember(person: ids[1], kind: .preference, body: "Mother prefers fixed deposits over shares", source: "chat", by: .agent, on: "2026-10-02")
                }
                func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
                @MainActor func shot(_ name: String) async { await model.reload(page); await wait(1.2); capture(to: out.appendingPathComponent(name)) }
                @MainActor func item(_ words: String) -> MemoryPage.Item? { model.items.first { $0.note.body.contains(words) } }
                @MainActor func press(_ key: String) {
                    let parts = (env[key] ?? "").split(separator: ",").compactMap { Double($0) }
                    guard parts.count == 2, let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }) else { return }
                    let h = sheet.contentView?.bounds.height ?? 0
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: parts[0], y: h - parts[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                            NSApp.sendEvent(e)
                        }
                    }
                }
                @MainActor func open(_ words: String, typing: String) async {
                    await model.reload(page)
                    if let i = item(words) { model.edit(i); model.editing?.wording = typing }
                    await wait(1.2)
                }
                await shot("slow-list.png")
                // Cancel while it checks: the box closes and the note stays as it was.
                await open("Mother", typing: "Mother is fine with some index funds now")
                captureSheet(to: out.appendingPathComponent("slow-box.png"))
                press("SLOW_SAVE"); await wait(0.6)
                captureSheet(to: out.appendingPathComponent("slow-checking.png"))
                press("SLOW_CANCEL")
                await wait(delay + 1.5); await shot("slow-cancelled.png")
                // The close button, the same way.
                await open("Mother", typing: "Mother is fine with index funds")
                press("SLOW_SAVE"); await wait(0.6); press("SLOW_CLOSE")
                await wait(delay + 1.5); await shot("slow-closed.png")
                // Another note's box opened while the first one was still checking keeps what is typed in it.
                await open("Mother", typing: "Mother is fine with some index funds now")
                press("SLOW_SAVE"); await wait(0.6); press("SLOW_CLOSE"); await wait(0.8)
                await open("Gurugram", typing: "The family moved to Gurugram in June")
                await wait(delay + 1.5)
                captureSheet(to: out.appendingPathComponent("slow-other-box.png"))
                await shot("slow-other-list.png")
                // A normal save, through the slow check.
                press("SLOW_SAVE"); await wait(delay + 1.5); await shot("slow-saved.png")
                // A box left open would hold up quitting.
                model.cancelEdit(); await wait(0.8)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_WHY"] == "1" {
                // The "Why" box (memory step 3b) with the sample family and made-up notes: on a property page, for everyone
                // and one person, narrow, on a property with no notes, and in a fund's window; each link pressed with a
                // click in the app's own window.
                app.locked = false
                if !app.sampleMode { await app.showSample() }
                let env = ProcessInfo.processInfo.environment
                let props = (try? await app.store.properties()) ?? []
                let fund = try? await app.store.holdings(kinds: Portfolio.fundKinds, person: nil).first
                let ids = app.people.map(\.id)
                if let memory = app.engine.memory, let flat = props.first, let fund, ids.count >= 3 {
                    _ = try? await memory.remember(person: ids[0], kind: .plan, body: "Kabir plans to sell the house after the tenant leaves",
                                                   details: NoteDetails(why: "He is moving to Gurugram", whyNot: "Not before the lease ends", link: NoteLink(.property, flat.id)),
                                                   source: "chat", by: .agent, on: "2026-09-10")
                    _ = try? await memory.remember(person: nil, kind: .fact, body: "The house needs a new roof before the rains",
                                                   details: NoteDetails(link: NoteLink(.property, flat.id)), source: "page", by: .you, on: "2026-10-01")
                    let old = try? await memory.remember(person: nil, kind: .plan, body: "Paint the house this winter",
                                                         details: NoteDetails(link: NoteLink(.property, flat.id)), source: "chat", by: .agent, on: "2025-01-01")
                    if case .saved(let id)? = old { try? await memory.end(id, on: "2026-01-01", by: .agent) }
                    _ = try? await memory.remember(person: ids[1], kind: .decision, body: "Mother keeps this fund for her pension years",
                                                   details: NoteDetails(why: "It has done steadily", link: NoteLink(.holding, fund.id)),
                                                   source: "chat", by: .agent, on: "2026-08-01")
                    // More notes on the fund than its window shows.
                    for (day, words) in [("2026-08-10", "The fund's plan is direct, not regular"), ("2026-08-20", "Kabir looks at this fund once a year"),
                                         ("2026-09-01", "The family adds to this fund after each bonus")] {
                        _ = try? await memory.remember(person: nil, kind: .fact, body: words, details: NoteDetails(link: NoteLink(.holding, fund.id)),
                                                       source: "chat", by: .agent, on: day)
                    }
                }
                @MainActor func window() -> NSWindow? { NSApp.windows.first { $0.isVisible && $0.sheetParent == nil } }
                // Windows put up here are taken down again, or they would hold up quitting.
                @MainActor func closeSheets() {
                    for sheet in NSApp.windows where sheet.sheetParent != nil { sheet.sheetParent?.endSheet(sheet) }
                }
                // A click at a point measured from the top left, in the window's content, as on its screenshot.
                @MainActor func click(_ w: NSWindow, _ x: CGFloat, _ y: CGFloat) {
                    let h = w.contentView?.bounds.height ?? 0
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: h - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                            NSApp.sendEvent(e)
                        }
                    }
                }
                @MainActor func point(_ key: String) -> (CGFloat, CGFloat)? {
                    let parts = (env[key] ?? "").split(separator: ",").compactMap { Double($0) }
                    return parts.count == 2 ? (CGFloat(parts[0]), CGFloat(parts[1])) : nil
                }
                func wait(_ s: Double = 1.6) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
                app.screen = .properties
                app.openProperty = props.first?.id
                await wait(); capture(to: out.appendingPathComponent("why-property.png"))
                app.person = ids.dropFirst().first
                await wait(); capture(to: out.appendingPathComponent("why-property-person.png"))
                // The box's link, clicked: the memory page opens on everyone's notes, though the top bar shows one person.
                if let w = window(), let p = point("WHY_PROPERTY_LINK") {
                    NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); click(w, p.0, p.1)
                    await wait(); capture(to: out.appendingPathComponent("why-property-opened.png"))
                }
                app.person = nil
                app.screen = .properties
                app.openProperty = props.first?.id
                window()?.setContentSize(NSSize(width: 1100, height: 820))
                await wait(); capture(to: out.appendingPathComponent("why-property-narrow.png"))
                window()?.setContentSize(NSSize(width: 1440, height: 900))
                app.openProperty = props.dropFirst().first?.id
                await wait(); capture(to: out.appendingPathComponent("why-property-none.png"))
                // A fund's window, as its row opens it (made-up clicks don't reach SwiftUI's row taps, so the same window is
                // put up here), then its link pressed with a click.
                app.openProperty = nil
                app.screen = .funds
                await wait(); capture(to: out.appendingPathComponent("why-funds.png"))
                if let w = window(), let fund {
                    let editor = RecordEditor(spec: Specs.holding(kind: "mutual_fund"), id: fund.id, values: EditValues.from(fund)).environmentObject(app)
                    w.contentViewController?.presentAsSheet(NSHostingController(rootView: editor))
                    await wait(); captureSheet(to: out.appendingPathComponent("why-holding.png"))
                    // Something typed, then the link: the window asks before anything is lost.
                    if let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }), let q = point("WHY_HOLDING_LINK") {
                        sheet.makeKey()
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: sheet.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x",
                                                        isARepeat: false, keyCode: 7) { NSApp.sendEvent(e) }
                        }
                        await wait(0.6)
                        captureSheet(to: out.appendingPathComponent("why-holding-typed.png"))
                        click(sheet, q.0, q.1)
                        await wait()
                        if let ask = NSApp.windows.first(where: { $0.sheetParent == sheet }), let v = ask.contentView {
                            save(v, out.appendingPathComponent("why-holding-ask.png"))
                            sheet.endSheet(ask)
                        }
                        await wait(0.6)
                    }
                    closeSheets(); await wait()
                    w.contentViewController?.presentAsSheet(NSHostingController(rootView: RecordEditor(spec: Specs.holding(kind: "mutual_fund"), id: fund.id,
                                                                                                        values: EditValues.from(fund)).environmentObject(app)))
                    await wait()
                    if let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }), let q = point("WHY_HOLDING_LINK") {
                        click(sheet, q.0, q.1)
                        await wait(2)
                        capture(to: out.appendingPathComponent("why-holding-opened.png"))
                        // A window put up from here isn't SwiftUI's own sheet, so SwiftUI's dismiss can't close it: its own
                        // Cancel, which calls the same dismiss, shows whether that is all that kept it open.
                        if let still = NSApp.windows.first(where: { $0.sheetParent != nil }) {
                            captureSheet(to: out.appendingPathComponent("why-holding-still-open.png"))
                            if let q = point("WHY_HOLDING_CANCEL") { click(still, q.0, q.1); await wait() }
                            FileHandle.standardError.write(Data("why: after Cancel the window is \(NSApp.windows.contains { $0.sheetParent != nil } ? "still open" : "closed")\n".utf8))
                        }
                    }
                    closeSheets()
                }
                // A fund with no notes: its window has no box.
                if let w = window(), let other = try? await app.store.holdings(kinds: Portfolio.fundKinds, person: nil).dropFirst().first {
                    app.screen = .funds
                    await wait()
                    w.contentViewController?.presentAsSheet(NSHostingController(rootView: RecordEditor(spec: Specs.holding(kind: "mutual_fund"), id: other.id,
                                                                                                        values: EditValues.from(other)).environmentObject(app)))
                    await wait(); captureSheet(to: out.appendingPathComponent("why-holding-none.png"))
                    closeSheets()
                }
                await wait(0.8)
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_ASK"] == "1" {
                // The Ask tab with the sample family: a question that saves a note, through the tab's own send, then
                // the chat at a full and a narrow width, for everyone and for one person.
                app.locked = false
                if !app.sampleMode { await app.showSample() }
                UserDefaults.standard.set("ask", forKey: "tsp.sideTab")
                UserDefaults.standard.set(true, forKey: "tsp.needsOpen")
                app.screen = .home
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                AppState.askModel.newChat()
                AppState.askModel.draft = "Remember that Riya prefers paper statements"
                AppState.askModel.send(with: app.assistant, pageNote: "", page: "home", person: nil) {}
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                capture(to: out.appendingPathComponent("ask-noted-full.png"))
                // One person's figures, at full width.
                app.person = app.people.dropFirst().first?.id
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("ask-noted-person.png"))
                app.person = nil
                // Deleting the note: the app's Yes or No card, then Yes, as its button does.
                AppState.askModel.draft = "Forget that Riya prefers paper statements"
                AppState.askModel.send(with: app.assistant, pageNote: "", page: "home", person: nil) {}
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                capture(to: out.appendingPathComponent("ask-delete-held.png"))
                if let held = AppState.askModel.held.first(where: { $0.status == "waiting" }) {
                    AppState.askModel.answer(held, yes: true, with: app.assistant) {}
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                capture(to: out.appendingPathComponent("ask-delete-done.png"))
                guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { NSApp.terminate(nil); return }
                // The narrowest width where the panel stays beside the page.
                w.setContentSize(NSSize(width: 1260, height: 820))
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("ask-noted-1260.png"))
                // Narrower, the panel opens from the bell (a click in the app's own window), then on the Ask tab.
                w.setContentSize(NSSize(width: 1100, height: 820))
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                w.makeKeyAndOrderFront(nil)
                let bell = NSPoint(x: 1100 - 60, y: 820 - 135)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: bell, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) {
                        NSApp.sendEvent(e)
                    }
                }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                UserDefaults.standard.set("ask", forKey: "tsp.sideTab")
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                capture(to: out.appendingPathComponent("ask-noted-narrow.png"))
                if let pop = NSApp.windows.first(where: { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }), let v = pop.contentView {
                    save(v, out.appendingPathComponent("ask-noted-narrow-popover.png"))
                }
                NSApp.terminate(nil)
                return
            }
            if ProcessInfo.processInfo.environment["TSP_SNAPSHOT_SWITCH"] == "1" {
                // Settings → "Show the sample family", then "Remove sample data", as Harsh would.
                app.locked = false
                await app.showSample()
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("switch-1-sample.png"))
                await app.removeSample()
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("switch-2-real.png"))
                NSApp.terminate(nil)
                return
            }
            for screen in Screen.allCases {
                app.screen = screen
                app.openProperty = nil
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                capture(to: out.appendingPathComponent("\(screen.rawValue).png"))
            }
            app.screen = .properties
            if let first = try? await app.store.properties().first { app.openProperty = first.id }
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("property-detail.png"))
            app.openProperty = nil
            app.screen = .home
            // The folded menu and the hidden "Needs you" tile.
            let defaults = UserDefaults.standard
            let navWide = defaults.object(forKey: "tsp.navWide"), needsOpen = defaults.object(forKey: "tsp.needsOpen")
            defaults.set(false, forKey: "tsp.navWide"); defaults.set(false, forKey: "tsp.needsOpen")
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("home-folded.png"))
            // Folded menu with "Needs you" open, on a page of cards (where a card once lost its left edge).
            defaults.set(true, forKey: "tsp.needsOpen")
            app.screen = .loans
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("loans-folded.png"))
            app.screen = .home
            defaults.set(navWide ?? true, forKey: "tsp.navWide"); defaults.set(needsOpen ?? true, forKey: "tsp.needsOpen")
            app.sheet = .settings
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            captureSheet(to: out.appendingPathComponent("settings.png"))
            app.sheet = .history
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            captureSheet(to: out.appendingPathComponent("history.png"))
            app.sheet = nil
            // The weekly reading's waiting list: two made-up files marked as waiting (throwaway data only).
            try? await app.engine.db.execute("""
            update documents set status = 'waiting', status_note = 'Waiting for Sunday''s reading'
            where id in (select id from documents where source = 'upload' order by id limit 2)
            """)
            app.screen = .upload
            await app.afterChange()
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            capture(to: out.appendingPathComponent("upload-waiting.png"))
            app.locked = true
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            capture(to: out.appendingPathComponent("lock.png"))
            NSApp.terminate(nil)
        }
    }

    static func capture(to url: URL) {
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }), let view = w.contentView else { return }
        save(view, url)
    }

    static func captureSheet(to url: URL) {
        guard let sheet = NSApp.windows.first(where: { $0.sheetParent != nil })?.contentView else { return }
        save(sheet, url)
    }

    static func save(_ view: NSView, _ url: URL) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
