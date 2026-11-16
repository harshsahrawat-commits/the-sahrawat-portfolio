import SwiftUI
import TSPCore

/// The "Why" box on a property page and in a holding's window (memory step 3b): the notes the assistant keeps that point
/// at it and are still true, anyone's, newest first. Each shows what it says, its why and why not, who it is about and
/// since when. The page or window that holds it loads the notes (`notes`) and shows the box only when there are some.
/// Notes are edited on "What the agent remembers", which its link opens.
struct WhyBox: View {
    @EnvironmentObject var app: AppState
    let items: [MemoryPage.Item]
    /// At most this many notes, newest first, and a line saying how many more there are.
    var limit: Int? = nil
    /// What the link does instead of opening the memory page straight away, such as a window asking first.
    var open: (() -> Void)? = nil

    /// The notes for one holding or property; none when memory is off or can't be read, so nothing shows.
    @MainActor static func notes(_ app: AppState, _ link: NoteLink) async -> [MemoryPage.Item] {
        (try? await app.memoryPage.linked(to: link)) ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TileHeader(icon: "file", title: "Why", iconFill: .lime) {
                Button { if let open { open() } else { app.openMemory() } } label: {
                    HStack(spacing: 6) { Text("Edit in What the agent remembers"); Icon(name: "right", size: 13) }
                }
                .buttonStyle(.smallPlain)
            }
            .padding(.bottom, 6)
            let shown = limit.map { Array(items.prefix($0)) } ?? items
            ForEach(shown) { row($0) }
            if items.count > shown.count {
                Text("\(items.count - shown.count) more in What the agent remembers").font(.small).foregroundStyle(Color.muted).padding(.top, 8)
            }
        }
        .tile()
    }

    func row(_ item: MemoryPage.Item) -> some View {
        let n = item.note
        let kind = MemoryView.kinds[n.kind] ?? ("Note", "file")
        return ListRow {
            IconBox(name: kind.icon, fill: item.byYou ? .lime : .paper, size: 32, radius: 9)
            VStack(alignment: .leading, spacing: 4) {
                Text(n.body).font(.bodyStrong).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let why = n.why { Text("Why: \(why)").font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
                if let whyNot = n.whyNot { Text("Why not: \(whyNot)").font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
                HStack(spacing: 6) {
                    Chip(text: item.about, icon: n.personId == nil ? "home" : "person", size: 10.5)
                    Text("True since \(Dates.short(n.validFrom))").font(.tsp(11.5, 700)).foregroundStyle(Color.muted).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
