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
                    model.edit(m); model.set(.wording, "Mother is fine with some index funds now")
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-edit.png"))
                    await model.save(page) {}; await shot("memory-edited.png")
                }
                if let k = item("Kabir plans") {
                    model.edit(k); model.setFixing(true); model.set(.wording, "Kabir plans to sell the flat next year")
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-fix.png"))
                    await model.save(page) {}; await shot("memory-fixed.png")
                }
                if let sis = item("Sister keeps") {
                    model.edit(sis); model.set(.wording, "Sister's UPI PIN is in her diary")
                    await model.save(page) {}
                    try? await Task.sleep(nanoseconds: 1_200_000_000); captureSheet(to: out.appendingPathComponent("memory-refused.png"))
                    model.cancelEdit()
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
                    model.edit(g); model.set(.wording, "The family moved to Gurugram in June")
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
                    _ = try? await memory.remember(person: nil, kind: .fact, body: "The spare key is with the neighbour", source: "chat", by: .agent, on: "2026-05-01")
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
                    if let i = item(words) { model.edit(i); model.set(.wording, typing) }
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
                // Typing and the "Fixing a mistake" switch while it checks: nothing in the box changes, and what was shown
                // at Save is what is saved.
                await open("Mother", typing: "Mother is fine with index funds now")
                press("SLOW_SAVE"); await wait(0.6)
                if let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }) {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: sheet.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                                                    isARepeat: false, keyCode: 6) { NSApp.sendEvent(e) }
                    }
                }
                press("SLOW_SWITCH"); await wait(0.6)
                captureSheet(to: out.appendingPathComponent("slow-frozen-box.png"))
                FileHandle.standardError.write(Data("slow: while checking, the wording is as at Save: \(model.editing?.wording == "Mother is fine with index funds now"), fixing \(model.editing?.fixing == true)\n".utf8))
                await wait(delay + 1.5); await shot("slow-frozen-saved.png")
                // The assistant changes a note while its box is open: Save is refused with the reason, and the typing stays.
                await open("spare key", typing: "The spare key is with the neighbour upstairs")
                if let memory = app.engine.memory, let id = model.editing?.id {
                    try? await memory.change(id, to: "The spare key is with Kabir now", source: "chat", by: .agent)
                }
                press("SLOW_SAVE"); await wait(delay + 1.5)
                captureSheet(to: out.appendingPathComponent("slow-changed-meanwhile.png"))
                model.cancelEdit(); await wait(0.8); await shot("slow-changed-list.png")
                // A refused save, then typing: the typing goes into the box again.
                await open("Gurugram", typing: "The family pays ₹5,000 rent in Gurugram")
                press("SLOW_SAVE"); await wait(1.2)
                let refusedWording = model.editing?.wording
                if let sheet = NSApp.windows.first(where: { $0.sheetParent != nil }) {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: sheet.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                                                    isARepeat: false, keyCode: 6) { NSApp.sendEvent(e) }
                    }
                }
                await wait(0.6)
                captureSheet(to: out.appendingPathComponent("slow-refused-typing.png"))
                FileHandle.standardError.write(Data("slow: refused \(model.editing?.error != nil), typing after it reached the box: \(model.editing?.wording != refusedWording)\n".utf8))
                // Closed, so no box holds up quitting.
                model.cancelEdit(); await wait(0.8)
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
