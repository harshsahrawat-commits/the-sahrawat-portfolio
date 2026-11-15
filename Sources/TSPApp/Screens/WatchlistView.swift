import SwiftUI
import TSPCore

/// The "planning to buy" watchlist (the AI agent build plan, section 4): a short list of shares, funds, gold and
/// property areas the family is thinking of buying. Changes go through the change history like any record.
struct WatchlistView: View {
    @EnvironmentObject var app: AppState
    @State private var items: [WatchItem] = []
    @State private var editing: EditTarget?

    static let icons = ["share": "chartUp", "fund": "funds", "gold": "gold", "property_area": "prop", "other": "doc"]

    var body: some View {
        let watching = items.filter(\.isWatching)
        let done = items.filter { !$0.isWatching }
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Watchlist") {
                AddButton { editing = EditTarget(recordId: nil, values: newValues(app, ["kind": "share", "active": "true"])) }
            }
            if items.isEmpty {
                EmptyState(icon: "eye", title: "Nothing on your watchlist yet",
                           detail: "Add a share, fund, gold or a property area you're thinking of buying. The daily news will cover it too, once that's switched on.")
                    .tile()
            } else {
                HStack(alignment: .top, spacing: 20) {
                    Stat(label: "Watching", value: "\(watching.count)", big: true).frame(maxWidth: .infinity, alignment: .leading).tile(.lime)
                    Stat(label: "With a price to buy at", value: "\(watching.filter { $0.targetPrice != nil }.count)", big: true)
                        .frame(maxWidth: .infinity, alignment: .leading).tile()
                    Stat(label: "Bought or stopped", value: "\(done.count)", big: true).frame(maxWidth: .infinity, alignment: .leading).tile()
                }
                if !watching.isEmpty { section("Watching", watching) }
                if !done.isEmpty { section("Bought or stopped", done) }
                Text("Prices and news look things up by name and code, and a property area by its locality and city only.")
                    .font(.small).foregroundStyle(Color.muted)
            }
        }
        .sheet(item: $editing) { t in RecordEditor(spec: Specs.watchlist, id: t.recordId, values: t.values).environmentObject(app) }
        .task(id: "\(app.refresh)-\(app.person ?? 0)") {
            items = (try? await app.store.watchlist(person: app.person)) ?? []
        }
    }

    func section(_ title: String, _ list: [WatchItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TileHeader(icon: "eye", title: title).padding(.bottom, 8)
            ForEach(list) { item in
                Button { editing = EditTarget(recordId: item.id, values: EditValues.from(item)) } label: { row(item) }
                    .buttonStyle(.plain)
                    .hoverable()
            }
        }
        .tile()
    }

    func row(_ item: WatchItem) -> some View {
        let kind = (label: WatchItem.kinds.first { $0.key == item.kind }?.label ?? "Other", icon: Self.icons[item.kind] ?? "doc")
        return ListRow {
            IconBox(name: kind.icon, fill: item.isWatching ? .lime : .paper, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.name).font(.bodyStrong).lineLimit(1)
                    if let code = item.code { Chip(text: code, size: 11).fixedSize() }
                    OwnerLabel(personId: item.personId)
                }
                HStack(spacing: 6) {
                    Chip(text: kind.label, size: 10.5).fixedSize()
                    let place = [item.locality, item.city].compactMap { $0 }.joined(separator: ", ")
                    if !place.isEmpty { Text(place).font(.small).foregroundStyle(Color.muted).lineLimit(1) }
                }
                if let note = item.note { Text(note).font(.small).foregroundStyle(Color.muted).lineLimit(2) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                if let t = item.targetPrice { Text("Buy at \(Money.full(t, paise: t != t.rounded()))").font(.tsp(13, 800)).lineLimit(1).fixedSize() }
                if let b = item.boughtOn { Chip(text: "Bought \(Dates.short(b))", fill: .lime, size: 11).fixedSize() }
                else if !item.isWatching { Chip(text: "Stopped", size: 11).fixedSize() }
                Text("Added \(Dates.short(item.addedOn))").font(.tsp(11.5, 700)).foregroundStyle(Color.muted).lineLimit(1).fixedSize()
            }
        }
        .contentShape(Rectangle())
    }
}
