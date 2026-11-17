import SwiftUI
import TSPCore

/// The day's news brief (build step 8): the headline, a few short lines, and under each line the items it came from,
/// with their links from the app's own saved records. Opening it marks it read.
struct BriefSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var brief: DailyNews.Brief?
    @State private var day = ""
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(brief?.headline ?? "Today's news").font(.tsp(22, 800)).fixedSize(horizontal: false, vertical: true)
                    if !day.isEmpty { Text(Dates.long(day)).font(.small).foregroundStyle(Color.muted) }
                }
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain).accessibilityLabel("Close")
            }
            if let brief {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if brief.lines.isEmpty {
                            Text("Nothing about what you own or watch needed a note today.").font(.body)
                        }
                        ForEach(Array(brief.lines.enumerated()), id: \.offset) { _, line in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(line.text).font(.tsp(14.5, 650)).fixedSize(horizontal: false, vertical: true)
                                ForEach(line.items, id: \.id) { item in
                                    Button {
                                        if let url = DailyNews.webURL(item.link) { NSWorkspace.shared.open(url) }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Icon(name: "doc", size: 13)
                                            Text("\(item.source): \(item.title)").font(.small).lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain).foregroundStyle(Color.muted)
                                    .disabled(DailyNews.webURL(item.link) == nil)
                                    .help(item.link)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).outlined(12)
                        }
                        if !brief.missed.isEmpty {
                            Text("Not read today: \(brief.missed.joined(separator: ", ")). The app tries again tomorrow.")
                                .font(.small).foregroundStyle(Color.muted)
                        }
                        Text("Written by Claude from public news feeds. It is reading material, not advice.")
                            .font(.small).foregroundStyle(Color.muted)
                    }
                }
            } else if loaded {
                Text("No news brief yet. It comes once a day, the first time the app is open after 7 in the morning.").font(.body)
            }
        }
        .padding(24).frame(width: 560, height: 560).background(Color.paper)
        .task {
            if let latest = await DailyNews.latestBrief(app.engine.db) {
                brief = latest.brief
                day = latest.day
                try? await DailyNews.markRead(app.engine.db, day: latest.day)
                await app.afterChange()
            }
            loaded = true
        }
    }
}
