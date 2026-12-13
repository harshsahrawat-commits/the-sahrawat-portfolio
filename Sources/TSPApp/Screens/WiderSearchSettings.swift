import SwiftUI
import TSPCore

/// Settings, "Wider web search": the Firecrawl key for the open-web part of a news look-up, typed once and kept in the
/// keychain, and how many of the month's free credits have been used.
struct WiderSearchSettings: View {
    @EnvironmentObject var app: AppState
    @State private var hasKey = false
    @State private var editing = false
    @State private var key = ""
    @State private var used: Int?
    @State private var problem: String?

    let steps = [
        "Open firecrawl.dev and sign up for the free plan. It needs no card.",
        "Open API Keys there and copy your key. It starts with fc-.",
        "Paste it below and press Save to keychain. Never paste it into a chat.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("When you ask for news, TSP searches 15 trusted sites. With a Firecrawl key it also searches news from the rest of the web, and marks what came from there.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if hasKey { DoneBadge(); Text("The Firecrawl key is in the keychain. It is never shown.").font(.small) }
                else { AlertBadge(); Text("Not set up yet. Only the trusted sites are searched.").font(.small) }
                Spacer()
                if hasKey { Button("Remove", action: remove).buttonStyle(.smallPlain) }
                Button(hasKey ? "Replace" : "Set up") { key = ""; problem = nil; editing.toggle() }.buttonStyle(.smallPlain)
            }
            if editing { setup }
            if let problem { Text(problem).font(.small).padding(8).outlined(10, fill: .coral) }
            if hasKey, let used {
                Text("\(used.formatted()) of \(WiderSearch.monthlyCredits.formatted()) free credits used this month. Each name searched uses \(WiderSearch.creditsPerSearch). At the limit the wider search stops until the 1st, so it never costs money.")
                    .font(.small).fixedSize(horizontal: false, vertical: true)
            }
            Text("Firecrawl gets only the name of a holding or watchlist item (for a property area, its locality and city) and the topic, such as \"results\". It never gets your words, an amount or anyone's name.")
                .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: app.refresh) { await load() }
    }

    var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(i + 1)").font(.tsp(12, 800)).frame(width: 22, height: 22).background(Circle().fill(Color.lime))
                        .overlay(Circle().strokeBorder(Color.ink, lineWidth: 2))
                    Text(s).font(.tsp(13, 550)).fixedSize(horizontal: false, vertical: true)
                }
            }
            FieldRow(label: "Firecrawl key") { TSPTextField(placeholder: "fc-…", text: $key, secure: true) }
            Button("Save to keychain", action: save).buttonStyle(.smallInk)
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .card(dashed: true, padding: 14)
    }

    func load() async {
        hasKey = WiderSearch.hasKey(app.engine.secrets)
        used = try? await WiderSearch(db: app.engine.db, secrets: app.engine.secrets).creditsUsed()
    }

    func save() {
        do {
            try WiderSearch.saveKey(key, app.engine.secrets)
            key = ""; problem = nil; editing = false; hasKey = true
        } catch { problem = error.localizedDescription }
    }

    func remove() {
        do { try WiderSearch.removeKey(app.engine.secrets); problem = nil; editing = false; hasKey = false } catch { problem = error.localizedDescription }
    }
}
