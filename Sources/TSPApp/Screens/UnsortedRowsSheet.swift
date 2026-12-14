import SwiftUI
import TSPCore

/// The bank rows TSP couldn't tell from the bank's words, opened from Needs you. Harsh picks what each one was with the
/// row's own category menu, which also sorts the rows from the same place, and a row leaves this list once it has a
/// category he picked (Harsh, 14 December 2026: "We can just keep using that list so that TSP can send any other doubts
/// or confusions it may have.").
struct UnsortedRowsSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [BankTransaction] = []
    @State private var total = 0
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What were these bank rows?").font(.tsp(22, 800))
                    Text("TSP couldn't tell from the bank's words. Pick what each one was, and TSP does the same for other rows from that place.")
                        .font(.small).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { dismiss() } label: { Icon(name: "close", size: 16) }.buttonStyle(.smallPlain).accessibilityLabel("Close")
            }
            if failed {
                Text("TSP couldn't open these rows. Close this and try again.").font(.body)
                Spacer(minLength: 0)
            } else if !loaded {
                Spacer(minLength: 0)
            } else if rows.isEmpty {
                Text("All done. Every bank row has a category.").font(.body)
                Spacer(minLength: 0)
            } else {
                ScrollView { TransactionList(transactions: rows, wholeDescription: true).padding(.trailing, 4) }
                if total > rows.count {
                    Text("Showing the newest \(rows.count) of \(total).").font(.small).foregroundStyle(Color.muted)
                }
            }
        }
        .padding(24).frame(width: 760, height: 560).background(Color.paper)
        .task(id: app.refresh) {
            // "All done" only after the rows were read: a failed read says so instead.
            do {
                let found = try await app.engine.unsortedRows()
                let counts = try await app.engine.unsortedCount()
                rows = found
                total = counts.out + counts.incoming
                failed = false
            } catch {
                failed = true
            }
            loaded = true
        }
    }
}
