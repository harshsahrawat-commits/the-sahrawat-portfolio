import SwiftUI
import TSPCore

/// Add a Gmail (Google sign-in in the browser) or Yahoo (app password) mailbox.
struct AddMailboxSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var provider = "gmail"
    @State private var person = ""
    @State private var yahooAddress = ""
    @State private var yahooPassword = ""
    @State private var working = false
    @State private var message: String?
    @State private var googleReady = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Add a mailbox").font(.tsp(22, 800))
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            HStack(spacing: 12) {
                FieldRow(label: "Whose mailbox") {
                    TSPPicker(options: app.people.map { (String($0.id), $0.label) }, selection: $person)
                }
                FieldRow(label: "Kind") {
                    TSPPicker(options: [("gmail", "Gmail"), ("yahoo", "Yahoo Mail")], selection: $provider)
                }
            }
            if app.sampleMode {
                Text("The sample family's mailboxes are made up. Real mailboxes can be added after the sample data is removed in Settings.")
                    .font(.small).fixedSize(horizontal: false, vertical: true).padding(8).outlined(10, fill: .lime)
            } else if provider == "gmail" {
                if googleReady {
                    Text("Your browser opens Google's own sign-in page. The person signs in, presses Advanced, then Go to TSP, and allows \"View your email messages and settings\". The app can only read.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    Button(working ? "Waiting for Google…" : "Sign in with Google") { addGmail() }
                        .buttonStyle(.primary).disabled(working || person.isEmpty)
                } else {
                    GoogleSetupCard { googleReady = true }
                }
            } else {
                Text("On Yahoo: Account security → App passwords → make one named \"TSP\". Type the code below. Her real Yahoo password is never typed into this app.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                FieldRow(label: "Yahoo address") { TSPTextField(placeholder: "name@yahoo.com", text: $yahooAddress) }
                FieldRow(label: "App password") { TSPTextField(placeholder: "16 letters", text: $yahooPassword, secure: true) }
                Button(working ? "Checking…" : "Add Yahoo mailbox") { addYahoo() }
                    .buttonStyle(.primary).disabled(working || person.isEmpty || yahooAddress.isEmpty || yahooPassword.isEmpty)
            }
            if let message { Text(message).font(.small).padding(8).outlined(10, fill: .coral) }
        }
        .padding(24).frame(width: 560).background(Color.paper)
        .onAppear {
            person = app.person.map(String.init) ?? app.people.first.map { String($0.id) } ?? ""
            googleReady = app.engine.mail.google.client != nil
        }
    }

    func addGmail() {
        guard let pid = Int(person) else { return }
        working = true; message = nil
        Task {
            do {
                let id = try await app.engine.mail.addGmail(person: pid) { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
                await app.afterChange("Mailbox added. Scanning senders…")
                dismiss()
                startScan(id)
            } catch {
                working = false
                message = error.localizedDescription
            }
        }
    }

    func addYahoo() {
        guard let pid = Int(person) else { return }
        working = true; message = nil
        let pw = yahooPassword
        Task {
            do {
                let id = try await app.engine.mail.addYahoo(person: pid, address: yahooAddress.trimmingCharacters(in: .whitespaces), appPassword: pw)
                yahooPassword = ""
                await app.afterChange("Mailbox added. Scanning senders…")
                dismiss()
                startScan(id)
            } catch {
                working = false
                message = error.localizedDescription
            }
        }
    }

    func startScan(_ id: Int) {
        let engine = app.engine
        Task {
            guard let m = try? await engine.store.mailboxes().first(where: { $0.id == id }) else { return }
            try? await engine.mail.scan(m)
            await app.afterChange("Scan done. Pick the money senders.")
            app.openMailbox = id
        }
    }
}

/// One-time Google setup: Harsh's own free Google Cloud project. The details go only into the keychain.
struct GoogleSetupCard: View {
    @EnvironmentObject var app: AppState
    var onSaved: () -> Void
    @State private var clientId = ""
    @State private var clientSecret = ""
    @State private var message: String?

    let steps = [
        "Open console.cloud.google.com and make a new project called TSP.",
        "Turn on the Gmail API for it (APIs and services → Library → Gmail API → Enable).",
        "Google Auth Platform → Branding: app name TSP. Audience: External. Add yourself, your mother and sister as test users if asked.",
        "Data access → Add scope → tick \".../auth/gmail.readonly\" only.",
        "Clients → Create client → Desktop app → name it TSP. Copy the Client ID and Client secret into the boxes below.",
        "Audience → Publish app, so it is \"In production\". (In Testing, sign-ins stop working after 7 days.) Leave the AI-agent tick off.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) { IconBox(name: "key", fill: .lime, size: 30, radius: 8); Text("First, a one-time Google setup").font(.tsp(16, 800)) }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1)").font(.tsp(12, 800)).frame(width: 22, height: 22).background(Circle().fill(Color.lime))
                        .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                    Text(s).font(.tsp(13, 550)).fixedSize(horizontal: false, vertical: true)
                }
            }
            FieldRow(label: "Client ID") { TSPTextField(placeholder: "…apps.googleusercontent.com", text: $clientId) }
            FieldRow(label: "Client secret") { TSPTextField(placeholder: "", text: $clientSecret, secure: true) }
            if let message { Text(message).font(.small) }
            Button("Save to keychain") {
                do {
                    try app.engine.mail.google.saveClient(id: clientId, secret: clientSecret)
                    clientSecret = ""
                    onSaved()
                } catch { message = error.localizedDescription }
            }
            .buttonStyle(.smallInk)
            .disabled(clientId.isEmpty || clientSecret.isEmpty)
        }
        .card(dashed: true, padding: 14)
    }
}

/// Pick which senders are about money. Only these are read each day.
struct SenderChooser: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let mailbox: Mailbox
    @State private var senders: [MailSender] = []
    @State private var filter = ""
    @State private var onlyMoney = true

    var body: some View {
        let shown = senders.filter { s in
            (!onlyMoney || s.looksMoney || s.decision == "keep" || s.decision == "ask") &&
            (filter.isEmpty || s.address.localizedCaseInsensitiveContains(filter) || (s.displayName ?? "").localizedCaseInsensitiveContains(filter))
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick money senders").font(.tsp(22, 800))
                    Text(mailbox.address).font(.small).foregroundStyle(Color.muted)
                }
                Spacer()
                Chip(text: "\(senders.filter { $0.decision == "keep" }.count) picked", fill: .lime)
            }
            Text("Ticked senders are read every day. Banks, fund houses, brokers and insurers are ticked for you; check and change.")
                .font(.small).foregroundStyle(Color.muted)
            HStack {
                TSPTextField(placeholder: "Search senders", text: $filter)
                Toggle("Only likely money senders", isOn: $onlyMoney).toggleStyle(.switch).font(.small)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { s in
                        ListRow {
                            Toggle("", isOn: Binding(get: { s.decision == "keep" }, set: { on in
                                Task {
                                    try? await app.engine.mail.setDecision(sender: s.id, decision: on ? "keep" : "skip")
                                    await load()
                                }
                            })).toggleStyle(.checkbox).labelsHidden()
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(s.displayName ?? s.address).font(.bodyStrong).lineLimit(1)
                                    if s.decision == "ask" { Chip(text: "New", fill: .coral, size: 10.5) }
                                    if s.looksMoney { Chip(text: "Money", fill: .lime, size: 10.5) }
                                }
                                Text(s.address).font(.tsp(11.5, 600)).foregroundStyle(Color.muted)
                                Text(s.samples.prefix(2).joined(separator: " · ")).font(.tsp(11.5, 500)).foregroundStyle(Color.muted).lineLimit(1)
                            }
                            Spacer()
                            Text("\(s.mailCount)").font(.tsp(13, 800))
                        }
                    }
                }
            }
            .frame(height: 380)
            HStack {
                Spacer()
                Button("Later") { dismiss() }.buttonStyle(.plainButton)
                Button("Save my list") {
                    Task {
                        try? await app.engine.mail.confirmSenders(mailbox.id)
                        await app.afterChange("Saved. New mail from these senders will be read.")
                        dismiss()
                        await app.runDaily(force: true)
                    }
                }.buttonStyle(.primary)
            }
        }
        .padding(24).frame(width: 680).background(Color.paper)
        .task { await load() }
    }

    func load() async {
        senders = (try? await app.store.senders(mailbox: mailbox.id)) ?? []
    }
}
