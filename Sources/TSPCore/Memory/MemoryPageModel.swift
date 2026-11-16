import Foundation
import Combine

/// The memory page's state ("What the agent remembers", memory step 3a): what is listed, the filter and words, the note being edited and the one being removed. Kept
/// in AppState so it survives a change of page, and so a debug run can show each state.
@MainActor
public final class MemoryPageModel: ObservableObject {
    @Published public var items: [MemoryPage.Item] = []
    @Published public var filter: MemoryPage.Filter = .everyone
    @Published public var words = ""
    /// The open edit box. Changed only through `edit`, `set`, `setFixing`, `save` and `cancelEdit`.
    @Published public internal(set) var editing: Draft?
    @Published public var removing: MemoryPage.Item?
    @Published public var off = false
    @Published public var loaded = false
    @Published public var problem: String?
    /// Bumped by each reload and by a reset, so only the newest reload's list is shown.
    private var generation = 0
    /// Set when a "Why" box opens the page: it shows everyone's notes once, instead of following the top bar's person.
    public var everyoneOnce = false
    /// The save running, and the box it is for; Cancel and the close button stop it.
    private var running: (box: UUID, task: Task<Void, Never>)?

    /// What Harsh is typing in the edit box. A refused save keeps it, with the reason.
    public struct Draft: Identifiable {
        public let item: MemoryPage.Item
        public internal(set) var wording: String
        public internal(set) var why: String
        public internal(set) var whyNot: String
        public internal(set) var fixing = false
        public internal(set) var error: String?
        public internal(set) var saving = false
        public var id: Int { item.id }
        /// This opening of the box: a save that ends changes the box only while it is still this one.
        public let box = UUID()
    }

    public init() {}

    public func reload(_ page: MemoryPage) async {
        generation += 1
        let mine = generation
        do {
            let found = try await page.items(filter, words: words)
            guard mine == generation else { return }
            items = found
            off = false
            problem = nil
        } catch is MemoryPage.MemoryOff {
            guard mine == generation else { return }
            items = []
            off = true
        } catch {
            // A reload stopped by a newer one says nothing; any other failure says so, without calling memory off.
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            problem = "The notes couldn't be read just now: \(error.localizedDescription)"
        }
        loaded = true
    }

    /// Opening the page from a "Why" box: everyone's notes, with no words.
    public func showEveryone() {
        filter = .everyone
        words = ""
        everyoneOnce = true
    }

    /// A box in the edit box.
    public enum Field: Sendable { case wording, why, whyNot }

    /// What Harsh types in the edit box. Refused while its save runs, so what is saved is exactly what the box showed
    /// when Save was pressed, and nothing typed meanwhile is dropped unseen.
    public func set(_ field: Field, _ text: String) {
        guard editing?.saving == false else { return }
        switch field {
        case .wording: editing?.wording = text
        case .why: editing?.why = text
        case .whyNot: editing?.whyNot = text
        }
    }

    /// The "Fixing a mistake" switch. A fix changes only the wording, so turning it on puts Why and Why not back as they are.
    public func setFixing(_ on: Bool) {
        guard editing?.saving == false else { return }
        editing?.fixing = on
        if on, let note = editing?.item.note { editing?.why = note.why ?? ""; editing?.whyNot = note.whyNot ?? "" }
    }

    public func edit(_ item: MemoryPage.Item) {
        editing = Draft(item: item, wording: item.note.body, why: item.note.why ?? "", whyNot: item.note.whyNot ?? "")
    }

    /// Saves the open box (its Save button), and returns when the save has ended. Cancel and the close button stop it
    /// (`cancelEdit`), and then nothing is written. When it ends it changes the box only if that box is still open: a box
    /// opened since, for this note or another, keeps what was typed in it.
    public func save(_ page: MemoryPage, after: @escaping () async -> Void) async {
        guard var d = editing, !d.saving else { return }
        let note = d.item.note
        if d.wording == note.body && d.why == (note.why ?? "") && d.whyNot == (note.whyNot ?? "") { editing = nil; return }
        d.saving = true
        d.error = nil
        editing = d
        let draft = d
        let task = Task { @MainActor in
            do {
                // The note as the box opened on it: if it changed, ended or went meanwhile, the save is refused.
                if draft.fixing {
                    try await page.fix(draft.item.id, wording: draft.wording, expected: note)
                } else {
                    try await page.edit(draft.item.id, wording: draft.wording, why: draft.why == (note.why ?? "") ? nil : draft.why,
                                        whyNot: draft.whyNot == (note.whyNot ?? "") ? nil : draft.whyNot, expected: note)
                }
            } catch {
                // Stopped by Cancel or the close button: the box is already gone, and nothing was written.
                if Task.isCancelled || error is CancellationError { return }
                // Only the error and the button change: whatever was typed stays.
                if self.editing?.box == draft.box {
                    self.editing?.saving = false
                    self.editing?.error = error.localizedDescription
                }
                // The note changed meanwhile: the list shows it as it is now, so opening it again, as the message says, works.
                if case MemoryError.changedMeanwhile = error { await self.reload(page) }
                return
            }
            if self.editing?.box == draft.box { self.editing = nil }
            await self.reload(page)
            await after()
        }
        running = (draft.box, task)
        await task.value
        if running?.box == draft.box { running = nil }
    }

    /// Removes the note the "Remove for good?" box was about (passed in, since closing the box clears `removing`).
    public func remove(_ item: MemoryPage.Item, _ page: MemoryPage) async {
        removing = nil
        do {
            try await page.remove(item.id)
            problem = nil
        } catch {
            problem = "That note couldn't be removed: \(error.localizedDescription)"
        }
        await reload(page)
    }

    /// Cancel or the close button on the edit box: closes it, and stops its save if one is running, so a cancelled edit
    /// is never written.
    public func cancelEdit() {
        if let running, running.box == editing?.box { running.task.cancel(); self.running = nil }
        editing = nil
    }

    public func reset() {
        running?.task.cancel()
        running = nil
        generation += 1
        items = []; filter = .everyone; words = ""; editing = nil; removing = nil; off = false; loaded = false; problem = nil; everyoneOnce = false
    }
}
