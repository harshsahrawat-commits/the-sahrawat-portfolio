import SwiftUI
import TSPCore

/// The right-hand tile: "Ask" to talk to the assistant about the page you're on, and "Needs you" (the AI agent build
/// plan, step 5a; Harsh, 2026-11-15: one tile on the right with two tabs).
struct SidePanel: View {
    @EnvironmentObject var app: AppState
    @AppStorage("tsp.sideTab") private var tab = "needs"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                tabButton("ask", "Ask", icon: "spark")
                tabButton("needs", "Needs you", icon: "bell", count: app.needs.count)
                Spacer(minLength: 0)
            }
            if tab == "ask" { AskPanel() } else { NeedsYouPanel() }
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(HardShadow(radius: 22, offset: 5, fill: .paper))
    }

    func tabButton(_ key: String, _ title: String, icon: String, count: Int = 0) -> some View {
        let on = tab == key
        return Button { tab = key } label: {
            HStack(spacing: 6) {
                Icon(name: icon, size: 15, weight: 2.4)
                Text(title).font(.tsp(14.5, on ? 800 : 650))
                if count > 0 { Chip(text: "\(count)", fill: .coral, size: 11) }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(on ? Color.lime : Color.paper))
            .overlay(Capsule().strokeBorder(on ? Color.ink : Color.line, lineWidth: 2))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One question and answer at a time with the assistant, about the page you're on. Every change it makes shows as a
/// card with Undo. The chat is kept, and "New chat" starts another.
@MainActor
final class AskModel: ObservableObject {
    @Published var chat: Int?
    @Published var messages: [Assistant.SavedMessage] = []
    @Published var changes: [Assistant.ChatChange] = []
    /// The app's own Yes or No questions in this chat (a delete, a removal or an undo waiting for Harsh).
    @Published var held: [Assistant.HeldChange] = []
    /// Questions being answered right now, so their buttons can't be pressed twice.
    @Published var answering: Set<Int> = []
    @Published var draft = ""
    @Published var thinkHarder = false
    /// The question being answered, and the answer's words so far.
    @Published var asking: String?
    @Published var streamed = ""
    @Published var problem: String?
    private var task: Task<Void, Never>?
    /// Bumped by New chat and by a move between the real data and the sample family, so a question that ends after it
    /// writes nothing into the new state.
    private var generation = 0

    var busy: Bool { asking != nil }

    func send(with assistant: Assistant, pageNote: String, page: String, person: Int?, after: @escaping () async -> Void) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        draft = ""
        asking = text
        streamed = ""
        problem = nil
        let question = Assistant.Question(text, pageNote: pageNote, thinkHarder: thinkHarder, page: page, person: person)
        let started = Date()
        let chatBefore = chat
        let changesBefore = changes.count
        thinkHarder = false
        generation += 1
        let mine = generation
        task = Task { [weak self] in
            var chatAfter = chatBefore
            var problem: String?
            do {
                let outcome = try await assistant.ask(question, in: chatBefore) { words in
                    Task { @MainActor in if self?.generation == mine { self?.streamed += words } }
                }
                chatAfter = outcome.chat ?? chatBefore
                switch outcome.ending {
                case .declined: problem = "Claude declined to answer that. Try asking it another way."
                case .noAnswer: problem = "No answer came back. Try again."
                case .cutShort: problem = "The answer was cut short. Ask for the rest, or a shorter answer."
                case .roundLimit: problem = "That needed more looking up than one question allows. Try a narrower question."
                case .answered: break
                }
            } catch is CancellationError {
                // Stopped: a new chat may have been saved before the stop, so it is picked up from the saved chats. The
                // look-up runs apart from the stopped task, which can no longer reach the database.
                if chatBefore == nil { chatAfter = await Task.detached { try? await assistant.newestChat(since: started) }.value }
            } catch let failure as AskFailure {
                chatAfter = failure.chat
                problem = failure.localizedDescription
            } catch {
                problem = error.localizedDescription
            }
            let loaded = await Task.detached { await AskModel.load(chatAfter, with: assistant) }.value
            guard let self, self.generation == mine else { return }
            self.chat = chatAfter
            self.problem = problem
            if problem != nil && self.draft.isEmpty { self.draft = text }
            (self.messages, self.changes, self.held) = loaded
            self.asking = nil
            self.streamed = ""
            if self.changes.count != changesBefore { await after() }
        }
    }

    /// Stops the question being answered, if any.
    func stop() {
        task?.cancel()
    }

    func newChat() {
        guard !busy else { return }
        generation += 1
        chat = nil
        messages = []
        changes = []
        held = []
        problem = nil
        thinkHarder = false
    }

    /// Forgets the chat without saving anything, when the app moves between the real data and the sample family.
    func reset() {
        stop()
        task = nil
        generation += 1
        chat = nil
        messages = []
        changes = []
        held = []
        draft = ""
        asking = nil
        streamed = ""
        problem = nil
    }

    func reload(with assistant: Assistant) async {
        let mine = generation
        let loaded = await AskModel.load(chat, with: assistant)
        guard generation == mine else { return }
        (messages, changes, held) = loaded
    }

    nonisolated static func load(_ chat: Int?, with assistant: Assistant) async
        -> ([Assistant.SavedMessage], [Assistant.ChatChange], [Assistant.HeldChange]) {
        guard let chat else { return ([], [], []) }
        async let messages = try? assistant.savedMessages(in: chat)
        async let changes = try? assistant.changes(in: chat)
        async let held = try? assistant.heldChanges(in: chat)
        return (await messages ?? [], await changes ?? [], await held ?? [])
    }

    /// Harsh's answer to one of the app's questions: Yes carries the held change out, No leaves everything as it is.
    func answer(_ held: Assistant.HeldChange, yes: Bool, with assistant: Assistant, after: @escaping () async -> Void) {
        guard !answering.contains(held.id) else { return }
        answering.insert(held.id)
        problem = nil
        Task { [weak self] in
            var changed = false
            var problem: String?
            do {
                if yes { changed = try await assistant.release(held.id).status == "done" } else { try await assistant.decline(held.id) }
            } catch AssistantError.alreadyAnswered {
                // Answered already (a second press): the card shows how; nothing to report.
            } catch {
                problem = "That didn't go through. Try again in a moment."
            }
            // Other pages show the change even if the chat was left meanwhile.
            if changed { await after() }
            guard let self else { return }
            self.answering.remove(held.id)
            if let problem { self.problem = problem }
            await self.reload(with: assistant)
        }
    }
}

struct AskPanel: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var ask: AskModel

    init() { _ask = ObservedObject(wrappedValue: AppState.askModel) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !app.assistantOn {
                offNote
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if ask.messages.isEmpty && !ask.busy { starters }
                            let cards = cardsAfter
                            ForEach(shown(cards)) { m in turn(m, cards: cards) }
                            if let q = ask.asking { asking(q) }
                            if let p = ask.problem {
                                Text(p).font(.small).foregroundStyle(Color.ink)
                                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.coral.opacity(0.25)))
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.trailing, 4)
                    }
                    .onChange(of: ask.streamed) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                    .onChange(of: ask.messages.count) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                }
                Spacer(minLength: 0)
                composer
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: "\(app.refresh)") { if app.assistantOn { await ask.reload(with: app.assistant) } }
    }

    /// What Harsh sees: his questions and the assistant's words. Notes from the app and tool results stay out of view.
    func shown(_ cards: [Int: [Card]]) -> [Assistant.SavedMessage] {
        let anchors = Set(cards.keys)
        return ask.messages.filter { m in
            (m.role == "user" && !m.message.text.isEmpty) || (m.role == "assistant" && !m.message.text.isEmpty) || anchors.contains(m.id)
        }
    }

    /// Each change card goes after the last words of the answer it belongs to, so "the button below" is below; a turn
    /// with no words after its change keeps the card after the message that made it.
    var cardsAfter: [Int: [Card]] {
        var out: [Int: [Card]] = [:]
        let msgs = ask.messages
        func anchor(_ messageId: Int?) -> Int? {
            // A card whose message is unknown goes at the end of the chat, so it is never lost.
            guard let start = msgs.firstIndex(where: { $0.id == messageId }) else { return msgs.last?.id }
            var anchor = msgs[start].id
            for m in msgs[start...].dropFirst() {
                if m.role == "user" && !m.message.text.isEmpty { break }
                if m.role == "assistant" && !m.message.text.isEmpty { anchor = m.id }
            }
            return anchor
        }
        // The "Noted:" lines from the memory tools' own results, then the app's question, then the change its Yes made.
        for (i, m) in msgs.enumerated() where m.role == "assistant" && !m.message.toolUses.isEmpty && i + 1 < msgs.count {
            let lines = Assistant.noted(in: [m.message, msgs[i + 1].message])
            guard !lines.isEmpty, let a = anchor(m.id) else { continue }
            for (k, line) in lines.enumerated() { out[a, default: []].append(.noted(line, id: "n\(msgs[i + 1].id)-\(k)")) }
        }
        for h in ask.held { if let a = anchor(h.messageId) { out[a, default: []].append(.held(h)) } }
        for c in ask.changes { if let a = anchor(c.messageId) { out[a, default: []].append(.change(c)) } }
        return out
    }

    enum Card: Identifiable {
        case change(Assistant.ChatChange)
        case held(Assistant.HeldChange)
        case noted(String, id: String)
        var id: String {
            switch self { case .change(let c): "c\(c.id)"; case .held(let h): "h\(h.id)"; case .noted(_, let id): id }
        }
    }

    var offNote: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The assistant is almost ready").font(.tsp(16, 800))
            Text("It switches on once its spending limits are in place, so a question can never cost more than you allow. Until then you can try it with the sample family, from Settings.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }

    var starters: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask about anything in TSP").font(.tsp(16, 800))
            Text("It knows which page you're on and whose figures are showing.").font(.small).foregroundStyle(Color.muted)
            ForEach(["What is the family worth today?", "Which deposits mature in the next 90 days?", "Watch Example Share for me"], id: \.self) { s in
                Button { ask.draft = s } label: {
                    Text(s).font(.tsp(13.5, 650)).multilineTextAlignment(.leading)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .outlined(10)
                }
                .buttonStyle(.plain)
                .hoverable()
            }
        }
    }

    @ViewBuilder func turn(_ m: Assistant.SavedMessage, cards: [Int: [Card]]) -> some View {
        let text = m.message.text
        if m.role == "user" {
            Text(text).font(.tsp(14, 650)).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.lime))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ink, lineWidth: 2))
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            if !text.isEmpty {
                Text(text).font(.tsp(14, 550)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(cards[m.id] ?? []) { card in
                switch card {
                case .noted(let line, _): NotedCard(line: line)
                case .change(let c): ChangeCard(change: c)
                case .held(let h): HeldCard(held: h, busy: ask.answering.contains(h.id)) { yes in
                    ask.answer(h, yes: yes, with: app.assistant) { await app.afterChange() }
                }
                }
            }
        }
    }

    func asking(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question).font(.tsp(14, 650))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.lime))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.ink, lineWidth: 2))
                .frame(maxWidth: .infinity, alignment: .trailing)
            if ask.streamed.isEmpty {
                Chip(text: "Looking things up", icon: "clock")
            } else {
                Text(ask.streamed).font(.tsp(14, 550)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Ask a question", text: $ask.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.tsp(14, 600))
                .lineLimit(1...5)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .outlined(10)
                .disabled(ask.busy)
                .onSubmit { send() }
            HStack(spacing: 8) {
                Button { ask.thinkHarder.toggle() } label: {
                    HStack(spacing: 5) { Icon(name: "spark", size: 14, weight: 2.4); Text("Think harder") }
                }
                .buttonStyle(ask.thinkHarder ? .smallPrimary : .smallPlain)
                .help("Sends the next question to a stronger, slower model")
                .disabled(ask.busy)
                Button { ask.newChat() } label: {
                    HStack(spacing: 5) { Icon(name: "plus", size: 14, weight: 2.4); Text("New chat") }
                }
                .buttonStyle(.smallPlain)
                .disabled(ask.busy || ask.chat == nil)
                Spacer(minLength: 0)
                if ask.busy {
                    Button("Stop") { ask.stop() }.buttonStyle(.smallCoral)
                } else {
                    Button("Ask") { send() }.buttonStyle(.smallInk)
                        .disabled(ask.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    func send() {
        ask.send(with: app.assistant, pageNote: app.pageNote(), page: app.screen.rawValue, person: app.person) {
            await app.afterChange()
        }
    }
}

/// A change the assistant made, with Undo.
/// The one line shown when the assistant saves, changes or ends a note (Harsh, in the memory plan: "The agent shows a
/// one-line note whenever it saves, changes or ends a note"), taken from the memory tool's own result.
struct NotedCard: View {
    let line: String

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Icon(name: "check", size: 14, weight: 2.6)
                .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 7).fill(Color.lime))
            Text(line).font(.tsp(13, 650)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .outlined(12)
    }
}

struct ChangeCard: View {
    @EnvironmentObject var app: AppState
    let change: Assistant.ChatChange

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(name: change.isUndo ? "undo" : "check", size: 16, weight: 2.6)
                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(change.undone || change.isUndo ? Color.track : Color.lime))
            VStack(alignment: .leading, spacing: 3) {
                Text(change.isUndo ? "Undid" : "Changed").font(.tsp(11.5, 800)).foregroundStyle(Color.muted)
                Text(change.label).font(.tsp(13.5, 750)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if change.undone {
                // An undo that was itself undone (from History) means the change is back.
                Chip(text: change.isUndo ? "Put back" : "Undone", size: 11)
            } else if !change.isUndo {
                Button("Undo") {
                    app.perform("Undone") { _ = try await app.store.undo(batch: change.id) }
                }
                .buttonStyle(.smallPlain)
            }
        }
        .padding(10)
        .outlined(12)
    }
}

/// The app's own question about a change the assistant may not make by itself, with Yes and No (Harsh, 2026-11-15:
/// "the app itself asks me, "Do you want to delete this?" and this gives me two options: yes or no"). Only a press of
/// Yes here carries it out; nothing typed in the chat does.
struct HeldCard: View {
    let held: Assistant.HeldChange
    var busy = false
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Icon(name: "question", size: 16, weight: 2.6)
                    .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(held.status == "waiting" ? Color.coral : Color.track))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Do you want to do this?").font(.tsp(11.5, 800)).foregroundStyle(Color.muted)
                    Text(held.ask).font(.tsp(13.5, 750)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            switch held.status {
            case _ where busy:
                Chip(text: "Working", icon: "clock", size: 11)
            case "waiting":
                buttons
            case "releasing" where held.stuck:
                Text("That didn't finish last time. Answer again:").font(.small).foregroundStyle(Color.muted)
                buttons
            case "releasing":
                Chip(text: "Working", icon: "clock", size: 11)
            case "done":
                Chip(text: "You said yes. Done.", fill: .lime, size: 11)
            case "declined":
                Chip(text: "You said no. Nothing changed.", size: 11)
            default:
                Text(held.result ?? "It couldn't be done.").font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .outlined(12, dashed: held.status == "waiting")
    }

    var buttons: some View {
        HStack(spacing: 8) {
            Button("Yes") { answer(true) }.buttonStyle(.smallInk)
            Button("No") { answer(false) }.buttonStyle(.smallPlain)
        }
    }
}
