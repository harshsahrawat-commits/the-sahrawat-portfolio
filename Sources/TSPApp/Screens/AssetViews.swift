import SwiftUI
import TSPCore

struct AddButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack { Icon(name: "plus", size: 16); Text("Add") } }.buttonStyle(.plainButton)
    }
}

/// Default values for a new record: the person currently shown.
@MainActor func newValues(_ app: AppState, _ extra: [String: String] = [:]) -> [String: String] {
    var v = extra
    if let p = app.person { v["person_id"] = String(p) }
    return v
}

// MARK: - Bank accounts

struct BanksView: View {
    @EnvironmentObject var app: AppState
    @State private var accounts: [BankAccountRow] = []
    @State private var selected: Int?
    @State private var txns: [BankTransaction] = []
    @State private var editing: EditTarget?
    @State private var balanceFor: BankAccountRow?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Bank accounts") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "bank"])) } }
            HStack(spacing: 20) {
                Stat(label: "In all accounts", value: Money.full(accounts.compactMap(\.balance).reduce(0, +)), big: true).tile(.lime)
                Stat(label: "Money in this month", value: Money.full(accounts.compactMap(\.monthIn).reduce(0, +)), big: true).tile()
                Stat(label: "Money out this month", value: Money.full(accounts.compactMap(\.monthOut).reduce(0, +)), big: true).tile()
            }
            if accounts.isEmpty {
                EmptyState(icon: "bank", title: "No bank accounts yet", detail: "Upload a bank statement, or add an account and its balance by hand.").tile()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20)], spacing: 20) {
                ForEach(accounts) { a in accountCard(a) }
            }
            if let sel = selected, let a = accounts.first(where: { $0.id == sel }) {
                VStack(alignment: .leading, spacing: 6) {
                    TileHeader(icon: "flow", title: "\(a.institution) \(a.masked)") { Chip(text: "Latest \(txns.count)", size: 12) }.padding(.bottom, 6)
                    TransactionList(transactions: txns)
                }.tile()
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.bankAccount, id: t.recordId, values: t.values).environmentObject(app) }
        .sheet(item: $balanceFor) { a in
            RecordEditor(spec: RecordSpec(table: "balances", title: "Balance", fields: Specs.balance.fields, fixed: ["account_id": .number(Double(a.id))]),
                         values: ["as_of": EditValues.dmy(Dates.today())]).environmentObject(app)
        }
        .task(id: "\(app.refresh)-\(app.person ?? 0)-\(selected ?? 0)") {
            accounts = (try? await app.store.bankAccounts(person: app.person)) ?? []
            if selected == nil { selected = accounts.first?.id }
            if let s = selected { txns = (try? await app.store.transactions(account: s, person: nil, limit: 100)) ?? [] }
        }
    }

    func accountCard(_ a: BankAccountRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconBox(name: a.kind == "cash" ? "wallet" : "bank", fill: selected == a.id ? .lime : .navy)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.institution).font(.bodyStrong).lineLimit(1)
                    HStack(spacing: 6) {
                        Text([a.name, a.masked].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.small).foregroundStyle(Color.muted)
                        OwnerLabel(personId: a.personId)
                    }
                }
                Spacer()
                Menu {
                    Button("Update balance") { balanceFor = a }
                    Button("Edit account") {
                        Task {
                            if let acc = try? await app.store.accounts().first(where: { $0.id == a.id }) {
                                editing = EditTarget(recordId: a.id, values: EditValues.from(acc))
                            }
                        }
                    }
                } label: { Icon(name: "edit", size: 16) }.menuStyle(.borderlessButton).frame(width: 30)
            }
            Text(a.balance.map { Money.full($0) } ?? "No balance yet").font(.cardNumber)
            HStack {
                AsOf(date: a.asOf)
                Spacer()
                if let i = a.monthIn, i > 0 { Chip(text: "+" + Money.short(i), fill: .lime, size: 11) }
                if let o = a.monthOut, o > 0 { Chip(text: "−" + Money.short(o), fill: .coral, size: 11) }
            }
        }
        .card(selected == a.id ? .paper : .paper, padding: 16)
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.ink, lineWidth: selected == a.id ? 3 : 0))
        .contentShape(Rectangle())
        .hoverable(.tile).onTapGesture { selected = a.id }
    }
}

/// Transactions with category and "not sure" marks.
struct TransactionList: View {
    @EnvironmentObject var app: AppState
    let transactions: [BankTransaction]
    var showCategoryMenu = true
    /// Every word of each description, on as many lines as it takes: in the list of rows TSP couldn't sort, the bank's
    /// words are all Harsh has to go on, and a long bank code can fill a line before the name.
    var wholeDescription = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if transactions.isEmpty { Text("No transactions yet.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 8) }
            ForEach(transactions) { t in
                ListRow {
                    Text(Dates.short(t.date)).font(.tsp(12.5, 700)).frame(width: 70, alignment: .leading)
                    if t.notSure { NotSureBadge() }
                    // A family transfer's label takes two lines, so its description may too: about half as much again
                    // shows on a narrow window, though at its narrowest, with the Ask panel open, a long bank code can
                    // still fill both lines before the name. Harsh's label and note, if any, go under it.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.description).font(.tsp(13, 600))
                            .lineLimit(wholeDescription ? nil : showCategoryMenu && t.category == "Transfer" ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: wholeDescription)
                        // The label and its button sit under the description, so a family transfer's row keeps its
                        // width for the other person's name, and a long label shortens rather than widening the page
                        // (screen check of PR 156). Labels are given and changed only in Everyone's view (Harsh,
                        // 14 December 2026: "when we are viewing them together as a family"); one person's view shows them.
                        if t.label != nil || (app.person == nil && showCategoryMenu) {
                            HStack(spacing: 6) {
                                if let label = t.label { Chip(text: label, fill: .lime, icon: "tag", size: 11, shortens: true).help("Your label: \(label)") }
                                if app.person == nil && showCategoryMenu { LabelButton(transaction: t) }
                            }
                        }
                        if let note = t.note { Text(note).font(.small).foregroundStyle(Color.muted).lineLimit(2) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    OwnerLabel(personId: t.personId)
                    if ((t.isTransfer || t.category == "Transfer") && t.category != "Fixed deposit") || t.note != nil { TransferNoteButton(transaction: t) }
                    if showCategoryMenu { CategoryMenu(transaction: t) } else if let c = Categorizer.shown(t.category, direction: t.direction) { Chip(text: c, size: 11) }
                    Text((t.direction == "in" ? "+" : "−") + Money.full(t.amount, paise: true))
                        .font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(t.direction == "in" ? Color.lime.opacity(0.0) : .clear))
                }
            }
        }
    }
}

/// Harsh's own short note on money moved between family members, such as what it was for (Harsh, 13 December 2026:
/// "I also want an option in TSP where I could write a brief or a short description about any money that is transferred
/// among family members"). Saving it is one change in History; an empty note takes it away.
struct TransferNoteButton: View {
    @EnvironmentObject var app: AppState
    let transaction: BankTransaction
    @State private var open = false
    @State private var text = ""

    var body: some View {
        Button {
            text = transaction.note ?? ""
            open = true
        } label: {
            Text(transaction.note == nil ? "Add note" : "Edit note").font(.tsp(11.5, 800))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                .foregroundStyle(Color.ink)
        }
        .buttonStyle(.plain)
        .hoverable(.item)
        .fixedSize()
        .help("A short note on this money moved between family members")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            let long = text.trimmingCharacters(in: .whitespacesAndNewlines).count > Store.noteLimit
            VStack(alignment: .leading, spacing: 10) {
                Text("Note on this family transfer").font(.bodyStrong)
                // Wraps rather than cuts short when the too-long warning takes room (screen check of PR 153).
                Text("What was this money for? Leave it empty to take the note away.").font(.small).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
                // The cursor starts in the field, so typing goes into the note, not the side menu's search (screen check).
                FocusedField(placeholder: "For example: share of the house rent", text: $text)
                if long { Text("Keep it to \(Store.noteLimit) letters or fewer.").font(.small).padding(8).outlined(10, fill: .coral) }
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { open = false }.buttonStyle(.smallPlain)
                    Button("Save") {
                        let id = transaction.id, note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        open = false
                        guard note != (transaction.note ?? "") else { return }   // nothing changed
                        app.perform(note.isEmpty ? "Note taken away." : "Note saved.") {
                            try await app.store.setTransferNote(id, note: note)
                        }
                    }
                    .buttonStyle(.smallPrimary)
                    .disabled(long)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16).frame(width: 340)
            // Keeps its full height when the page behind it changes, as when a "saved" message goes (screen check of PR 156).
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Harsh's own label for a row, such as "Meera's salary" (Harsh, 14 December 2026). With "every payment from this payer"
/// on, it is kept for the payer Harsh picks from the row's bank words, in the same person's accounts, now and when later
/// statements are read. Saving is one change in History; an empty label takes it off this row and stops its repeat.
struct LabelButton: View {
    @EnvironmentObject var app: AppState
    let transaction: BankTransaction
    @State private var open = false
    @State private var text = ""
    @State private var everyOne = false
    @State private var payer: String?
    @State private var info: Engine.LabelPlace?
    @State private var looked = false

    /// The account holder's first name, as the app shows people (Harsh, 14 December 2026: first names, not "Mom").
    var whose: String {
        let name = app.people.first { $0.id == transaction.personId }?.name.split(separator: " ").first.map(String.init)
        return name.map { "\($0)'s" } ?? "this person's"
    }

    var fromOrTo: String { transaction.direction == "in" ? "from" : "to" }

    var body: some View {
        Button {
            text = transaction.label ?? ""
            everyOne = false
            payer = nil
            info = nil
            looked = false
            open = true
        } label: {
            Text(transaction.label == nil ? "Add label" : "Edit label").font(.tsp(11.5, 800))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
                .foregroundStyle(Color.ink)
        }
        .buttonStyle(.plain)
        .hoverable(.item)
        .fixedSize()
        .help("Give this money a short name of your own, such as whose salary it is")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let long = !Engine.labelFits(label)
            let kept = info?.kept
            let needsPayer = !label.isEmpty && everyOne && info != nil && payer == nil
            VStack(alignment: .leading, spacing: 10) {
                Text("Your label for this money").font(.bodyStrong)
                Text("A short name you choose, such as whose salary it is. The money still counts once, in the same kind as before. Leave it empty to take the label off.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                FocusedField(placeholder: "For example: whose salary this is", text: $text)
                Text("\(label.count) of \(Engine.labelLimit) letters").font(.small).foregroundStyle(Color.muted)
                if long { Text("Keep it to \(Engine.labelLimit) letters or fewer.").font(.small).padding(8).outlined(10, fill: .coral) }
                // Harsh picks which of the bank's words name the payer, so the label repeats for the payer and never for a
                // note that changes each month or bank words every payer's rows share (review of PR 156, round 2). Each
                // line says what Save will do with a label kept for the payer.
                if !label.isEmpty, let info {
                    Toggle("Also label every payment \(fromOrTo) this payer in \(whose) accounts, now and in later statements", isOn: $everyOne)
                        .toggleStyle(.switch).font(.small).fixedSize(horizontal: false, vertical: true)
                    if everyOne {
                        if info.places.count == 1 {
                            Text("The payer: “\(info.places[0])”").font(.small).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Which of the bank's words name who this payment is \(fromOrTo)?").font(.small)
                                .fixedSize(horizontal: false, vertical: true)
                            Picker("", selection: $payer) {
                                ForEach(info.places, id: \.self) { Text($0).font(.small).tag(Optional($0)) }
                            }
                            .pickerStyle(.radioGroup).labelsHidden()
                        }
                        if let kept, kept.place == payer, kept.label != label, kept.label != transaction.label {
                            Text("Payments \(fromOrTo) “\(kept.place)” labelled “\(kept.label)” get this label instead.")
                                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    } else if let kept, kept.label == transaction.label, label == transaction.label {
                        Text("Later payments \(fromOrTo) “\(kept.place)” stop getting this label. Those already labelled keep it.")
                            .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    }
                } else if !label.isEmpty, looked {
                    Text("TSP can't tell from the bank's words who this payment is \(fromOrTo), so the label goes on this payment only.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                } else if label.isEmpty, let kept, kept.label == transaction.label {
                    Text("This takes the label off this payment only. Other payments \(fromOrTo) “\(kept.place)” keep theirs, and later statements won't add it.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { open = false }.buttonStyle(.smallPlain)
                    Button("Save") {
                        // Read when pressed, not when the box was drawn: Return saved stale text otherwise (screen check
                        // of PR 156).
                        let t = transaction, now = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let repeatFor = everyOne && info != nil && !now.isEmpty ? payer : nil
                        guard Engine.labelFits(now), !(now.isEmpty && t.label == nil),
                              !(everyOne && info != nil && !now.isEmpty && payer == nil) else { return }
                        open = false
                        app.perform(now.isEmpty ? "Label taken off." : "Label saved.") {
                            _ = try await app.engine.setLabel(transaction: t, label: now, repeatFor: repeatFor)
                        }
                    }
                    .buttonStyle(.smallPrimary)
                    .disabled(long || (label.isEmpty && transaction.label == nil) || needsPayer)
                    .keyboardShortcut(.defaultAction)
                }
                if needsPayer {
                    Text("Pick the words that name who it's \(fromOrTo), or turn the switch off.").font(.small).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16).frame(width: 380)
            // Keeps its full height when the page behind it changes, as when a "saved" message goes (screen check of PR 156).
            .fixedSize(horizontal: false, vertical: true)
            .task {
                let found = try? await app.engine.labelPlace(of: transaction)
                info = found ?? nil
                let opening = Engine.LabelPlace.opening(label: transaction.label, place: found ?? nil)
                everyOne = opening.everyOne
                payer = opening.payer
                looked = true
            }
        }
    }
}

/// A text field that takes the cursor as soon as it shows, for a small pop-up box. The cursor is set from inside the box:
/// set from the button that opens it, it has no effect, and it is set a moment after the field shows, once the box can
/// take it (screen check of PR 153).
struct FocusedField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var typing: Bool

    var body: some View {
        TSPTextField(placeholder: placeholder, text: $text)
            .focused($typing)
            .onAppear { DispatchQueue.main.async { typing = true } }
    }
}

/// Lets Harsh fix a category; the app remembers it for similar transactions.
struct CategoryMenu: View {
    @EnvironmentObject var app: AppState
    let transaction: BankTransaction

    var body: some View {
        let options = (transaction.direction == "in" ? Categorizer.incomeCategories : Categorizer.spendingCategories) + ["Transfer", Categorizer.fixedDeposit]
        Menu {
            ForEach(options, id: \.self) { c in
                Button(Categorizer.shown(c, direction: transaction.direction) ?? c) {
                    app.perform {
                        let changed = try await app.engine.setCategory(transaction: transaction, category: c, rememberSimilar: true)
                        app.show(Engine.categorySaved(changed: changed))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if transaction.category == "Transfer" {
                    // Harsh's label is long: it wraps onto two lines in a set width, so a narrow row keeps room for who
                    // the money went to.
                    Text(FamilyTransfers.label).font(.tsp(11.5, 800)).lineLimit(2).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true).frame(width: 164)
                } else {
                    Text(Categorizer.shown(transaction.category, direction: transaction.direction) ?? "Other").font(.tsp(11.5, 800))
                }
                if transaction.categoryBy == "guess" { Text("?").font(.tsp(11.5, 800)) }
            }
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(Capsule().fill(transaction.categoryBy == "you" ? Color.lime : Color.paper))
            .overlay(Capsule().strokeBorder(Color.ink, lineWidth: 2))
            .foregroundStyle(Color.ink)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverable(.tile)
        .fixedSize()
    }
}

// MARK: - Fixed deposits

struct DepositsView: View {
    @EnvironmentObject var app: AppState
    @State private var fds: [FixedDeposit] = []
    @State private var editing: EditTarget?

    static let payoutWords = ["cumulative": "Interest at the end", "monthly": "Interest monthly", "quarterly": "Interest quarterly",
                              "yearly": "Interest yearly"]

    var body: some View {
        let today = Dates.today()
        // The same rule as net worth, Home and Holdings (FixedDeposit.counts), so every page agrees.
        let live = fds.filter { $0.counts(today) }
        let putIn = live.map(\.principal).reduce(0, +)
        let coming = fds.filter { ($0.maturityDate ?? "") >= today }.sorted { ($0.maturityDate ?? "") < ($1.maturityDate ?? "") }
        let next = coming.first
        let rated = live.filter { $0.rate != nil && $0.principal > 0 }
        let weight = rated.map(\.principal).reduce(0, +)
        let averageRate = weight > 0 ? rated.map { $0.principal * ($0.rate ?? 0) }.reduce(0, +) / weight : nil
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Fixed deposits") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["payout": "cumulative", "closed": "false"])) } }
            if fds.isEmpty {
                EmptyState(icon: "fd", title: "No fixed deposits yet", detail: "Add one by hand or upload the FD receipt.").tile()
            } else {
                // 1. Headline numbers.
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "Put in", value: Money.full(putIn), big: true).frame(maxWidth: .infinity, alignment: .leading).tile()
                    Stat(label: "Worth today", value: Money.full(live.map { $0.valueToday() }.reduce(0, +)), big: true)
                        .frame(maxWidth: .infinity, alignment: .leading).tile(.lime)
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "Next to mature", value: next?.maturityDate.map { Dates.short($0) } ?? "None due", big: true)
                        if let d = next?.maturityDate { Chip(text: untilText(d), fill: .lime, size: 12) }
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                // 2. The picture and 3. what it means.
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        TileHeader(icon: "cal", title: "Start to maturity")
                        ForEach(fds.sorted { ($0.maturityDate ?? "9") < ($1.maturityDate ?? "9") }) { f in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(f.bank).font(.bodyStrong).lineLimit(1)
                                    OwnerLabel(personId: f.personId)
                                    Spacer()
                                    Text(f.maturityAmount.map { Money.short($0) } ?? "At maturity: not known").font(.tsp(14, 800))
                                }
                                TimeTrack(start: f.startDate, end: f.maturityDate)
                                HStack {
                                    Text(f.startDate.map { Dates.short($0) } ?? "Start not known").font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                                    Spacer()
                                    Text(f.maturityDate.map { "Matures " + Dates.short($0) } ?? "Maturity not known").font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                                }
                            }
                        }
                        HStack(spacing: 14) { Legend(fill: .navy, text: "Time gone"); Legend(fill: .paper, text: "Time to go") }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "plus", text: "\(Money.full(putIn)) is in \(live.count) fixed deposit\(live.count == 1 ? "" : "s")"
                            + (averageRate.map { ", earning about \(Money.percent($0, digits: 2)) a year on average." } ?? "."))
                        if let next, let d = next.maturityDate {
                            PlainLine(icon: "clock", text: "\(Money.full(next.principal)) at \(next.bank) matures on \(Dates.short(d)), \(untilText(d)). Decide whether to renew it or move the money.")
                        }
                        PlainLine(icon: "refresh", text: "A cumulative deposit adds its interest to the deposit and pays it all at the end; the others pay it out monthly, quarterly or yearly.")
                        PlainLine(icon: "shield", text: "The interest counts as income and is taxed at your slab, under either tax regime.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
                // 4. The details.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                    ForEach(fds) { f in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                IconBox(name: "fd")
                                Text(f.bank).font(.bodyStrong).lineLimit(1)
                                OwnerLabel(personId: f.personId)
                                Spacer()
                            }
                            Text(Money.full(f.principal)).font(.cardNumber)
                            ChipRows {
                                if let r = f.rate { Chip(text: Money.percent(r, digits: 2), size: 11) }
                                if let p = f.payout, let w = Self.payoutWords[p] { Chip(text: w, size: 11) }
                                if let m = f.maturityDate { Chip(text: (f.hasMatured(today) ? "Matured " : "Matures ") + Dates.short(m), fill: f.hasMatured(today) ? .coral : .paper, size: 11) }
                            }
                            TimeTrack(start: f.startDate, end: f.maturityDate)
                            HStack {
                                Text(f.maturityAmount.map { "At maturity \(Money.full($0))" } ?? "At maturity: not known").font(.small)
                                Spacer()
                                if let m = f.maturityDate, let left = Dates.daysBetween(today, m) {
                                    Text(left < 0 ? "Matured" : left == 0 ? "Matures today" : "\(left) days left").font(.tsp(12, 800))
                                }
                            }
                            if let m = f.maturityDate, f.hasMatured(today) {
                                Text("Matured on \(Dates.short(m)). Mark it closed or renewed.").font(.small).foregroundStyle(Color.muted)
                            }
                        }
                        .card(padding: 16)
                        .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: f.id, values: EditValues.from(f)) }
                    }
                }
                // 5. Each person.
                EachPersonTile(empty: "No fixed deposit") { pid in
                    let mine = live.filter { $0.personId == pid }
                    return mine.isEmpty ? nil : Money.full(mine.map { $0.valueToday() }.reduce(0, +))
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.fd, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { fds = (try? await app.store.fixedDeposits(person: app.person)) ?? [] }
    }
}

// MARK: - PPF

/// PPF, laid out the way every page will fill the screen (Harsh, 2026-11-12: "utilize all the white space ... with a mix of
/// diagrams, icons, and written content"): headline numbers, one picture that explains the page, what it means in plain
/// words, the details, and each person.
struct PPFView: View {
    @EnvironmentObject var app: AppState
    @State private var accounts: [PPFAccount] = []
    @State private var editing: EditTarget?

    static let yearlyLimit = 150_000.0

    var body: some View {
        let total = accounts.map(\.balance).reduce(0, +)
        let putIn = accounts.compactMap(Self.thisYear).reduce(0, +)
        // The yearly limit is per person, across all their PPF accounts. A person with an account whose deposit this
        // year isn't known is left out of "room left", rather than counted as having put in nothing.
        let owners = Dictionary(grouping: accounts) { $0.personId ?? -1 }
        let known = owners.values.filter { $0.allSatisfy { Self.thisYear($0) != nil } }
        let room = known.map { max(Self.yearlyLimit - $0.compactMap(Self.thisYear).reduce(0, +), 0) }.reduce(0, +)
        let someUnknown = known.count < owners.count
        let soonest = accounts.compactMap(\.maturityDate).min()
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "PPF") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app)) } }
            if accounts.isEmpty {
                EmptyState(icon: "ppf", title: "No PPF accounts yet", detail: "Add one by hand or upload its passbook.").tile()
            } else {
                // 1. Headline numbers.
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "In all PPF accounts", value: Money.full(total), big: true).frame(maxWidth: .infinity, alignment: .leading).tile(.lime)
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "Put in this year", value: Money.full(putIn), big: true)
                        BlockMeter(fraction: min(putIn / (Self.yearlyLimit * Double(max(owners.count, 1))), 1), fill: .navy)
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "First to mature", value: soonest.map { Dates.short($0) } ?? "Not known", big: true)
                        if let soonest { Chip(text: Self.until(soonest), fill: .lime, size: 12) }
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                // 2. The picture and 3. what it means.
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 18) {
                        TileHeader(icon: "cal", title: "Fifteen years, one block a year")
                        ForEach(accounts) { a in YearBlocks(account: a) }
                        HStack(spacing: 14) {
                            Legend(fill: .navy, text: "Done")
                            Legend(fill: .lime, text: "This year")
                            Legend(fill: .paper, text: "To come")
                        }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "plus", text: (known.isEmpty
                            ? "This year's deposits aren't known yet."
                            : room > 0
                                ? "\(Money.full(room)) more can go in before \(Dates.short(Dates.financialYear().end))."
                                : "This year's limit has all gone in.")
                            + " Each person can put in up to \(Money.full(Self.yearlyLimit)) a year, across all their PPF accounts."
                            + (someUnknown && !known.isEmpty ? " People with an account whose deposit this year isn't known are left out." : ""))
                        if let soonest {
                            let due = Self.until(soonest) == "already due"
                            PlainLine(icon: "clock", text: due
                                ? "The first account reached its end date on \(Dates.short(soonest)). Its money can be taken out now, or kept in for five more years at a time."
                                : "The first account matures on \(Dates.short(soonest)), \(Self.until(soonest)). Then the money can be taken out, or kept in for five more years at a time.")
                        }
                        PlainLine(icon: "lock", text: "Before an account matures, its money stays in. Part of it can be taken out from the seventh year.")
                        // Checked 2026-11-12: deductions such as 80C aren't allowed under the new tax regime (incometax.gov.in,
                        // Common ITR Filing FAQs); the interest and the maturity amount stay tax-free under both.
                        PlainLine(icon: "shield", text: "The interest and the money at the end are free of income tax. What you put in lowers your tax only if you file under the old tax regime.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
                // 4. The details.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                    ForEach(accounts) { a in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                IconBox(name: "ppf")
                                Text(a.institution).font(.bodyStrong)
                                OwnerLabel(personId: a.personId)
                                Spacer()
                            }
                            Text(Money.full(a.balance)).font(.cardNumber)
                            HStack { AsOf(date: a.asOf); Spacer(); if let m = a.maturityDate { Chip(text: "Matures \(Dates.short(m))", size: 11) } }
                            if let d = Self.thisYear(a) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Put in this year: \(Money.full(d)) of \(Money.full(Self.yearlyLimit))").font(.small)
                                    BlockMeter(fraction: min(d / Self.yearlyLimit, 1), fill: .navy)
                                }
                            }
                        }
                        .card(padding: 16)
                        .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: a.id, values: EditValues.from(a)) }
                    }
                }
                // 5. Each person.
                if app.person == nil && app.people.count > 1 {
                    VStack(alignment: .leading, spacing: 12) {
                        TileHeader(icon: "people", title: "Each person")
                        HStack(spacing: 14) {
                            ForEach(app.people) { p in
                                let mine = accounts.filter { $0.personId == p.id }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) { Icon(name: "person", size: 15); Text(p.label).font(.bodyStrong) }
                                    if mine.isEmpty {
                                        Text("No PPF account").font(.small).foregroundStyle(Color.muted)
                                    } else {
                                        Text(Money.full(mine.map(\.balance).reduce(0, +))).font(.cardNumber)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .card(padding: 14)
                            }
                        }
                    }.tile()
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.ppf, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { accounts = (try? await app.store.ppfAccounts(person: app.person)) ?? [] }
    }

    /// What an account's last statement says was put in this financial year, but only when that statement is from this
    /// financial year: after 1 April, a passbook last read in March shows last year's deposits.
    static func thisYear(_ a: PPFAccount) -> Double? {
        guard let d = a.depositedThisYear, let asOf = a.asOf, asOf >= Dates.financialYear().start else { return nil }
        return d
    }

    /// "in 4 years 4 months", "in 3 months", "next month", "this month", "already due". Calendar months, so a date early
    /// next month is "next month", not "this month".
    static func until(_ iso: String) -> String {
        guard let end = Dates.parseISO(iso) else { return "" }
        let cal = Dates.calendar, today = cal.startOfDay(for: Date())
        if end < today { return "already due" }
        if cal.isDate(end, inSameDayAs: today) { return "today" }
        if cal.isDate(end, equalTo: today, toGranularity: .month) { return "this month" }
        let c = cal.dateComponents([.year, .month], from: today, to: end)
        let y = c.year ?? 0, m = c.month ?? 0
        if y == 0 && m == 0 { return "next month" }
        var parts: [String] = []
        if y > 0 { parts.append("\(y) year\(y == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) month\(m == 1 ? "" : "s")") }
        return "in " + parts.joined(separator: " ")
    }
}

/// One block per year of a PPF account's fifteen years: done, this year, to come.
struct YearBlocks: View {
    @EnvironmentObject var app: AppState
    let account: PPFAccount

    /// A financial year by the calendar year it starts in (April to March).
    static func fyStart(_ d: Date) -> Int {
        let c = Dates.calendar.dateComponents([.year, .month], from: d)
        let y = c.year ?? 0
        return (c.month ?? 4) >= 4 ? y : y - 1
    }

    var body: some View {
        let thisFY = Dates.calendar.component(.year, from: Dates.parseISO(Dates.financialYear().start) ?? Date())
        // The fifteen years run from the year after the one it was opened in; without an opening date, back from maturity.
        let openedFY = account.openedOn.flatMap(Dates.parseISO).map(Self.fyStart)
        let maturityYear = account.maturityDate.flatMap(Dates.parseISO).map { Dates.calendar.component(.year, from: $0) }
            ?? openedFY.map { $0 + 16 }
        let firstFYFromOpening = openedFY.map { $0 + 1 }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(account.institution).font(.bodyStrong)
                OwnerLabel(personId: account.personId)
            }
            if let maturityYear {
                let firstFY = firstFYFromOpening ?? maturityYear - 15
                HStack(spacing: 4) {
                    ForEach(0..<15, id: \.self) { i in
                        let fy = firstFY + i
                        RoundedRectangle(cornerRadius: 5)
                            .fill(fy < thisFY ? Color.navy : (fy == thisFY ? Color.lime : Color.paper))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.ink, lineWidth: 2))
                            .frame(height: 30)
                            .help("\(fy)-\(String(fy + 1).suffix(2))")
                    }
                }
                HStack {
                    Text(String(firstFY)).font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                    Spacer()
                    Text("Matures " + String(maturityYear)).font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                }
            } else {
                Text("Add the opening or maturity date to see its fifteen years.").font(.small).foregroundStyle(Color.muted)
            }
        }
    }
}

/// A small colour key.
struct Legend: View {
    let fill: Color
    let text: String
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 4).fill(fill).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.ink, lineWidth: 2)).frame(width: 16, height: 16)
            Text(text).font(.small)
        }
    }
}

/// One plain-words line with its icon.
struct PlainLine: View {
    let icon: String
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Icon(name: icon, size: 16).frame(width: 30, height: 30).outlined(9)
            Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Gold and silver

struct MetalsView: View {
    @EnvironmentObject var app: AppState
    @State private var items: [MetalItem] = []
    @State private var funds: [Holding] = []
    @State private var fx: Double?
    @State private var fxDate: String?
    @State private var editing: EditTarget?
    /// The Physical table's width: narrow, it leaves out purity and the date so names have room.
    @State private var tableWidth: CGFloat = MetalsView.lastTableWidth
    /// Kept between visits, so the table opens with the right columns instead of switching after its first frame.
    @MainActor static var lastTableWidth: CGFloat = 900

    var body: some View {
        let physical = items.compactMap { $0.value ?? $0.cost }.reduce(0, +)
        // In rupees: a US gold fund at the latest rate (it was once added as if its dollars were rupees).
        let viaFunds = Portfolio.rupeeWorth(funds, fx: fx)
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Gold and silver") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["metal": "gold", "form": "jewellery"])) } }
            HStack(spacing: 20) {
                Stat(label: "All gold and silver", value: Money.full(physical + viaFunds), big: true).tile(.lime)
                Stat(label: "Physical", value: Money.full(physical), big: true).tile()
                Stat(label: "Through funds", value: Money.full(viaFunds), big: true).tile()
            }
            if !items.isEmpty || !funds.isEmpty {
                // The picture and what it means (the PPF page's layout).
                let goldGrams = items.filter { $0.metal == "gold" }.compactMap(\.grams).reduce(0, +)
                let silverGrams = items.filter { $0.metal == "silver" }.compactMap(\.grams).reduce(0, +)
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        TileHeader(icon: "gold", title: "What each is worth", iconFill: .lime)
                        AmountBars(items: items.compactMap { m in (m.value ?? m.cost).map {
                            AmountBars.Item(id: m.id, label: m.description ?? m.form.capitalized, personId: m.personId, amount: $0,
                                            fill: m.metal == "gold" ? .lime : .paper) } }
                            + funds.compactMap { h in Portfolio.rupees(h, fx: fx).map { AmountBars.Item(id: -h.id, label: h.name, personId: h.personId, amount: $0, fill: .navy) } })
                        HStack(spacing: 14) { Legend(fill: .lime, text: "Gold"); Legend(fill: .paper, text: "Silver"); Legend(fill: .navy, text: "Funds and bonds") }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "gold", text: "\(Money.full(physical + viaFunds)) in gold and silver: "
                            + [physical > 0 ? "\(Money.full(physical)) as jewellery, coins and bars" : nil,
                               viaFunds > 0 ? "\(Money.full(viaFunds)) through funds and bonds" : nil].compactMap { $0 }.joined(separator: ", ") + ".")
                        if goldGrams + silverGrams > 0 {
                            PlainLine(icon: "plus", text: [goldGrams > 0 ? "\(Money.units(goldGrams)) g of gold" : nil, silverGrams > 0 ? "\(Money.units(silverGrams)) g of silver" : nil]
                                .compactMap { $0 }.joined(separator: " and ") + " in hand.")
                        }
                        PlainLine(icon: "clock", text: "Each piece is worth what you last entered for it; update it when the price of gold moves a lot.")
                        PlainLine(icon: "chartUp", text: "Gold funds and gold bonds also appear on the Mutual funds and Stocks pages, and are counted once in every total.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                TileHeader(icon: "gold", title: "Physical", iconFill: .lime).padding(.bottom, 8)
                if items.isEmpty { Text("Nothing added yet. Add jewellery, coins or bars by hand.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 6) }
                ForEach(items) { m in
                    ListRow {
                        Chip(text: m.metal == "gold" ? "Gold" : "Silver", fill: m.metal == "gold" ? .lime : .paper, size: 11)
                        // One line, cut short with "…" in a narrow window, never broken mid-word ("necklac e").
                        Text(m.description ?? m.form.capitalized).font(.bodyStrong).lineLimit(1).help(m.description ?? m.form.capitalized)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        OwnerLabel(personId: m.personId)
                        Text(m.grams.map { "\(Money.units($0)) g" } ?? "—").font(.tsp(14, 600)).frame(width: 80, alignment: .trailing)
                        if tableWidth >= 720 { Text(m.purity ?? "").font(.tsp(13, 600)).frame(width: 60, alignment: .trailing) }
                        Text(Money.full(m.value ?? m.cost ?? 0)).font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        if tableWidth >= 720 { AsOf(date: m.valueDate).frame(width: 80, alignment: .trailing) }
                    }
                    .contentShape(Rectangle())
                    .hoverable().onTapGesture { editing = EditTarget(recordId: m.id, values: EditValues.from(m)) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tableWidth = $0; MetalsView.lastTableWidth = $0 }
            .tile()
            VStack(alignment: .leading, spacing: 0) {
                TileHeader(icon: "funds", title: "Through funds and bonds").padding(.bottom, 8)
                Text("These live on the Mutual funds and Stocks pages and are counted once in every total.")
                    .font(.small).foregroundStyle(Color.muted).padding(.bottom, 6)
                ForEach(funds) { h in
                    Button {
                        // The page that lists it (Portfolio.page): a fund of any kind on Mutual funds, a share or bond on Stocks.
                        switch Portfolio.page(forHolding: h.kind) {
                        case .funds: app.screen = .funds
                        case .stocks(let tab): app.stocksMarket = tab; app.screen = .stocks
                        case nil: break   // a kind no page lists: stay here rather than open a page without it
                        }
                    } label: { ListRow {
                        Chip(text: h.metal == "gold" ? "Gold" : "Silver", fill: .ink, textColor: .paper, size: 11)
                        Text(h.name).font(.bodyStrong).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        OwnerLabel(personId: h.personId)
                        // A US fund in dollars unless the Settings switch says rupees (Harsh, 2026-11-14).
                        let shown = Portfolio.shown(h.value, h, fx: fx, as: app.usInRupees && fx != nil ? .rupees : .own)
                        Text(shown.map { $0.dollars ? Money.dollars($0.amount) : Money.full($0.amount) } ?? "—")
                            .font(.tsp(14, 800)).frame(width: 130, alignment: .trailing)
                        AsOf(date: h.valueDate).frame(width: 80, alignment: .trailing)
                    }
                    .contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .hoverable()
                }
                if funds.contains(where: { $0.currency == "USD" }) { ExchangeNote(rate: fx, date: fxDate).padding(.top, 10) }
            }.tile()
            if !items.isEmpty || !funds.isEmpty {
                EachPersonTile(empty: "No gold or silver") { pid in
                    let pieces: Double = items.filter { $0.personId == pid }.compactMap { (m: MetalItem) -> Double? in m.value ?? m.cost }.reduce(0, +)
                    let viaFunds: Double = Portfolio.rupeeWorth(funds.filter { $0.personId == pid }, fx: fx)
                    return pieces + viaFunds > 0 ? Money.full(pieces + viaFunds) : nil
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.metal, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            items = (try? await app.store.metals(person: app.person)) ?? []
            funds = (try? await app.store.metalFunds(person: app.person)) ?? []
            let latest = funds.contains { $0.currency == "USD" } ? await app.engine.prices.latestFX() : nil
            fx = latest?.rate
            fxDate = latest?.date
        }
    }
}

// MARK: - Insurance

struct InsuranceView: View {
    @EnvironmentObject var app: AppState
    @State private var policies: [InsurancePolicy] = []
    @State private var editing: EditTarget?

    static let icons = ["life": "shield", "term": "shield", "health": "pulse", "vehicle": "right", "home": "home", "other": "doc"]
    static func isLife(_ p: InsurancePolicy) -> Bool { ["life", "term"].contains(p.kind) }

    var body: some View {
        let today = Dates.today()
        // A policy that has ended no longer covers anyone or costs anything, so it leaves the totals; its card stays.
        let active = policies.filter { ($0.endDate ?? "9999") >= today }
        let cover = active.compactMap(\.sumAssured).reduce(0, +)
        let lifeCover = active.filter(Self.isLife).compactMap(\.sumAssured).reduce(0, +)
        let healthCover = active.filter { $0.kind == "health" }.compactMap(\.sumAssured).reduce(0, +)
        let next = active.filter { ($0.nextDue ?? "") >= today }.sorted { ($0.nextDue ?? "") < ($1.nextDue ?? "") }.first
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Insurance") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "health", "frequency": "yearly"])) } }
            if policies.isEmpty {
                EmptyState(icon: "shield", title: "No policies yet", detail: "Add one by hand or upload the policy document.").tile()
            } else {
                // 1. Headline numbers.
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "Total cover", value: Money.short(cover), big: true).frame(maxWidth: .infinity, alignment: .leading).tile(.lime)
                    Stat(label: "Premiums a year", value: Money.full(active.map(yearlyPremium).reduce(0, +)), big: true)
                        .frame(maxWidth: .infinity, alignment: .leading).tile()
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "Next premium", value: next?.nextDue.map { Dates.short($0) } ?? "None due", big: true)
                        if let d = next?.nextDue { Chip(text: untilText(d), fill: (Dates.daysBetween(today, d) ?? 99) <= 30 ? .coral : .lime, size: 12) }
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                // 2. The picture and 3. what it means.
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        TileHeader(icon: "shield", title: "What each policy covers")
                        AmountBars(items: active.compactMap { p in
                            p.sumAssured.map { AmountBars.Item(id: p.id, label: p.insurer + " · " + p.kind.capitalized, personId: p.personId,
                                                                amount: $0, fill: Self.isLife(p) ? .navy : (p.kind == "health" ? .lime : .paper)) }
                        })
                        HStack(spacing: 14) { Legend(fill: .navy, text: "Life and term"); Legend(fill: .lime, text: "Health"); Legend(fill: .paper, text: "Other") }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "shield", text: [lifeCover > 0 ? "Life and term cover: \(Money.short(lifeCover))." : nil,
                                                         healthCover > 0 ? "Health cover: \(Money.short(healthCover))." : nil]
                            .compactMap { $0 }.joined(separator: " ").ifEmpty("\(Money.short(cover)) of cover in all."))
                        if let next, let d = next.nextDue {
                            PlainLine(icon: "clock", text: "Next premium: " + (next.premium.map { Money.full($0) + " " } ?? "")
                                + "to \(next.insurer) on \(Dates.short(d)), \(untilText(d)).")
                        }
                        PlainLine(icon: "people", text: "Life and term cover pay the family if the person insured dies; health cover pays hospital bills.")
                        // Checked 2026-11-12: deductions such as 80C and 80D aren't allowed under the new tax regime
                        // (incometax.gov.in, Common ITR Filing FAQs).
                        PlainLine(icon: "plus", text: "Premiums lower your income tax only if you file under the old tax regime.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
                // 4. The details.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 20)], spacing: 20) {
                    ForEach(policies) { p in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                IconBox(name: Self.icons[p.kind] ?? "shield", fill: p.kind == "health" ? .lime : .paper)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.insurer).font(.bodyStrong).lineLimit(1)
                                    HStack(spacing: 6) { Chip(text: p.kind.capitalized, size: 11); OwnerLabel(personId: p.personId) }
                                }
                                Spacer()
                            }
                            Text(p.sumAssured.map { Money.full($0) } ?? "Cover not known").font(.cardNumber)
                            if let name = p.name, !name.isEmpty { Text(name).font(.small).foregroundStyle(Color.muted).lineLimit(1) }
                            ChipRows {
                                if let premium = p.premium { Chip(text: Money.full(premium) + " " + freq(p.frequency), size: 11) }
                                if (p.endDate ?? "9999") >= today { due(p.nextDue) }
                                if let end = p.endDate { Chip(text: end < today ? "Ended \(Dates.short(end))" : "Ends \(Dates.short(end))", size: 11) }
                            }
                        }
                        .card(padding: 16)
                        .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: p.id, values: EditValues.from(p)) }
                    }
                }
                // 5. Each person.
                EachPersonTile(empty: "No policy") { pid in
                    let mine = active.filter { $0.personId == pid }
                    let known = mine.compactMap(\.sumAssured)
                    return mine.isEmpty ? nil : (known.isEmpty ? "Cover not known" : Money.short(known.reduce(0, +)) + " cover")
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.insurance, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") { policies = (try? await app.store.insurance(person: app.person)) ?? [] }
    }

    func yearlyPremium(_ p: InsurancePolicy) -> Double {
        guard let premium = p.premium else { return 0 }
        switch p.frequency { case "monthly": return premium * 12; case "quarterly": return premium * 4; case "half_yearly": return premium * 2; case "single": return 0; default: return premium }
    }
    func freq(_ f: String?) -> String {
        switch f { case "monthly": "a month"; case "quarterly": "a quarter"; case "half_yearly": "per 6 months"; case "single": "once"; default: "a year" }
    }
    @ViewBuilder func due(_ d: String?) -> some View {
        if let d, let days = Dates.daysBetween(Dates.today(), d) {
            Chip(text: days < 0 ? "Overdue" : days == 0 ? "Due today" : days == 1 ? "Due tomorrow" : (days <= 30 ? "Due in \(days) days" : "Due \(Dates.short(d))"),
                 fill: days <= 30 ? .coral : .paper, size: 11)
        }
    }
}

// MARK: - Loans

struct LoansView: View {
    @EnvironmentObject var app: AppState
    @State private var loans: [Loan] = []
    @State private var properties: [Property] = []
    @State private var unread: Set<Int> = []   // loans with an open "amount couldn't be read" note
    @State private var editing: EditTarget?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Loans") { AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "home"])) } }
            let owed = loans.map(\.outstanding).reduce(0, +), monthly = loans.compactMap(\.emi).reduce(0, +)
            let last = loans.compactMap(\.endDate).max()
            let nextEnd = loans.filter { ($0.endDate ?? "") >= Dates.today() }.sorted { ($0.endDate ?? "") < ($1.endDate ?? "") }.first
            if loans.isEmpty { EmptyState(icon: "loan", title: "No loans", detail: "Add one by hand or upload a loan statement.").tile() }
            if !loans.isEmpty {
                // 1. Headline numbers.
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "Still to pay", value: Money.full(owed), big: true).frame(maxWidth: .infinity, alignment: .leading).tile(.coral)
                    Stat(label: "Monthly payments", value: Money.full(monthly), big: true).frame(maxWidth: .infinity, alignment: .leading).tile()
                    VStack(alignment: .leading, spacing: 8) {
                        Stat(label: "Free of loans", value: last.map { Dates.short($0) } ?? "Not known", big: true)
                        if let last { Chip(text: untilText(last), fill: .lime, size: 12) }
                    }.frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                // 2. The picture and 3. what it means.
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        TileHeader(icon: "loan", title: "How much is repaid", iconFill: .coral)
                        ForEach(loans) { l in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text("\(l.lender) · \(l.kind.capitalized)").font(.bodyStrong).lineLimit(1)
                                    OwnerLabel(personId: l.personId)
                                    Spacer()
                                    if let p = l.principal, p > 0, !(l.outstanding == 0 && unread.contains(l.id)) {
                                        Text(l.outstanding > p ? "More owed than borrowed" : "\(Money.whole((p - l.outstanding) / p * 100))% repaid").font(.tsp(14, 800))
                                    }
                                }
                                if let p = l.principal, p > 0, !(l.outstanding == 0 && unread.contains(l.id)) {
                                    BlockMeter(fraction: max(0, min(1, (p - l.outstanding) / p)), fill: .navy)
                                } else {
                                    Text(l.outstanding == 0 && unread.contains(l.id) ? "Amount owed not read yet." : "Add the amount first borrowed to see how much is repaid.")
                                        .font(.small).foregroundStyle(Color.muted)
                                }
                                if l.startDate != nil || l.endDate != nil {
                                    HStack {
                                        Text(l.startDate.map { "Since " + Dates.short($0) } ?? "").font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                                        Spacer()
                                        Text(l.endDate.map { "Ends " + Dates.short($0) } ?? "").font(.tsp(11.5, 700)).foregroundStyle(Color.muted)
                                    }
                                }
                            }
                        }
                        HStack(spacing: 14) { Legend(fill: .navy, text: "Repaid"); Legend(fill: .paper, text: "Still owed") }
                        Spacer(minLength: 0)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                    VStack(alignment: .leading, spacing: 14) {
                        TileHeader(icon: "spark", title: "In plain words", iconFill: .lime)
                        PlainLine(icon: "loan", text: "\(Money.full(owed)) is still owed on \(loans.count) loan\(loans.count == 1 ? "" : "s")"
                            + (monthly > 0 ? "; \(Money.full(monthly)) goes out each month." : "."))
                        if let nextEnd, let d = nextEnd.endDate {
                            PlainLine(icon: "clock", text: "The \(nextEnd.lender) \(nextEnd.kind) loan ends on \(Dates.short(d)), \(untilText(d)).")
                        }
                        PlainLine(icon: "plus", text: "Interest is charged on what is still owed, so paying a little extra early on cuts it the most.")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).tile()
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 20)], spacing: 20) {
                ForEach(loans) { l in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            IconBox(name: "loan", fill: .coral)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.lender).font(.bodyStrong)
                                HStack(spacing: 6) { Chip(text: l.kind.capitalized, size: 11); OwnerLabel(personId: l.personId) }
                            }
                            Spacer()
                        }
                        // 0 with an open "couldn't be read" note means the amount wasn't read, not that the loan is repaid.
                        let notRead = l.outstanding == 0 && unread.contains(l.id)
                        if notRead {
                            Text("Amount owed not read").font(.bodyStrong)
                            Text("Tap to fill it in.").font(.small).foregroundStyle(Color.muted)
                        } else {
                            Text(Money.full(l.outstanding)).font(.cardNumber)
                        }
                        if !notRead, let p = l.principal, p > 0 {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(l.outstanding > p ? "More owed than the \(Money.short(p)) borrowed" : "Repaid \(Money.whole((p - l.outstanding) / p * 100))% of \(Money.short(p))").font(.small)
                                BlockMeter(fraction: max(0, min(1, (p - l.outstanding) / p)), fill: .navy)
                            }
                        }
                        ChipRows {
                            if let e = l.emi { Chip(text: "\(Money.full(e)) a month", size: 11) }
                            if let r = l.rate { Chip(text: Money.percent(r, digits: 2), size: 11) }
                            if let end = l.endDate { Chip(text: "Ends \(Dates.short(end))", size: 11) }
                            if let pid = l.propertyId, let p = properties.first(where: { $0.id == pid }) { Chip(text: p.name, fill: .navy, textColor: .paper, icon: "prop", size: 11) }
                        }
                        AsOf(date: l.asOf)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(padding: 16)
                    .hoverable(.tile).onTapGesture { editing = EditTarget(recordId: l.id, values: EditValues.from(l)) }
                }
            }
            if !loans.isEmpty {
                // 5. Each person.
                EachPersonTile(empty: "No loan") { pid in
                    let mine = loans.filter { $0.personId == pid }
                    return mine.isEmpty ? nil : Money.full(mine.map(\.outstanding).reduce(0, +))
                }
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.loan(properties: properties), id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            loans = (try? await app.store.loans(person: app.person)) ?? []
            properties = (try? await app.store.properties()) ?? []
            unread = Set(((try? await app.store.openReviews()) ?? []).filter { $0.entityTable == "loans" }.compactMap(\.entityId))
        }
    }
}
