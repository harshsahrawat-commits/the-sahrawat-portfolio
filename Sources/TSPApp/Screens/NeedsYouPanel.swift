import SwiftUI
import TSPCore

/// The "Needs you" tab of the right-hand tile: what needs Harsh's attention.
struct NeedsYouPanel: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if app.needs.isEmpty {
                VStack(spacing: 10) {
                    DoneBadge().scaleEffect(1.6).padding(8)
                    Text("All clear").font(.tsp(16, 800))
                    Text("Nothing to check right now.").font(.small).foregroundStyle(Color.muted)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 30)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(app.needs) { item in NeedsCard(item: item) }
                    }
                    .padding(.trailing, 4).padding(.bottom, 6)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

struct NeedsCard: View {
    @EnvironmentObject var app: AppState
    let item: NeedsYou

    var icon: (String, Color) {
        switch item.kind {
        case .notSure: ("question", .paper)
        case .locked: ("lock", .coral)
        case .failed: ("alert", .coral)
        case .mailbox: ("mail", .navy)
        case .sender: ("mail", .lime)
        case .prices: ("chartUp", .paper)
        case .key: ("key", .coral)
        case .backup: ("drive", .coral)
        case .people: ("people", .lime)
        case .matured: ("fd", .lime)
        case .spending: ("spark", .lime)
        case .newsBrief, .newsItem: ("doc", .lime)
        case .newsFailed: ("alert", .coral)
        case .lookAgain: ("cal", .lime)
        case .owner: ("people", .lime)
        case .unsorted: ("question", .lime)
        case .pausedMonth, .pausedDay: ("spark", .coral)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if item.kind == .notSure {
                    NotSureBadge().frame(width: 38, height: 38)
                } else {
                    IconBox(name: icon.0, fill: icon.1, size: 38, radius: 11)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.tsp(14.5, 800)).fixedSize(horizontal: false, vertical: true)
                    if let d = item.detail { Text(d).font(.small).foregroundStyle(Color.muted).lineLimit(2) }
                }
            }
            if item.kind == .owner {
                // One button per person, wrapping in a narrow panel; a property can also be shared.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], alignment: .leading, spacing: 8) { actions }
            } else {
                HStack(spacing: 8) { actions }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(dashed: item.kind == .notSure)
    }

    @ViewBuilder var actions: some View {
        switch item.kind {
        case .notSure:
            Button("Looks right") {
                app.perform { try await app.store.resolveReview(item.refId!, status: "ok") }
            }.buttonStyle(.smallInk)
            Button("Hide") {
                app.perform { try await app.store.resolveReview(item.refId!, status: "dismissed") }
            }.buttonStyle(.smallPlain)
        case .locked:
            Button("Type password") { app.sheet = .password(item.refId!) }.buttonStyle(.smallInk)
        case .failed:
            Button("Try again") {
                app.perform { _ = await app.engine.retry(document: item.refId!) }
            }.buttonStyle(.smallInk)
            Button("See") { app.screen = .upload }.buttonStyle(.smallPlain)
        case .mailbox, .sender:
            Button("Open") { app.screen = .upload; app.openMailbox = item.refId }.buttonStyle(.smallInk)
        case .prices:
            Button("Fetch now") { Task { await app.runDaily(force: true) } }.buttonStyle(.smallInk)
        case .key:
            Button("How to add") { app.sheet = .settings }.buttonStyle(.smallInk)
        case .backup:
            Button("Back up") { app.sheet = .settings }.buttonStyle(.smallInk)
        case .people:
            Button("Add") { app.sheet = .people }.buttonStyle(.smallInk)
        case .matured:
            // Closed: paid out, so it leaves the totals. Renewed: change its dates on the Fixed deposits page.
            Button("Mark closed") {
                app.perform("Marked closed") { try await app.store.edit("fixed_deposits", id: item.refId!, ["closed": true], label: "Mark fixed deposit closed") }
            }.buttonStyle(.smallInk)
            Button("See") { app.screen = .deposits }.buttonStyle(.smallPlain)
        case .spending:
            Button("Settings") { app.sheet = .settings }.buttonStyle(.smallPlain)
        case .pausedMonth:
            Button("Allow $10 more this month") {
                app.perform("$10 more allowed this month") { try await Spending(db: app.engine.db).allowMore() }
            }.buttonStyle(.smallInk)
            Button("Settings") { app.sheet = .settings }.buttonStyle(.smallPlain)
        case .newsBrief:
            Button("Read") { app.sheet = .brief }.buttonStyle(.smallInk)
            Button("Hide") {
                app.perform { try await DailyNews.hideBrief(app.engine.db, cardID: item.id) }
            }.buttonStyle(.smallPlain)
        case .newsItem:
            Button("Read") {
                Task { if let item = await DailyNews.item(app.engine.db, id: item.refId!), let url = DailyNews.webURL(item.link) { NSWorkspace.shared.open(url) } }
            }.buttonStyle(.smallInk)
            Button("Hide") { app.perform { try await DailyNews.hide(app.engine.db, item: item.refId!) } }.buttonStyle(.smallPlain)
            Button("Ask about this") { app.askAbout(news: item.refId!) }.buttonStyle(.smallPlain)
        case .newsFailed:
            Button("Hide") { app.perform { try await DailyNews.clearFailed(app.engine.db) } }.buttonStyle(.smallPlain)
        case .lookAgain:
            Button("Done") { app.perform { try await LookAgain.done(app.engine.db, cardID: item.id) } }.buttonStyle(.smallInk)
            Button("See notes") { app.openMemory() }.buttonStyle(.smallPlain)
            Button("Ask about this") { app.askAbout(note: item.refId!) }.buttonStyle(.smallPlain)
        case .owner:
            // Whose it is, in one press: that person owns it in full. A shared property is split on its own page.
            ForEach(app.people) { p in
                Button(p.label) {
                    app.perform("Owner saved") {
                        try await app.store.setOwner(item.table ?? "", id: item.refId!, person: p.id, words: item.detail)
                    }
                }.buttonStyle(.smallInk)
            }
            if item.table == "properties" {
                Button("Shared") { app.screen = .properties; app.openProperty = item.refId }.buttonStyle(.smallPlain)
            }
        case .unsorted:
            Button("Pick for each") { app.sheet = .unsorted }.buttonStyle(.smallInk)
        case .pausedDay:
            Button("Carry on today") {
                app.perform("The assistant carries on today") { try await Spending(db: app.engine.db).carryOnToday() }
            }.buttonStyle(.smallInk)
        }
    }
}
