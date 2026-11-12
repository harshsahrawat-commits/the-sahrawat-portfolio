import SwiftUI
import TSPCore
import UniformTypeIdentifiers

struct UploadView: View {
    @EnvironmentObject var app: AppState
    @State private var docs: [DocumentRow] = []
    @State private var mailboxes: [Mailbox] = []
    @State private var dropping = false
    @State private var importing = false
    @State private var working = false
    @State private var addingMailbox = false
    @State private var choosing: Mailbox?
    @State private var lastResults: [Engine.UploadResult] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Upload") { EmptyView() }
            dropZone
            if !lastResults.isEmpty { resultsTile }
            if !waiting.isEmpty { waitingTile }
            mailTile
            filesTile
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .commaSeparatedText, .spreadsheet, .plainText, .image, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { upload(urls) }
        }
        .sheet(isPresented: $addingMailbox) { AddMailboxSheet().environmentObject(app) }
        .sheet(item: $choosing) { m in SenderChooser(mailbox: m).environmentObject(app) }
        .task(id: app.refresh) { await load() }
        .task(id: app.openMailbox) {
            if let id = app.openMailbox {
                await load()
                let asking = (try? await app.store.sendersAsking()) ?? []
                if let m = mailboxes.first(where: { $0.id == id }), m.status == "choose" || !asking.isEmpty {
                    choosing = m
                }
                app.openMailbox = nil
            }
        }
        .task {
            // Keep the scan progress fresh while a mailbox is being scanned.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if mailboxes.contains(where: { $0.status == "scanning" }) { await load() }
            }
        }
    }

    /// Files waiting for (or out in) the weekly run.
    var waiting: [DocumentRow] { docs.filter { Self.weeklyStatuses.contains($0.status) } }   // shown whenever there are any
    static let weeklyStatuses: Set<String> = ["waiting", "batched", "reread"]
    var weeklyOn: Bool { app.engine.weekly != nil && !app.sampleMode }

    func load() async {
        docs = (try? await app.store.documents(limit: 200)) ?? []
        mailboxes = (try? await app.store.mailboxes()) ?? []
    }

    func upload(_ urls: [URL]) {
        working = true
        app.busy = "\(weeklyOn ? "Saving" : "Reading") \(urls.count) file\(urls.count == 1 ? "" : "s")"
        Task {
            var local: [URL] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                // Copy first so the original file is never touched.
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                if (try? FileManager.default.copyItem(at: url, to: tmp)) != nil { local.append(tmp) }
            }
            let results = await app.engine.upload(local, person: nil)
            for u in local { try? FileManager.default.removeItem(at: u) }
            lastResults = results
            working = false
            app.busy = nil
            await app.afterChange()
            if let locked = results.first(where: { $0.outcome == .locked }), let id = locked.documentId {
                app.sheet = .password(id)
            }
        }
    }

    var dropZone: some View {
        VStack(spacing: 14) {
            IconBox(name: "up", fill: .lime, size: 56, radius: 16)
            Text(working ? (weeklyOn ? "Saving…" : "Reading…") : "Drop statements here").font(.tsp(22, 800))
            Text("PDF, CSV or Excel (.xlsx). Locked PDFs are fine.").font(.body).foregroundStyle(Color.muted)
            if weeklyOn {
                Text("Files are read together every Sunday at 7 PM, at half price.").font(.body).foregroundStyle(Color.muted)
            }
            Button { importing = true } label: { HStack { Icon(name: "folder", size: 16); Text("Choose files") } }
                .buttonStyle(.primary).disabled(working)
            HStack(spacing: 6) {
                Icon(name: "doc", size: 13)
                Text("Files go to Claude as they are, to be read. Your saved passwords are never sent to Claude.").font(.small)
            }.foregroundStyle(Color.muted)
            if app.sampleMode {
                Text("Sample family showing: only the sample files can be read here. Remove the sample data in Settings to read your own files.")
                    .font(.small).multilineTextAlignment(.center).padding(8).outlined(10, fill: .lime)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 34)
        .modifier(HardShadow(radius: 20, offset: dropping ? 0 : 5, fill: dropping ? .lime : .paper, dashed: true))
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task {
                var urls: [URL] = []
                for p in providers {
                    if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let u = URL(dataRepresentation: url, relativeTo: nil) { urls.append(u) }
                }
                await MainActor.run { if !urls.isEmpty { upload(urls) } }
            }
            return true
        }
    }

    var resultsTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            TileHeader(icon: "check", title: lastResults.contains { $0.outcome == .waiting } ? "Just added" : "Just read", iconFill: .lime) {
                Button("Hide") { lastResults = [] }.buttonStyle(.smallPlain)
            }.padding(.bottom, 6)
            ForEach(Array(lastResults.enumerated()), id: \.offset) { _, r in
                ListRow {
                    switch r.outcome {
                    case .done(let s): if s.notSure > 0 { NotSureBadge() } else { DoneBadge() }
                    case .duplicate: DoneBadge()
                    case .waiting: Icon(name: "clock", size: 16).frame(width: 20, height: 20)
                    default: AlertBadge()
                    }
                    Text(r.fileName).font(.bodyStrong).lineLimit(1)
                    Spacer()
                    Text(outcomeText(r.outcome)).font(.small).foregroundStyle(Color.muted).lineLimit(1)
                    if r.outcome == .locked, let id = r.documentId {
                        Button("Type password") { app.sheet = .password(id) }.buttonStyle(.smallInk)
                    }
                    if r.outcome == .waiting, let id = r.documentId, waiting.contains(where: { $0.id == id && $0.status == "waiting" }) {
                        Button("Read this now") { readNow(id) }.buttonStyle(.smallPlain)
                    }
                }
            }
        }.tile()
    }

    func outcomeText(_ o: ReadOutcome) -> String {
        switch o {
        case .done(let s): return DocumentReaderSummary.line(s)
        case .duplicate: return "Already read before"
        case .waiting: return "Waiting for Sunday's reading"
        case .locked: return "Locked: needs its password"
        case .failed(let m): return m
        }
    }

    var mailTile: some View {
        VStack(alignment: .leading, spacing: 10) {
            TileHeader(icon: "mail", title: "Mailboxes") {
                Button { Task { await app.runDaily(force: true) } } label: { HStack { Icon(name: "refresh", size: 14); Text("Check now") } }
                    .buttonStyle(.smallPlain).disabled(mailboxes.isEmpty)
                Button { addingMailbox = true } label: { HStack { Icon(name: "plus", size: 14); Text("Add mailbox") } }.buttonStyle(.smallPrimary)
            }
            Text("Read-only: the app can never send, delete or change mail. It reads only senders you pick, once a day while your Mac is on.")
                .font(.small).foregroundStyle(Color.muted)
            if mailboxes.isEmpty {
                Text("No mailboxes yet. Add your Gmail first, then your mother's and sister's.").font(.small).padding(.vertical, 6)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16)], spacing: 16) {
                ForEach(mailboxes) { m in mailboxCard(m) }
            }
        }.tile()
    }

    func mailboxCard(_ m: Mailbox) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IconBox(name: "mail", fill: m.provider == "gmail" ? .navy : .lime, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.address).font(.bodyStrong).lineLimit(1)
                    HStack(spacing: 6) { Text(m.provider == "gmail" ? "Gmail" : "Yahoo").font(.small).foregroundStyle(Color.muted); OwnerLabel(personId: m.personId) }
                }
                Spacer()
                Menu {
                    Button("Pick senders") { choosing = m }
                    Button("Scan inbox again") { scan(m) }
                    Divider()
                    Button("Remove mailbox", role: .destructive) { app.perform("Mailbox removed") { try await app.engine.mail.remove(m) } }
                } label: { Icon(name: "edit", size: 16) }.menuStyle(.borderlessButton).frame(width: 30)
            }
            switch m.status {
            case "new":
                Button("Scan inbox") { scan(m) }.buttonStyle(.smallInk)
            case "scanning":
                VStack(alignment: .leading, spacing: 4) {
                    Text("Scanning senders: \(m.scanDone) of \(m.scanTotal)").font(.small)
                    BlockMeter(fraction: m.scanTotal > 0 ? Double(m.scanDone) / Double(m.scanTotal) : 0)
                }
            case "choose":
                Button("Pick money senders") { choosing = m }.buttonStyle(.smallPrimary)
            case "reconnect":
                HStack { AlertBadge(); Text("Sign in again").font(.small); Spacer()
                    Button("Sign in") { reconnect(m) }.buttonStyle(.smallInk) }
            case "error":
                HStack { AlertBadge(); Text(m.statusNote ?? "Problem").font(.small).lineLimit(2); Spacer()
                    Button("Try again") { scan(m) }.buttonStyle(.smallInk) }
            default:
                HStack { DoneBadge(); Text(m.lastSyncAt.map { "Read \(Dates.short(String($0.prefix(10))))" } ?? "Waiting for first read").font(.small) }
            }
        }
        .card(padding: 14)
    }

    func scan(_ m: Mailbox) {
        Task {
            do {
                try await app.engine.mail.scan(m)
                await load()
                if let fresh = mailboxes.first(where: { $0.id == m.id }) { choosing = fresh }
            } catch { app.show(error.localizedDescription) }
            await app.afterChange()
        }
        Task { try? await Task.sleep(nanoseconds: 500_000_000); await load() }
    }

    func reconnect(_ m: Mailbox) {
        Task {
            do {
                if m.provider == "gmail" {
                    _ = try await app.engine.mail.addGmail(person: m.personId ?? app.people.first?.id ?? 0) { url in
                        DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                    }
                    await app.afterChange("Signed in again")
                } else {
                    addingMailbox = true
                }
            } catch { app.show(error.localizedDescription) }
        }
    }

    /// "Read this now": at once, at the normal price. Says plainly if it couldn't be read.
    func readNow(_ id: Int) {
        app.busy = "Reading it now"
        Task {
            let outcome = await app.engine.readNow(document: id)
            app.busy = nil
            if let i = lastResults.firstIndex(where: { $0.documentId == id }) { lastResults[i].outcome = outcome }
            switch outcome {
            case .done(let s): await app.afterChange("Read: " + DocumentReaderSummary.line(s))
            case .failed(let m): await app.afterChange("Couldn't read it: " + m)
            case .locked: await app.afterChange(); app.sheet = .password(id)
            default: await app.afterChange()
            }
        }
    }

    var waitingTile: some View {
        let next = WeeklyReader.nextSlot(after: Date())
        return VStack(alignment: .leading, spacing: 0) {
            TileHeader(icon: "clock", title: "Waiting for Sunday", iconFill: .lime) {
                Chip(text: "\(Dates.dayLabel(next)), 7 PM", size: 12)
            }.padding(.bottom, 6)
            Text("These are read together on Sunday evening at half price. Need one sooner? Read it now at the normal price.")
                .font(.small).foregroundStyle(Color.muted).padding(.bottom, 8)
            ForEach(waiting) { d in
                ListRow {
                    Icon(name: "clock", size: 16).frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.fileName).font(.bodyStrong).lineLimit(1)
                        Text(d.statusNote ?? "").font(.small).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    Spacer()
                    if d.status == "waiting" {
                        Button("Read this now") { readNow(d.id) }.buttonStyle(.smallPlain)
                    } else {
                        Chip(text: "Being read", fill: .lime, size: 11)
                    }
                }
            }
        }.tile()
    }

    var filesTile: some View {
        let read = docs.filter { !Self.weeklyStatuses.contains($0.status) }
        return VStack(alignment: .leading, spacing: 0) {
            TileHeader(icon: "doc", title: "Files read") { Chip(text: "\(read.count)", size: 12) }.padding(.bottom, 8)
            if read.isEmpty { Text("Nothing read yet.").font(.small).foregroundStyle(Color.muted).padding(.vertical, 6) }
            ForEach(read) { d in
                ListRow {
                    DocStatusBadge(status: d.status)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.fileName).font(.bodyStrong).lineLimit(1)
                        HStack(spacing: 6) {
                            if let inst = d.institution { Text(inst).font(.small).foregroundStyle(Color.muted) }
                            if let t = d.docType { Chip(text: Self.typeLabel(t), size: 10.5) }
                            Chip(text: d.source == "email" ? "Mail" : "Upload", size: 10.5)
                            if let by = d.readBy {
                                Text("Read by \(by)" + (d.readCost.map { $0 > 0 ? String(format: " · $%.3f", $0) : "" } ?? ""))
                                    .font(.tsp(11, 600)).foregroundStyle(Color.muted).lineLimit(1)
                            }
                        }
                    }
                    Spacer()
                    Text(d.statusNote ?? "").font(.small).foregroundStyle(Color.muted).lineLimit(1).frame(maxWidth: 300, alignment: .trailing)
                    if d.status == "locked" { Button("Type password") { app.sheet = .password(d.id) }.buttonStyle(.smallInk) }
                    if d.status == "failed" { Button("Try again") { app.perform { _ = await app.engine.retry(document: d.id) } }.buttonStyle(.smallPlain) }
                    Button { NSWorkspace.shared.open(app.engine.reader.storedURL(d)) } label: { Icon(name: "eye", size: 15) }
                        .buttonStyle(.smallPlain).help("Open the file")
                }
            }
        }.tile()
    }

    static func typeLabel(_ t: String) -> String {
        ["cas": "CAS", "bank_statement": "Bank statement", "broker_holdings": "Holdings", "contract_note": "Contract note",
         "fund_confirmation": "Fund order", "us_stocks": "US stocks", "fd": "FD", "insurance": "Insurance", "loan": "Loan",
         "ppf": "PPF", "other": "Other"][t] ?? t
    }
}

enum DocumentReaderSummary {
    static func line(_ s: ImportSummary) -> String {
        var parts: [String] = []
        if s.transactions > 0 { parts.append("\(s.transactions) transactions") }
        if s.holdings > 0 { parts.append("\(s.holdings) holdings") }
        if s.investmentTransactions > 0 { parts.append("\(s.investmentTransactions) purchases or sales") }
        if s.others > 0 { parts.append("\(s.others) other items") }
        if s.duplicates > 0 { parts.append("\(s.duplicates) already known") }
        if parts.isEmpty { parts.append("Nothing new") }
        if s.notSure > 0 { parts.append("\(s.notSure) to check") }
        return parts.joined(separator: " · ")
    }
}

/// Type a locked file's password. It goes only into the Mac keychain.
struct PasswordSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let documentId: Int
    @State private var doc: DocumentRow?
    @State private var password = ""
    @State private var label = ""
    @State private var working = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) { IconBox(name: "lock", fill: .coral); Text("Locked file").font(.tsp(22, 800)) }
            Text(doc?.fileName ?? "").font(.bodyStrong)
            Text("Type its password once. It's kept only in your Mac's keychain and used to open files like this one. It never goes into the database, backups or anything sent to Claude.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            FieldRow(label: "Password") { TSPTextField(placeholder: "", text: $password, secure: true) }
            FieldRow(label: "Name for it") { TSPTextField(placeholder: "e.g. CDSL CAS · Me", text: $label) }
            if let message { Text(message).font(.small).padding(8).outlined(10, fill: .coral) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.plainButton)
                Button(working ? "Opening…" : "Open file") { save() }.buttonStyle(.primary).disabled(password.isEmpty || working)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 480).background(Color.paper)
        .task {
            doc = try? await app.store.document(documentId)
            let who = app.people.first { $0.id == doc?.personId }?.label ?? app.people.first?.label ?? ""
            let inst = doc?.institution ?? Classifier.guess(text: "", fileName: doc?.fileName ?? "").institution ?? "Statements"
            label = "\(inst) · \(who)".trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        }
    }

    func save() {
        working = true
        let secret = password, name = label.isEmpty ? "Password \(Dates.today())" : label
        Task {
            do {
                _ = try await app.engine.addPDFPassword(label: name, secret: secret)
                password = ""
                let after = try? await app.store.document(documentId)
                working = false
                if after?.status == "locked" {
                    message = "That password didn't open it. It's saved in case it opens other files; try another one."
                } else {
                    await app.afterChange("Opened and read")
                    dismiss()
                }
            } catch {
                working = false
                message = error.localizedDescription
            }
        }
    }
}
