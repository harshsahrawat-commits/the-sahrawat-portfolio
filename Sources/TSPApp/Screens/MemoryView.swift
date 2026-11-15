import SwiftUI
import TSPCore

/// The memory page's state: what is listed, the filter and words, the note being edited and the one being removed. Kept
/// in AppState so it survives a change of page, and so a debug run can show each state.
@MainActor
final class MemoryModel: ObservableObject {
    @Published var items: [MemoryPage.Item] = []
    @Published var filter: MemoryPage.Filter = .everyone
    @Published var words = ""
    @Published var editing: Draft?
    @Published var removing: MemoryPage.Item?
    @Published var off = false
    @Published var loaded = false
    @Published var problem: String?
    /// Bumped by each reload and by a reset, so only the newest reload's list is shown.
    private var generation = 0

    /// What Harsh is typing in the edit box. A refused save keeps it, with the reason.
    struct Draft: Identifiable {
        let item: MemoryPage.Item
        var wording: String
        var why: String
        var whyNot: String
        var fixing = false
        var error: String?
        var saving = false
        var id: Int { item.id }
    }

    func reload(_ page: MemoryPage) async {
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

    func edit(_ item: MemoryPage.Item) {
        editing = Draft(item: item, wording: item.note.body, why: item.note.why ?? "", whyNot: item.note.whyNot ?? "")
    }

    func save(_ page: MemoryPage, after: @escaping () async -> Void) async {
        guard var d = editing, !d.saving else { return }
        let note = d.item.note
        if d.wording == note.body && d.why == (note.why ?? "") && d.whyNot == (note.whyNot ?? "") { editing = nil; return }
        d.saving = true
        d.error = nil
        editing = d
        do {
            if d.fixing {
                try await page.fix(d.item.id, wording: d.wording)
            } else {
                try await page.edit(d.item.id, wording: d.wording, why: d.why == (note.why ?? "") ? nil : d.why,
                                    whyNot: d.whyNot == (note.whyNot ?? "") ? nil : d.whyNot)
            }
            editing = nil
            await reload(page)
            await after()
        } catch {
            // Only the error and the button change: whatever was typed, also while the check ran, stays.
            if editing?.id == d.id {
                editing?.saving = false
                editing?.error = error.localizedDescription
            }
        }
    }

    /// Removes the note the "Remove for good?" box was about (passed in, since closing the box clears `removing`).
    func remove(_ item: MemoryPage.Item, _ page: MemoryPage) async {
        removing = nil
        do {
            try await page.remove(item.id)
            problem = nil
        } catch {
            problem = "That note couldn't be removed: \(error.localizedDescription)"
        }
        await reload(page)
    }

    func reset() {
        generation += 1
        items = []; filter = .everyone; words = ""; editing = nil; removing = nil; off = false; loaded = false; problem = nil
    }
}

/// "What the agent remembers" (memory step 3a): every note the assistant keeps that is still true, newest first, to read,
/// edit, fix and remove. Every edit is checked as the assistant's saves are.
struct MemoryView: View {
    @EnvironmentObject var app: AppState
    @ObservedObject private var model = AppState.memoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "What the agent remembers") { EmptyView() }
            filters
            if let problem = model.problem {
                Text(problem).font(.small).padding(10).frame(maxWidth: .infinity, alignment: .leading).outlined(10, fill: .coral)
            }
            if model.off {
                EmptyState(icon: "file", title: "Memory is off right now",
                           detail: "The assistant's notes couldn't be opened. They come back when the app starts again.").tile()
            } else if model.loaded && model.items.isEmpty {
                if model.words.isEmpty && model.filter == .everyone {
                    EmptyState(icon: "file", title: "The assistant hasn't noted anything yet",
                               detail: "When you tell it a decision, preference, plan or fact, it keeps a short note here. You can read, edit and remove every one.").tile()
                } else {
                    EmptyState(icon: "file", title: "No notes match", detail: "Try other words, or everyone.").tile()
                }
            } else if !model.items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    TileHeader(icon: "file", title: model.items.count == 1 ? "1 note" : "\(model.items.count) notes").padding(.bottom, 8)
                    ForEach(model.items) { row($0) }
                }
                .tile()
            }
            Text("Notes never hold amounts, account numbers or passwords. Your edits are checked the same way as the assistant's. Removing a note deletes it for good.")
                .font(.small).foregroundStyle(Color.muted)
        }
        .sheet(item: $model.editing) { _ in NoteEditor(model: model).environmentObject(app) }
        .confirmationDialog("Remove for good?", isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } }),
                            presenting: model.removing) { item in
            Button("Remove", role: .destructive) { Task { await model.remove(item, app.memoryPage) } }
            Button("Keep it", role: .cancel) { model.removing = nil }
        } message: { _ in Text("This can't be undone.") }
        .task(id: "\(app.refresh)-\(model.filter)-\(model.words)") { await model.reload(app.memoryPage) }
        .onAppear { model.filter = app.person.map { .person($0) } ?? model.filter }
        .onChange(of: app.person) { _, person in model.filter = person.map { .person($0) } ?? .everyone }
    }

    var filters: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                option(.everyone, "Everyone", "people")
                ForEach(app.people) { p in option(.person(p.id), p.label, "person") }
                option(.household, "Household", "home")
            }
            .padding(3)
            .background(Capsule().fill(Color.paper))
            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
            TSPTextField(placeholder: "Search notes", text: $model.words).frame(maxWidth: 320)
            Spacer(minLength: 0)
        }
    }

    func option(_ f: MemoryPage.Filter, _ label: String, _ icon: String) -> some View {
        let on = model.filter == f
        return Button { model.filter = f } label: {
            HStack(spacing: 6) {
                Icon(name: icon, size: 14)
                Text(label).font(.tsp(13, 700)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? Color.paper : Color.ink)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(on ? Color.navy : Color.clear))
            .contentShape(Capsule())
            .hoverable(.item, enabled: !on)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    static let kinds: [MemoryKind: (label: String, icon: String)] = [
        .decision: ("Decision", "check"), .preference: ("Preference", "spark"), .plan: ("Plan", "cal"), .fact: ("Fact", "file"),
    ]

    func row(_ item: MemoryPage.Item) -> some View {
        let n = item.note
        let kind = Self.kinds[n.kind] ?? ("Note", "file")
        return ListRow {
            IconBox(name: kind.icon, fill: item.byYou ? .lime : .paper, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(n.body).font(.bodyStrong).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let why = n.why { Text("Why: \(why)").font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
                if let whyNot = n.whyNot { Text("Why not: \(whyNot)").font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 6) {
                    Chip(text: kind.label, size: 10.5)
                    Chip(text: item.about, icon: item.note.personId == nil ? "home" : "person", size: 10.5)
                    if let link = item.link { Chip(text: link, icon: "tag", size: 10.5) }
                    if let day = n.lookAgainOn { Chip(text: "Look again \(Dates.short(day))", fill: .lime, icon: "cal", size: 10.5) }
                }
                HStack(spacing: 8) {
                    Text("True since \(Dates.short(n.validFrom))" + (n.validUntil.map { ", until \(Dates.short($0))" } ?? "") + " · " + item.from)
                        .font(.tsp(11.5, 700)).foregroundStyle(Color.muted).lineLimit(1)
                    if let chat = item.chat {
                        Button("Open chat") { app.openChat(chat) }.buttonStyle(.smallPlain)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                Button { model.edit(item) } label: { Icon(name: "edit", size: 15) }.buttonStyle(.smallPlain).help("Edit this note")
                    .accessibilityLabel("Edit this note")
                Button { model.removing = item } label: { Icon(name: "trash", size: 15) }.buttonStyle(.smallPlain).help("Remove this note for good")
                    .accessibilityLabel("Remove this note for good")
            }
        }
    }
}

/// Editing one note: a new wording from today (the old one kept as history), or, with "Fixing a mistake", the wording
/// replaced. A refused save keeps what was typed and says why.
struct NoteEditor: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var model: MemoryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Edit note").font(.tsp(22, 800))
                Spacer()
                Button { model.editing = nil } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            FieldRow(label: "What") { box(\.wording, lines: 2...5) }
            FieldRow(label: "Why") { box(\.why, lines: 1...3) }.opacity(fixing ? 0.4 : 1).disabled(fixing)
            FieldRow(label: "Why not") { box(\.whyNot, lines: 1...3) }.opacity(fixing ? 0.4 : 1).disabled(fixing)
            // A fix changes only the wording: turning it on puts Why and Why not back as they are, so no edit to them is
            // lost unseen.
            Toggle(isOn: Binding(get: { fixing }, set: { on in
                model.editing?.fixing = on
                if on, let note = model.editing?.item.note { model.editing?.why = note.why ?? ""; model.editing?.whyNot = note.whyNot ?? "" }
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fixing a mistake").font(.bodyStrong)
                    Text("Replaces the wording instead of keeping the old one as history. The wrong wording is kept in this note's list of fixes, so the assistant never saves it again.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            if !fixing {
                Text("Your wording starts today, marked \"edited by you on the page\"; the old one is kept as history. An empty Why or Why not keeps the old one.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.editing?.error {
                Text(error).font(.small).padding(8).frame(maxWidth: .infinity, alignment: .leading).outlined(10, fill: .coral)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.editing = nil }.buttonStyle(.plainButton)
                Button(model.editing?.saving == true ? "Checking…" : "Save") {
                    Task { await model.save(app.memoryPage) { await app.afterChange() } }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(model.editing?.saving == true)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Color.paper)
    }

    var fixing: Bool { model.editing?.fixing == true }

    func box(_ key: WritableKeyPath<MemoryModel.Draft, String>, lines: ClosedRange<Int>) -> some View {
        TextField("", text: Binding(get: { model.editing?[keyPath: key] ?? "" }, set: { model.editing?[keyPath: key] = $0 }), axis: .vertical)
            .lineLimit(lines)
            .textFieldStyle(.plain)
            .font(.tsp(14, 600))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .outlined(10)
    }
}
