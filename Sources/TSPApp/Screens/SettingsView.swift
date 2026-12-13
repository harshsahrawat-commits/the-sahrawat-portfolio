import SwiftUI
import ServiceManagement
import TSPCore
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var pdfLabels: [String] = []
    @State private var hasPassphrase = false
    @State private var passphrase = ""
    @State private var passphrase2 = ""
    @State private var backupFolder: String = ""
    @State private var lastBackup: String?
    @State private var backfill = "90"
    @State private var working: String?
    @State private var message: String?
    @State private var choosingFolder = false
    @State private var choosingRestore = false
    @State private var restoreFile: URL?
    @State private var restorePass = ""
    @State private var openAtLogin = SMAppService.mainApp.status == .enabled
    @State private var googleSet = false
    @State private var editGoogle = false
    @State private var confirmRemoveSample = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Settings").font(.tsp(24, 800))
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            .padding(24)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    family
                    sample
                    backup
                    claude
                    section("Wider web search", "search") { WiderSearchSettings() }
                    passwords
                    mail
                    general
                }
                .padding(.horizontal, 24).padding(.bottom, 24)
            }
        }
        .frame(width: 720, height: 680)
        .background(Color.paper)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { r in
            if case .success(let url) = r {
                backupFolder = url.path
                Task { try? await app.store.setSetting("backup.folder", url.path) }
            }
        }
        .fileImporter(isPresented: $choosingRestore, allowedContentTypes: [.diskImage, .data]) { r in
            if case .success(let url) = r { restoreFile = url }
        }
        .task {
            await load()
            #if DEBUG
            // A debug run on a throwaway folder can name a backup to restore, since the file picker is the system's.
            if AppState.throwaway != nil, let file = ProcessInfo.processInfo.environment["TSP_DEBUG_RESTORE_FILE"] { restoreFile = URL(fileURLWithPath: file) }
            #endif
        }
    }

    func load() async {
        pdfLabels = app.engine.pdfPasswordLabels()
        hasPassphrase = app.engine.backup.hasPassphrase
        backupFolder = (try? await app.store.setting("backup.folder")) ?? ""
        lastBackup = try? await app.store.setting("backup.last")
        backfill = (try? await app.store.setting("mail.backfill_days")) ?? "90"
        googleSet = app.engine.mail.google.client != nil
    }

    func section<Content: View>(_ title: String, _ icon: String, fill: Color = .navy, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TileHeader(icon: icon, title: title, iconFill: fill)
            content()
        }
        .tile()
    }

    var family: some View {
        section("Family", "people", fill: .lime) {
            ForEach(app.people) { p in
                HStack { Text(p.label).font(.bodyStrong).frame(width: 90, alignment: .leading); Text(p.name).font(.body); Spacer() }
            }
            Button("Change names") { app.sheet = nil; DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { app.sheet = .people } }
                .buttonStyle(.smallPlain)
        }
    }

    var sample: some View {
        section("Sample family", "eye", fill: .lime) {
            if app.sampleMode {
                Text("A made-up family is showing: statements, emails, property and gold, read the same way your own files will be. Your own data is closed and not touched.")
                    .font(.small).fixedSize(horizontal: false, vertical: true)
                Text("Two locked sample files opened with saved made-up passwords. One is still locked, so you can try it: its made-up password is \(SampleHousehold.lockedFilePassword)")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text("Sample files are read by a script, not by Claude, so trying them costs nothing.")
                    .font(.small).foregroundStyle(Color.muted)
                Button("Remove sample data") { confirmRemoveSample = true }.buttonStyle(.smallCoral)
                    .confirmationDialog("Remove the sample data?", isPresented: $confirmRemoveSample) {
                        Button("Remove sample data", role: .destructive) { Task { await app.removeSample() } }
                        Button("Keep it", role: .cancel) {}
                    } message: { Text("The made-up family and its files are deleted. Your own data is not touched.") }
            } else {
                Text("Try every screen with a made-up family (you, your mother and your sister) before adding your own files. Your own data is kept apart and isn't touched, and the sample is removed in one step.")
                    .font(.small).fixedSize(horizontal: false, vertical: true)
                Button("Show the sample family") { Task { await app.showSample() } }.buttonStyle(.smallPrimary)
            }
        }
    }

    var backup: some View {
        section("Backup", "drive", fill: .coral) {
            if app.sampleMode {
                Text("Backups are off while the sample family is showing.").font(.small)
            } else {
                backupControls
            }
        }
    }

    @ViewBuilder var backupControls: some View {
        Group {
            Text("An encrypted copy of everything (except passwords) goes onto your pen drive. Keep the passphrase somewhere safe: without it the backup can't be opened.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            if !hasPassphrase {
                HStack {
                    TSPTextField(placeholder: "Backup passphrase", text: $passphrase, secure: true)
                    TSPTextField(placeholder: "Type it again", text: $passphrase2, secure: true)
                    Button("Set") {
                        guard passphrase.count >= 8 else { message = "Use at least 8 characters."; return }
                        guard passphrase == passphrase2 else { message = "The two don't match."; return }
                        do { try app.engine.backup.setPassphrase(passphrase); passphrase = ""; passphrase2 = ""; hasPassphrase = true }
                        catch { message = error.localizedDescription }
                    }.buttonStyle(.smallInk)
                }
            } else {
                HStack(spacing: 6) { DoneBadge(); Text("Passphrase is in the keychain").font(.small) }
            }
            HStack {
                Icon(name: "folder", size: 16)
                Text(backupFolder.isEmpty ? "No pen drive folder chosen" : backupFolder).font(.small).lineLimit(1)
                Spacer()
                Button("Choose") { choosingFolder = true }.buttonStyle(.smallPlain)
            }
            HStack {
                Button(working == "backup" ? "Backing up…" : "Back up now") { backUp() }
                    .buttonStyle(.smallPrimary).disabled(!hasPassphrase || backupFolder.isEmpty || working != nil)
                if let lastBackup { Text("Last: \(Dates.short(String(lastBackup.prefix(10))))").font(.small).foregroundStyle(Color.muted) }
                Spacer()
                Button("Restore from a backup") { choosingRestore = true }.buttonStyle(.smallPlain)
            }
            if let file = restoreFile {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Restore \(file.lastPathComponent)? This replaces everything in the app with the backup.").font(.small)
                    HStack {
                        TSPTextField(placeholder: "Backup passphrase", text: $restorePass, secure: true)
                        Button(working == "restore" ? "Restoring…" : "Restore") { restore(file) }.buttonStyle(.smallCoral).disabled(restorePass.isEmpty || working != nil)
                        Button("Cancel") { restoreFile = nil; restorePass = "" }.buttonStyle(.smallPlain)
                    }
                }
                .card(dashed: true)
            }
            if let message { Text(message).font(.small).padding(8).outlined(10, fill: .lime) }
        }
    }

    var claude: some View {
        section("Claude", "spark", fill: .lime) {
            if app.engine.hasClaudeKey {
                HStack(spacing: 6) { DoneBadge(); Text("The Claude key is in the keychain. It is never shown.").font(.small) }
            } else {
                Text("Add the key in Terminal (never paste it into a chat):").font(.small)
                Text("security add-generic-password -a \"$USER\" -s \"finance-platform-claude-key\" -w")
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).padding(8).outlined(8)
            }
            Text("Files go to Claude as they are, to be read. Your saved passwords are never sent to Claude. Statements are read by \(ModelMix.statementFirst.name), and again by \(ModelMix.statementRecheck.name) when the numbers don't add up. Emails are read by \(ModelMix.emailFirst.name), then \(ModelMix.emailRecheck.name) when unsure.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            SpendingMeter()
            ModelTestCard()
        }
    }

    var passwords: some View {
        section("File passwords", "lock") {
            Text("Saved in the keychain only. The app tries them to open locked statements.").font(.small).foregroundStyle(Color.muted)
            if pdfLabels.isEmpty { Text("None yet. You'll be asked when a locked file arrives.").font(.small) }
            ForEach(pdfLabels, id: \.self) { l in
                HStack {
                    Icon(name: "key", size: 15); Text(l).font(.bodyStrong); Spacer()
                    Button("Remove") { try? app.engine.removePDFPassword(label: l); pdfLabels = app.engine.pdfPasswordLabels() }.buttonStyle(.smallPlain)
                }
            }
        }
    }

    var mail: some View {
        section("Mail", "mail") {
            HStack {
                Text("When a mailbox is first read, go back").font(.small)
                TSPPicker(options: [("30", "1 month"), ("90", "3 months"), ("180", "6 months"), ("365", "1 year"), ("730", "2 years")], selection: $backfill)
                    .frame(width: 140)
                    .onChange(of: backfill) { _, v in Task { try? await app.store.setSetting("mail.backfill_days", v) } }
            }
            HStack {
                if googleSet { DoneBadge(); Text("Google sign-in details are in the keychain").font(.small) }
                else { AlertBadge(); Text("Google sign-in not set up yet").font(.small) }
                Spacer()
                Button(googleSet ? "Replace" : "Set up") { editGoogle.toggle() }.buttonStyle(.smallPlain)
            }
            if editGoogle { GoogleSetupCard { googleSet = true; editGoogle = false } }
            if app.sampleMode {
                Text("The sample family's mailboxes are made up. Real mailboxes can be added after the sample data is removed.")
                    .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var general: some View {
        section("General", "gear") {
            Toggle("Show US amounts in rupees", isOn: $app.usInRupees).toggleStyle(.switch).font(.small)
            Text("Off: US stocks show in dollars. On: in rupees at the latest exchange rate. The family's totals are always in rupees.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            Toggle("Open TSP when the Mac starts", isOn: $openAtLogin)
                .toggleStyle(.switch).font(.small)
                .onChange(of: openAtLogin) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { message = "macOS didn't allow that: \(error.localizedDescription)" }
                }
            HStack {
                Button("Lock now") { dismiss(); app.lock() }.buttonStyle(.smallPlain)
                Button("Check prices and mail now") { Task { await app.runDaily(force: true) } }.buttonStyle(.smallPlain)
            }
            Text("Your data lives in ~/Library/Application Support/TSP on this Mac, protected by FileVault.").font(.small).foregroundStyle(Color.muted)
        }
    }

    func backUp() {
        working = "backup"; message = nil
        let folder = URL(fileURLWithPath: backupFolder, isDirectory: true)
        Task.detached { [engine = app.engine] in
            do {
                let url = try engine.backup.backUp(to: folder)
                try? await engine.store.setSetting("backup.last", ISO8601DateFormatter().string(from: Date()))
                await MainActor.run { working = nil; message = "Backed up and checked: \(url.lastPathComponent)" }
                await app.afterChange()
            } catch {
                await MainActor.run { working = nil; message = error.localizedDescription }
            }
        }
    }

    func restore(_ file: URL) {
        working = "restore"
        let pass = restorePass
        Task.detached { [engine = app.engine] in
            do {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                try await engine.restore(from: file, passphrase: pass)
                await MainActor.run { working = nil; restoreFile = nil; restorePass = ""; message = "Restored. Type file passwords and sign in to mailboxes again." }
                await app.reloadPeople()
                await app.afterChange()
            } catch Engine.RestoreError.couldNotUpgrade {
                // Nothing changed: the message says so, and another backup can be picked.
                await MainActor.run { working = nil; restoreFile = nil; restorePass = ""; message = Engine.RestoreError.couldNotUpgrade.localizedDescription }
            } catch {
                await MainActor.run { working = nil; message = error.localizedDescription }
            }
        }
    }
}

/// Undo any change. Each upload, email read or edit is one step.
struct HistoryView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var batches: [ChangeBatch] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                IconBox(name: "hist", fill: .lime)
                Text("History").font(.tsp(24, 800))
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain)
            }
            Text("Every change the app or you made. Undo puts things back as they were.").font(.small).foregroundStyle(Color.muted)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if batches.isEmpty { Text("No changes yet.").font(.small).padding(.vertical, 10) }
                    ForEach(batches) { b in
                        ListRow {
                            IconBox(name: icon(b.source), fill: b.undoneAt != nil ? .track : .paper, size: 32, radius: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(b.label).font(.bodyStrong).lineLimit(1).strikethrough(b.undoneAt != nil)
                                Text("\(b.changes) change\(b.changes == 1 ? "" : "s") · \(Self.when(b.at))").font(.small).foregroundStyle(Color.muted)
                            }
                            Spacer()
                            if b.undoneAt != nil { Chip(text: "Undone", size: 11) }
                            else {
                                Button { undo(b) } label: { HStack { Icon(name: "undo", size: 14); Text("Undo") } }.buttonStyle(.smallPlain)
                            }
                        }
                    }
                }
            }
        }
        .padding(24).frame(width: 640, height: 600).background(Color.paper)
        .task(id: app.refresh) { batches = (try? await app.store.batches()) ?? [] }
    }

    func icon(_ source: String) -> String {
        switch source { case "upload": "up"; case "email": "mail"; case "undo": "undo"; default: "edit" }
    }

    static func when(_ ts: String) -> String {
        guard let d = Timestamp.parse(ts) else { return "" }
        let f = DateFormatter(); f.dateFormat = "d MMM, h:mm a"
        return f.string(from: d)
    }

    func undo(_ b: ChangeBatch) {
        Task {
            do {
                let n = try await app.store.undo(batch: b.id)
                await app.afterChange("Undone: \(n) change\(n == 1 ? "" : "s")")
            } catch { app.show(error.localizedDescription) }
        }
    }
}

/// Names of the family, used to tell whose statement is whose. Statements go to Claude as they are, names included.
struct PeopleSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [(id: Int?, label: String, name: String)] = []
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) { IconBox(name: "people", fill: .lime); Text("The family").font(.tsp(22, 800)) }
            Text("Full names, as they appear on statements. They are used to tell whose statement is whose.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 10) {
                    TSPTextField(placeholder: "Label", text: Binding(get: { rows[i].label }, set: { rows[i].label = $0 })).frame(width: 130)
                    TSPTextField(placeholder: "Full name", text: Binding(get: { rows[i].name }, set: { rows[i].name = $0 }))
                }
            }
            Button { rows.append((nil, "", "")) } label: { HStack { Icon(name: "plus", size: 14); Text("Add someone") } }.buttonStyle(.smallPlain)
            if let message { Text(message).font(.small).padding(8).outlined(10, fill: .coral) }
            HStack {
                Spacer()
                if !app.people.isEmpty { Button("Cancel") { dismiss() }.buttonStyle(.plainButton) }
                Button("Save") { save() }.buttonStyle(.primary)
            }
        }
        .padding(24).frame(width: 520).background(Color.paper)
        .onAppear {
            rows = app.people.map { ($0.id, $0.label, $0.name) }
            if rows.isEmpty { rows = [(nil, "Me", ""), (nil, "Mother", ""), (nil, "Sister", "")] }
        }
    }

    func save() {
        let filled = rows.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !filled.isEmpty else { message = "Add at least your own name."; return }
        Task {
            do {
                for (i, r) in filled.enumerated() {
                    let values: [String: JSONValue] = ["label": .string(r.label.isEmpty ? "Person \(i + 1)" : r.label),
                                                       "name": .string(r.name.trimmingCharacters(in: .whitespaces)), "sort": .number(Double(i))]
                    if let id = r.id { try await app.store.edit("people", id: id, values, label: "Change name") }
                    else { try await app.store.add("people", values, label: "Add person") }
                }
                await app.reloadPeople()
                await app.afterChange("Saved")
                dismiss()
            } catch { message = error.localizedDescription }
        }
    }
}

/// Runs the model test on made-up files and shows the result in plain words.
struct ModelTestCard: View {
    @EnvironmentObject var app: AppState
    @State private var asking = false
    @State private var progress: (Int, Int)?
    @State private var lines: [String] = []
    @State private var reportFile: URL?
    @State private var problem: String?
    @State private var planned: [ModelCheck.Case]?
    private var plannedReads: Int? { planned.map(ModelCheck.readCount) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(progress == nil ? "Test the models on made-up files" : progress!.1 == 0 ? "Getting the files ready…" : "Reading \(progress!.0) of \(progress!.1)…") { asking = true }
                    .buttonStyle(.smallPlain).disabled(progress != nil || app.engine.isSample || !app.engine.hasClaudeKey)
                if let reportFile { Button("Open the full report") { NSWorkspace.shared.open(reportFile) }.buttonStyle(.smallPlain) }
            }
            if asking {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(plannedReads.map { "About \($0) reads" } ?? "A few dozen reads") of made-up statements and emails, costing about $2 to $3 on your Claude key. Only made-up files are sent.")
                        .font(.small).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Run the test") { asking = false; start() }.buttonStyle(.smallInk)
                        Button("Not now") { asking = false }.buttonStyle(.smallPlain)
                    }
                }.card(dashed: true)
            }
            ForEach(lines, id: \.self) { Text($0).font(.small).fixedSize(horizontal: false, vertical: true) }
            if let problem { Text(problem).font(.small).padding(8).outlined(10, fill: .coral) }
        }
        .task(id: asking) {
            // Counted from the made-up files themselves, off the main thread (it builds the files to count them).
            guard asking, planned == nil else { return }
            planned = await Task.detached { try? ModelCheck.cases(quick: true) }.value
        }
    }

    func start() {
        problem = nil; lines = []; reportFile = nil; progress = (0, plannedReads ?? 0)
        let cases = planned
        Task {
            do {
                // The engine's own keychain: the real one for the real app, an empty one in sample mode or a debug run.
                let result = try await ModelCheck.runAll(cases: cases, reader: try ModelCheck.claudeReader(app.engine.secrets)) { n, total in
                    await MainActor.run { progress = (n, total) }
                }
                let url = ModelCheck.reportURL(app.engine.paths)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try result.report.write(to: url, atomically: true, encoding: .utf8)
                reportFile = url
                lines = [false, true].map { email in
                    let m = ModelCheck.mix(result.runs, email: email)
                    return String(format: "%@: %.0f%% of answers right, %d of %d fully right, about $%.3f each, %d read again.",
                                  email ? "Emails" : "Statements", m.accuracy * 100, m.perfect, m.files,
                                  m.files == 0 ? 0 : m.cost / Double(m.files), m.rereads.count)
                }
            } catch {
                problem = error.localizedDescription
            }
            progress = nil
        }
    }
}
