import SwiftUI
import TSPCore

/// The page's state lives in TSPCore, where it is tested.
typealias MemoryModel = MemoryPageModel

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
        // However the box is closed, it goes through cancelEdit, which stops a save still being checked.
        .sheet(item: Binding(get: { model.editing }, set: { if $0 == nil { model.cancelEdit() } })) { _ in
            NoteEditor(model: model).environmentObject(app)
        }
        .confirmationDialog("Remove for good?", isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } }),
                            presenting: model.removing) { item in
            Button("Remove", role: .destructive) { Task { await model.remove(item, app.memoryPage) } }
            Button("Keep it", role: .cancel) { model.removing = nil }
        } message: { _ in Text("This can't be undone.") }
        .task(id: "\(app.refresh)-\(model.filter)-\(model.words)") { await model.reload(app.memoryPage) }
        .onAppear {
            if model.everyoneOnce { model.everyoneOnce = false } else { model.filter = app.person.map { .person($0) } ?? model.filter }
        }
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
    /// Where the typing was, so it goes back there when a check ends with the box still open (a refused save).
    @FocusState private var focus: MemoryModel.Field?
    @State private var focusBeforeSaving: MemoryModel.Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Edit note").font(.tsp(22, 800))
                Spacer()
                Button { model.cancelEdit() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            // While it checks, nothing in the box can change (the model refuses it too), so what is saved is what was shown.
            FieldRow(label: "What") { box(.wording, \.wording, lines: 2...5) }.disabled(saving)
            FieldRow(label: "Why") { box(.why, \.why, lines: 1...3) }.opacity(fixing ? 0.4 : 1).disabled(fixing || saving)
            FieldRow(label: "Why not") { box(.whyNot, \.whyNot, lines: 1...3) }.opacity(fixing ? 0.4 : 1).disabled(fixing || saving)
            // A fix changes only the wording: turning it on puts Why and Why not back as they are, so no edit to them is
            // lost unseen.
            Toggle(isOn: Binding(get: { fixing }, set: { model.setFixing($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fixing a mistake").font(.bodyStrong)
                    Text("Replaces the wording instead of keeping the old one as history. The wrong wording is kept in this note's list of fixes, so the assistant never saves it again.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .disabled(saving)
            if !fixing {
                Text("Your wording starts today, marked \"edited by you on the page\"; the old one is kept as history. An empty Why or Why not keeps the old one.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.editing?.error {
                Text(error).font(.small).padding(8).frame(maxWidth: .infinity, alignment: .leading).outlined(10, fill: .coral)
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancelEdit() }.buttonStyle(.plainButton)
                Button(saving ? "Checking…" : "Save") {
                    Task { await model.save(app.memoryPage) { await app.afterChange() } }
                }
                .buttonStyle(.primary).keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Color.paper)
        .onChange(of: saving) { _, now in
            if now { focusBeforeSaving = focus } else { focus = focusBeforeSaving ?? .wording }
        }
    }

    var fixing: Bool { model.editing?.fixing == true }
    var saving: Bool { model.editing?.saving == true }

    func box(_ field: MemoryModel.Field, _ key: KeyPath<MemoryModel.Draft, String>, lines: ClosedRange<Int>) -> some View {
        TextField("", text: Binding(get: { model.editing?[keyPath: key] ?? "" }, set: { model.set(field, $0) }), axis: .vertical)
            .focused($focus, equals: field)
            .lineLimit(lines)
            .textFieldStyle(.plain)
            .font(.tsp(14, 600))
            .padding(.horizontal, 12).padding(.vertical, 9)
            .outlined(10)
    }
}
